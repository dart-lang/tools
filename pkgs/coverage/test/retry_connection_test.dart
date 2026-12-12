// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:coverage/coverage.dart';
import 'package:coverage/src/collect.dart' show collectWithCancel;
import 'package:test/test.dart';
import 'package:vm_service/vm_service.dart';

typedef _RpcHandler =
    FutureOr<void> Function(
      _ClientConnection connection,
      Map<String, dynamic> rpc,
    );

class _ClientConnection {
  _ClientConnection(this.index, this.socket, _RpcHandler onRpc) {
    _subscription = socket.listen((message) {
      final rpc = jsonDecode(message as String) as Map<String, dynamic>;
      onRpc(this, rpc);
    });
  }

  final int index;
  final WebSocket socket;
  late final StreamSubscription<dynamic> _subscription;

  void pause() => _subscription.pause();

  void resume() => _subscription.resume();

  Future<void> close() async {
    await _subscription.cancel();
    await socket.close();
  }

  void reply(Object? id, Map<String, dynamic> result) {
    if (socket.readyState == WebSocket.open) {
      socket.add(jsonEncode({'jsonrpc': '2.0', 'id': id, 'result': result}));
    }
  }

  void replyError(Object? id, String message) {
    if (socket.readyState == WebSocket.open) {
      socket.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': id,
          'error': {'code': -32000, 'message': message},
        }),
      );
    }
  }

  void failUnexpectedRpc(Map<String, dynamic> rpc) {
    final message = 'Unexpected RPC on connection $index: ${rpc['method']}';
    replyError(rpc['id'], message);
    fail(message);
  }
}

class _FakeVmServiceServer {
  _FakeVmServiceServer._(this._server);

  final HttpServer _server;
  final _closed = Completer<void>();
  final List<_ClientConnection> connections = [];

  Uri get uri => Uri.parse('http://127.0.0.1:${_server.port}/');

  static Future<_FakeVmServiceServer> start(
    _RpcHandler onRpc, {
    Future<void> Function()? beforeUpgrade,
  }) async {
    final httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fakeServer = _FakeVmServiceServer._(httpServer);
    addTearDown(fakeServer.close);

    httpServer.listen((request) async {
      expect(request.uri.path, '/ws');
      if (beforeUpgrade != null) {
        await Future.any<void>([beforeUpgrade(), fakeServer._closed.future]);
        if (fakeServer._closed.isCompleted) return;
      }
      final socket = await WebSocketTransformer.upgrade(request);
      fakeServer.connections.add(
        _ClientConnection(fakeServer.connections.length + 1, socket, onRpc),
      );
    });

    return fakeServer;
  }

  Future<void> close() async {
    if (!_closed.isCompleted) {
      _closed.complete();
    }
    await _server.close(force: true);
    for (final connection in connections) {
      await connection.close();
    }
  }
}

Map<String, dynamic> _vmResponse(List<String> isolateIds) => {
  'type': 'VM',
  'isolates': [
    for (var i = 0; i < isolateIds.length; i++)
      {
        'type': '@Isolate',
        'id': isolateIds[i],
        'isolateGroupId': 'isolateGroups/${i + 1}',
        'name': 'suite_${i + 1}',
        'number': '${i + 1}',
        'isSystemIsolate': false,
      },
  ],
};

const _versionResponse = <String, dynamic>{
  'type': 'Version',
  'major': 4,
  'minor': 0,
};

const _emptySourceReport = <String, dynamic>{
  'type': 'SourceReport',
  'ranges': <Object?>[],
  'scripts': <Object?>[],
};

void main() {
  test('disposes failed connection on non-timeout getVersion error', () async {
    var reports = 0;
    final server = await _FakeVmServiceServer.start((connection, rpc) {
      final method = rpc['method'];
      if (connection.index == 1) {
        if (method != 'getVersion') {
          connection.failUnexpectedRpc(rpc);
        }
        // Return an RPC error while keeping connection 1 open on the server.
        // collect() must dispose and close this failed connection itself.
        connection.replyError(rpc['id'], 'Transient readiness failure');
        return;
      }

      if (method == 'getVersion') {
        connection.reply(rpc['id'], _versionResponse);
      } else if (method == 'getVM') {
        connection.reply(rpc['id'], _vmResponse(['isolates/1']));
      } else if (method == 'getSourceReport') {
        reports++;
        connection.reply(rpc['id'], _emptySourceReport);
      } else {
        connection.failUnexpectedRpc(rpc);
      }
    });

    final coverage = await collect(
      server.uri,
      false,
      false,
      false,
      {},
      timeout: const Duration(seconds: 5),
    );

    expect(coverage, {'type': 'CodeCoverage', 'coverage': <Object?>[]});
    expect(server.connections.length, 2);
    expect(reports, 1);
    await server.connections.first.socket.done.timeout(
      const Duration(seconds: 1),
      onTimeout: () =>
          fail('Expected collect() to close the failed connection'),
    );
  });

  test(
    'delayed close of a failed attempt does not dispose active retry',
    () async {
      var reports = 0;
      late final _FakeVmServiceServer server;
      server = await _FakeVmServiceServer.start((connection, rpc) async {
        final method = rpc['method'];
        if (connection.index == 1) {
          if (method != 'getVersion') {
            connection.failUnexpectedRpc(rpc);
          }
          // Stall getVersion past _retryInterval and pause reading so the
          // server withholds its close handshake response until connection 2
          // has an in-flight getSourceReport RPC.
          connection.pause();
          return;
        }

        if (method == 'getVersion') {
          connection.reply(rpc['id'], _versionResponse);
        } else if (method == 'getVM') {
          connection.reply(
            rpc['id'],
            _vmResponse(['isolates/1', 'isolates/2']),
          );
        } else if (method == 'getSourceReport') {
          reports++;
          if (reports == 1) {
            // Complete connection 1's close handshake while connection 2's
            // getSourceReport is in flight, delivering connection 1's onDone
            // to the client before the second isolate's RPC completes.
            final first = server.connections.first;
            first.resume();
            await first.socket.close();
            await first.socket.done;
          }
          connection.reply(rpc['id'], _emptySourceReport);
        } else {
          connection.failUnexpectedRpc(rpc);
        }
      });

      final coverage = await collect(
        server.uri,
        false,
        false,
        false,
        {},
        timeout: const Duration(seconds: 5),
      );

      expect(coverage, {'type': 'CodeCoverage', 'coverage': <Object?>[]});
      expect(server.connections.length, 2);
      expect(reports, 2);
    },
  );

  test('retries when peer closes socket during getVersion readiness', () async {
    var reports = 0;
    final server = await _FakeVmServiceServer.start((connection, rpc) async {
      final method = rpc['method'];
      if (connection.index == 1) {
        if (method != 'getVersion') {
          connection.failUnexpectedRpc(rpc);
        }
        await connection.socket.close();
        return;
      }

      if (method == 'getVersion') {
        connection.reply(rpc['id'], _versionResponse);
      } else if (method == 'getVM') {
        connection.reply(rpc['id'], _vmResponse(['isolates/1']));
      } else if (method == 'getSourceReport') {
        reports++;
        connection.reply(rpc['id'], _emptySourceReport);
      } else {
        connection.failUnexpectedRpc(rpc);
      }
    });

    final coverage = await collect(
      server.uri,
      false,
      false,
      false,
      {},
      timeout: const Duration(seconds: 5),
    );

    expect(coverage, {'type': 'CodeCoverage', 'coverage': <Object?>[]});
    expect(server.connections.length, 2);
    expect(reports, 1);
  });

  test('disposes in-flight connection if retry times out', () async {
    final upgradeRequested = Completer<void>();
    final allowUpgrade = Completer<void>();
    final getVersionReceived = Completer<_ClientConnection>();

    final server = await _FakeVmServiceServer.start(
      (connection, rpc) {
        if (rpc['method'] != 'getVersion') {
          connection.failUnexpectedRpc(rpc);
        }
        connection.reply(rpc['id'], _versionResponse);
        if (!getVersionReceived.isCompleted) {
          getVersionReceived.complete(connection);
        }
      },
      beforeUpgrade: () async {
        if (!upgradeRequested.isCompleted) {
          upgradeRequested.complete();
        }
        await allowUpgrade.future;
      },
    );

    await expectLater(
      collect(
        server.uri,
        false,
        false,
        false,
        {},
        timeout: const Duration(milliseconds: 50),
      ),
      throwsStateError,
    );

    // Wait for the HTTP upgrade request even on a slow loopback connect, then
    // release it after collect() has already timed out.
    await upgradeRequested.future;
    allowUpgrade.complete();

    final connection1 = await getVersionReceived.future;
    expect(server.connections.length, 1);

    await connection1.socket.done.timeout(
      const Duration(seconds: 1),
      onTimeout: () =>
          fail('Expected timed-out in-flight connection to be closed'),
    );
  });

  test('collectWithCancel stops retrying without timeout and disposes late '
      'connection', () async {
    final upgradeRequested = Completer<void>();
    final allowUpgrade = Completer<void>();
    final getVersionReceived = Completer<_ClientConnection>();
    final cancel = Completer<void>();

    final server = await _FakeVmServiceServer.start(
      (connection, rpc) {
        if (rpc['method'] != 'getVersion') {
          connection.failUnexpectedRpc(rpc);
        }
        connection.reply(rpc['id'], _versionResponse);
        if (!getVersionReceived.isCompleted) {
          getVersionReceived.complete(connection);
        }
      },
      beforeUpgrade: () async {
        if (!upgradeRequested.isCompleted) {
          upgradeRequested.complete();
        }
        await allowUpgrade.future;
      },
    );

    final collection = collectWithCancel(
      server.uri,
      false,
      false,
      false,
      {},
      cancel: cancel.future,
    );

    await upgradeRequested.future;
    cancel.complete();
    await expectLater(collection, throwsStateError);

    allowUpgrade.complete();
    final connection = await getVersionReceived.future;
    await connection.socket.done.timeout(
      const Duration(seconds: 1),
      onTimeout: () =>
          fail('Expected cancelled in-flight connection to be closed'),
    );
  });

  test(
    'collectWithCancel disposes active service while waiting for pause',
    () async {
      final isolateQueried = Completer<void>();
      final cancel = Completer<void>();

      final server = await _FakeVmServiceServer.start((connection, rpc) {
        final method = rpc['method'];
        if (method == 'getVersion') {
          connection.reply(rpc['id'], _versionResponse);
        } else if (method == 'streamListen') {
          connection.reply(rpc['id'], const {'type': 'Success'});
        } else if (method == 'getVM') {
          connection.reply(rpc['id'], _vmResponse(['isolates/1']));
        } else if (method == 'getIsolate') {
          connection.reply(rpc['id'], {
            'type': 'Isolate',
            'id': 'isolates/1',
            'isolateGroupId': 'isolateGroups/1',
            'name': 'main',
            'number': '1',
            'isSystemIsolate': false,
          });
          if (!isolateQueried.isCompleted) {
            isolateQueried.complete();
          }
        } else {
          connection.failUnexpectedRpc(rpc);
        }
      });

      final collection = collectWithCancel(
        server.uri,
        true,
        true,
        false,
        {},
        cancel: cancel.future,
      );

      await isolateQueried.future;
      // Allow the client to receive the getIsolate reply and enter
      // waitUntilAllExited() before cancelling.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      cancel.complete();
      await expectLater(collection, throwsStateError);
      expect(server.connections, hasLength(1));
      await server.connections.single.socket.done.timeout(
        const Duration(seconds: 1),
        onTimeout: () =>
            fail('Expected cancelled active connection to be closed'),
      );
    },
  );

  test('collectWithCancel ignores cancel completing after success', () async {
    Future<int> runAndCancel(void Function(Completer<void>) complete) async {
      final controller = StreamController<String>();
      var disposeCount = 0;
      final service = VmService(
        controller.stream,
        (message) {
          final rpc = jsonDecode(message) as Map<String, dynamic>;
          if (rpc['method'] == 'getVM') {
            controller.add(
              jsonEncode({
                'jsonrpc': '2.0',
                'id': rpc['id'],
                'result': _vmResponse([]),
              }),
            );
          }
        },
        disposeHandler: () async {
          disposeCount++;
          if (!controller.isClosed) {
            await controller.close();
          }
        },
      );

      final cancel = Completer<void>();
      final coverage = await collectWithCancel(
        Uri.parse('http://127.0.0.1:0/'),
        false,
        false,
        false,
        {},
        cancel: cancel.future,
        serviceOverrideForTesting: service,
      );
      expect(coverage, {'type': 'CodeCoverage', 'coverage': <Object?>[]});
      expect(disposeCount, 1);

      complete(cancel);
      await pumpEventQueue();
      return disposeCount;
    }

    expect(await runAndCancel((c) => c.complete()), 1);
    expect(
      await runAndCancel((c) => c.completeError(Exception('late cancel'))),
      1,
    );
  });

  test(
    'collectWithCancel skips _resumeIsolates when cancelled with resume: true '
    'and waitPaused: false',
    () async {
      final reportRequested = Completer<void>();
      final cancel = Completer<void>();
      var getVmCalls = 0;

      final server = await _FakeVmServiceServer.start((connection, rpc) {
        final method = rpc['method'];
        if (method == 'getVersion') {
          connection.reply(rpc['id'], _versionResponse);
        } else if (method == 'getVM') {
          getVmCalls++;
          connection.reply(rpc['id'], _vmResponse(['isolates/1']));
        } else if (method == 'getSourceReport') {
          if (!reportRequested.isCompleted) {
            reportRequested.complete();
          }
          // Hold open until cancelled so collectWithCancel is mid-collection.
        } else {
          connection.failUnexpectedRpc(rpc);
        }
      });

      final collection = collectWithCancel(
        server.uri,
        true,
        false,
        false,
        {},
        cancel: cancel.future,
      );

      await reportRequested.future;
      cancel.complete();

      await expectLater(
        collection,
        throwsA(
          isA<RPCError>().having(
            (e) => e.callingMethod,
            'callingMethod',
            'getSourceReport',
          ),
        ),
      );
      expect(getVmCalls, 1);
      expect(server.connections, hasLength(1));
      await server.connections.single.socket.done.timeout(
        const Duration(seconds: 1),
        onTimeout: () =>
            fail('Expected cancelled active connection to be closed'),
      );
    },
  );

  test(
    'collectWithCancel cancels immediately during retry backoff when timeout '
    'is set',
    () async {
      final firstFailureSent = Completer<void>();
      final cancel = Completer<void>();

      final server = await _FakeVmServiceServer.start((connection, rpc) {
        if (rpc['method'] != 'getVersion') {
          connection.failUnexpectedRpc(rpc);
        }
        connection.replyError(rpc['id'], 'Not ready yet');
        if (!firstFailureSent.isCompleted) {
          firstFailureSent.complete();
        }
      });

      final timers = <Timer>[];
      final retryZone = Zone.current.fork(
        specification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, f) {
            final timer = parent.createTimer(zone, duration, f);
            timers.add(timer);
            return timer;
          },
          createPeriodicTimer: (self, parent, zone, period, f) {
            final timer = parent.createPeriodicTimer(zone, period, f);
            timers.add(timer);
            return timer;
          },
        ),
      );

      try {
        final collection = retryZone.run(
          () => collectWithCancel(
            server.uri,
            false,
            false,
            false,
            {},
            timeout: const Duration(hours: 1),
            cancel: cancel.future,
          ),
        );

        await firstFailureSent.future;
        await server.connections.first.socket.done.timeout(
          const Duration(seconds: 1),
        );
        await pumpEventQueue();

        cancel.complete();
        await expectLater(
          collection,
          throwsA(
            isA<StateError>().having((e) => e.message, 'message', 'Cancelled'),
          ),
        );
        await pumpEventQueue();
        expect(server.connections, hasLength(1));
        expect(timers.where((t) => t.isActive), isEmpty);
      } finally {
        for (final timer in timers) {
          timer.cancel();
        }
      }
    },
  );
}
