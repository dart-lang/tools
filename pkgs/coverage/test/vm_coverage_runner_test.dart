// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

@Tags(['integration'])
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:coverage/src/vm_coverage_runner.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:test_descriptor/test_descriptor.dart' as d;

import 'test_util.dart';

const _pkgName = 'vm_coverage_runner_fixture';

void main() {
  late final String sandboxDir;

  setUpAll(() async {
    sandboxDir = await createSandboxPackage(
      name: _pkgName,
      pubCacheSuite: 'vm_coverage_runner',
      entries: [
        d.dir('lib', [
          d.file('math.dart', '''
int classify(int x) {
  if (x > 0) {
    return 1;
  }
  return -1;
}
'''),
        ]),
        d.dir('test', [
          d.file('math_test.dart', '''
import 'package:$_pkgName/math.dart';
import 'package:test/test.dart';

void main() {
  test('positive', () {
    expect(classify(3), 1);
  });

  test('failing', () {
    expect(classify(3), 999);
  });
}
'''),
        ]),
        d.dir('tool', [
          d.file('run_positive.dart', '''
import 'package:$_pkgName/math.dart';

void main() {
  print('classify=\${classify(5)}');
}
'''),
          d.file('exit_zero.dart', '''
import 'dart:io';

void main() {
  print('early exit zero');
  exit(0);
}
'''),
          d.file('sleep_long.dart', '''
import 'dart:async';

Future<void> main() async {
  await Future<void>.delayed(const Duration(seconds: 60));
}
'''),
          d.file('non_utf8_output.dart', '''
import 'dart:convert';
import 'dart:io';

import 'package:$_pkgName/math.dart';

Future<void> main() async {
  // Emit invalid UTF-8 bytes on both stdout and stderr, followed by >100KB of
  // output (exceeding typical 64KB OS pipe buffers) to ensure draining does not
  // stop or deadlock.
  stdout.add(const [0xff, 0xfe, 0x80, 0x0a]);
  stderr.add(const [0xff, 0xfe, 0x80, 0x0a]);
  final chunk = utf8.encode('\${'a' * 1023}\\n');
  for (var i = 0; i < 128; i++) {
    stdout.add(chunk);
    stderr.add(chunk);
  }
  stdout.writeln('stdout_after_invalid=\${classify(5)}');
  stderr.writeln('stderr_after_invalid');
  await stdout.flush();
  await stderr.flush();
}
'''),
          d.file('ignore_sigterm_after_main.dart', '''
import 'dart:io';
import 'dart:isolate';

import 'package:$_pkgName/math.dart';

void _keepAlive(SendPort readyPort) {
  final keepOpen = ReceivePort();
  ProcessSignal.sigterm.watch().listen((_) {});
  readyPort.send(null);
  keepOpen.listen((_) {});
}

Future<void> main() async {
  print('classify=\${classify(5)}');
  final readyPort = ReceivePort();
  await Isolate.spawn(_keepAlive, readyPort.sendPort);
  await readyPort.first;
  readyPort.close();
}
'''),
          d.file('stderr_vm_service_message.dart', '''
import 'dart:developer';
import 'dart:io';

import 'package:$_pkgName/math.dart';

Future<void> main() async {
  print('classify=\${classify(5)}');
  await Service.getInfo();
  await Future<void>.delayed(const Duration(milliseconds: 200));
  stderr.writeln('Could not start the VM service: simulated child log');
  await stderr.flush();
}
'''),
          d.file('stdout_devtools_banner_message.dart', '''
import 'dart:developer';
import 'dart:io';

import 'package:$_pkgName/math.dart';

Future<void> main() async {
  print('classify=\${classify(5)}');
  await Service.controlWebServer(enable: true);
  stdout.writeln(
    'The Dart DevTools debugger and profiler is available at: '
    'http://example.test/devtools',
  );
  await stdout.flush();
}
'''),
          d.file('exit_after_service.dart', '''
import 'dart:io';

Future<void> main() async {
  await stdin.drain<void>();
  exit(1);
}
'''),
        ]),
      ],
    );
  });

  test('captures output when forwardOutput is false and omits VM service and '
      'DevTools banners', () async {
    Process? started;
    final result = await runDartAndCollectCoverage(
      command: const ['tool/run_positive.dart'],
      scopeOutput: const {_pkgName},
      workingDirectory: sandboxDir,
      forwardOutput: false,
      port: '0',
      branchCoverage: false,
      functionCoverage: false,
      onProcessStarted: (p) => started = p,
    );

    expect(started, isNotNull);
    expect(result.exitCode, 0);
    expect(result.diagnostic, isNull);
    expect(result.coverage, isNotNull);
    expect(result.capturedOutput, contains('classify=1'));
    expect(
      result.capturedOutput,
      isNot(contains('The Dart VM service is listening on')),
    );
    expect(
      result.capturedOutput,
      isNot(contains('The Dart DevTools debugger and profiler')),
    );

    final entries = coverageDataFromJson(result.coverage!);
    expect(
      entries.any((e) => e['source'] == 'package:$_pkgName/math.dart'),
      isTrue,
    );
  });

  test(
    'preserves child-emitted DevTools banner text after VM banner is stripped',
    () async {
      final result = await runDartAndCollectCoverage(
        command: const ['tool/stdout_devtools_banner_message.dart'],
        scopeOutput: const {_pkgName},
        workingDirectory: sandboxDir,
        forwardOutput: false,
        port: '0',
        branchCoverage: false,
        functionCoverage: false,
      ).timeout(const Duration(seconds: 20));

      expect(result.exitCode, 0);
      expect(result.diagnostic, isNull);
      expect(result.coverage, isNotNull);
      expect(result.capturedOutput, contains('classify=1'));
      expect(
        result.capturedOutput,
        contains(
          'The Dart DevTools debugger and profiler is available at: '
          'http://example.test/devtools',
        ),
      );
      expect(
        'The Dart DevTools debugger and profiler'
            .allMatches(result.capturedOutput!)
            .length,
        1,
      );
    },
  );

  test('collects branchCoverage and functionCoverage when enabled', () async {
    final result = await runDartAndCollectCoverage(
      command: const ['tool/run_positive.dart'],
      scopeOutput: const {_pkgName},
      workingDirectory: sandboxDir,
      forwardOutput: false,
      port: '0',
      branchCoverage: true,
      functionCoverage: true,
    );

    expect(result.exitCode, 0);
    expect(result.coverage, isNotNull);
    final entries = coverageDataFromJson(result.coverage!);
    final mathEntry = entries.firstWhere(
      (e) => e['source'] == 'package:$_pkgName/math.dart',
    );
    expect(mathEntry['funcHits'], isNotNull);
    expect(mathEntry['branchHits'], isNotNull);
  });

  test('returns non-zero exitCode with diagnostic on early exit(0)', () async {
    final result = await runDartAndCollectCoverage(
      command: const ['tool/exit_zero.dart'],
      scopeOutput: const {_pkgName},
      workingDirectory: sandboxDir,
      forwardOutput: false,
      port: '0',
      branchCoverage: false,
      functionCoverage: false,
    ).timeout(const Duration(seconds: 20));

    expect(result.exitCode, 1);
    expect(result.coverage, isNull);
    expect(result.capturedOutput, contains('early exit zero'));
    expect(
      result.diagnostic,
      contains('exited with code 0 before coverage could be collected'),
    );
  });

  test('returns collected coverage alongside non-zero exitCode on failing '
      'test', () async {
    final result = await runDartAndCollectCoverage(
      command: const ['test', '-N', 'failing'],
      scopeOutput: const {_pkgName},
      workingDirectory: sandboxDir,
      forwardOutput: false,
      port: '0',
      branchCoverage: false,
      functionCoverage: false,
    );

    expect(result.exitCode, isNot(0));
    expect(result.diagnostic, isNull);
    expect(result.coverage, isNotNull);
    expect(result.capturedOutput, contains('Expected: <999>'));

    final entries = coverageDataFromJson(result.coverage!);
    expect(
      entries.any((e) => e['source'] == 'package:$_pkgName/math.dart'),
      isTrue,
    );
  });

  // Dart 3.9 starts the VM service before `dart run` rejects the invalid flag,
  // while newer SDKs exit before starting the VM service.
  test('returns non-zero exitCode with diagnostic when process fails early on '
      'invalid flag', () async {
    final result = await runDartAndCollectCoverage(
      command: const ['--not-a-valid-dart-run-flag'],
      scopeOutput: const {_pkgName},
      workingDirectory: sandboxDir,
      forwardOutput: false,
      port: '0',
      branchCoverage: false,
      functionCoverage: false,
    ).timeout(const Duration(seconds: 20));

    expect(result.exitCode, isNot(0));
    expect(result.coverage, isNull);
    expect(
      result.diagnostic,
      anyOf(
        contains('exited before the VM service was ready'),
        contains('before coverage collection finished'),
      ),
    );
    expect(result.capturedOutput, contains('--not-a-valid-dart-run-flag'));
  });

  test('forwards child output and leaves capturedOutput null when '
      'forwardOutput is true', () async {
    final driverPath = p.join(sandboxDir, 'tool', 'forward_driver.dart');
    File(driverPath).writeAsStringSync('''
import 'dart:io';

import 'package:coverage/src/vm_coverage_runner.dart';

Future<void> main(List<String> args) async {
  final result = await runDartAndCollectCoverage(
    command: const ['tool/run_positive.dart'],
    scopeOutput: const {'$_pkgName'},
    workingDirectory: args.single,
    forwardOutput: true,
    port: '0',
    branchCoverage: false,
    functionCoverage: false,
  );
  if (result.exitCode != 0 ||
      result.diagnostic != null ||
      result.capturedOutput != null ||
      result.coverage == null) {
    stderr.writeln(
      'Unexpected result: exitCode=\${result.exitCode} '
      'diagnostic=\${result.diagnostic} '
      'capturedOutput=\${result.capturedOutput} '
      'hasCoverage=\${result.coverage != null}',
    );
    exit(1);
  }
}
''');
    addTearDown(() => File(driverPath).deleteSync());

    final packageConfig = p.fromUri(Isolate.packageConfigSync!);
    final proc = await Process.run(Platform.executable, [
      '--packages=$packageConfig',
      driverPath,
      sandboxDir,
    ]);

    expect(proc.exitCode, 0, reason: 'stderr:\n${proc.stderr}');
    expect(proc.stdout, contains('classify=1'));
  });

  test(
    'returns exitCode 1 with diagnostic when VM service port is occupied',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      try {
        final result = await runDartAndCollectCoverage(
          command: const ['tool/run_positive.dart'],
          scopeOutput: const {_pkgName},
          workingDirectory: sandboxDir,
          forwardOutput: false,
          port: '${server.port}',
          branchCoverage: false,
          functionCoverage: false,
        ).timeout(const Duration(seconds: 20));

        expect(result.exitCode, 1);
        expect(result.coverage, isNull);
        expect(result.diagnostic, contains('Could not start the VM service'));
      } finally {
        await server.close();
      }
    },
  );

  test(
    'kills child process and propagates error when onProcessStarted throws',
    () async {
      Process? started;
      await expectLater(
        runDartAndCollectCoverage(
          command: const ['tool/sleep_long.dart'],
          scopeOutput: const {_pkgName},
          workingDirectory: sandboxDir,
          forwardOutput: false,
          port: '0',
          branchCoverage: false,
          functionCoverage: false,
          onProcessStarted: (p) {
            started = p;
            throw StateError('onProcessStarted boom');
          },
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'onProcessStarted boom',
          ),
        ),
      );

      expect(started, isNotNull);
      await started!.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () =>
            fail('Expected child process to be killed after callback throw'),
      );
    },
  );

  test(
    'continues draining and collects coverage when child emits non-UTF8 output',
    () async {
      final result = await runDartAndCollectCoverage(
        command: const ['tool/non_utf8_output.dart'],
        scopeOutput: const {_pkgName},
        workingDirectory: sandboxDir,
        forwardOutput: false,
        port: '0',
        branchCoverage: false,
        functionCoverage: false,
      ).timeout(const Duration(seconds: 20));

      expect(result.exitCode, 0);
      expect(result.diagnostic, isNull);
      expect(result.coverage, isNotNull);
      expect(result.capturedOutput, contains('\uFFFD'));
      expect(result.capturedOutput, contains('stdout_after_invalid=1'));
      expect(result.capturedOutput, contains('stderr_after_invalid'));

      final entries = coverageDataFromJson(result.coverage!);
      expect(
        entries.any((e) => e['source'] == 'package:$_pkgName/math.dart'),
        isTrue,
      );
    },
  );

  test(
    'escalates to SIGKILL when child ignores SIGTERM after coverage collection',
    () async {
      Process? started;
      final result = await runDartAndCollectCoverage(
        command: const ['tool/ignore_sigterm_after_main.dart'],
        scopeOutput: const {_pkgName},
        workingDirectory: sandboxDir,
        forwardOutput: false,
        port: '0',
        branchCoverage: false,
        functionCoverage: false,
        onProcessStarted: (p) => started = p,
      ).timeout(const Duration(seconds: 30));

      expect(started, isNotNull);
      expect(result.exitCode, 1);
      expect(
        result.diagnostic,
        contains('did not exit within 10s after coverage was collected'),
      );
      expect(result.coverage, isNotNull);
      final entries = coverageDataFromJson(result.coverage!);
      expect(
        entries.any((e) => e['source'] == 'package:$_pkgName/math.dart'),
        isTrue,
      );
      await started!.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () =>
            fail('Expected child process to have terminated via SIGKILL'),
      );
    },
    skip: Platform.isWindows ? 'SIGTERM is not supported on Windows' : null,
  );

  test(
    'ignores VM service error text printed to stderr after VM service starts',
    () async {
      final result = await runDartAndCollectCoverage(
        command: const ['tool/stderr_vm_service_message.dart'],
        scopeOutput: const {_pkgName},
        workingDirectory: sandboxDir,
        forwardOutput: false,
        port: '0',
        branchCoverage: false,
        functionCoverage: false,
      ).timeout(const Duration(seconds: 20));

      expect(result.exitCode, 0);
      expect(result.diagnostic, isNull);
      expect(result.coverage, isNotNull);
      expect(result.capturedOutput, contains('classify=1'));
      expect(
        result.capturedOutput,
        contains('Could not start the VM service: simulated child log'),
      );

      final entries = coverageDataFromJson(result.coverage!);
      expect(
        entries.map((e) => e['source']),
        contains('package:$_pkgName/math.dart'),
      );
    },
  );

  test(
    'leaves no active or newly scheduled timers after early child exit',
    () async {
      // Run inside a fresh isolate so dart:io's WebSocket.connect has not yet
      // cached a static HttpClient from earlier tests, guaranteeing
      // HttpOverrides intercepts the connection attempt.
      final dir = sandboxDir;
      final outcome = await Isolate.run(() async {
        final createdTimers = <Timer>[];
        var recordAfterReturn = false;
        final postReturnTimers = <Timer>[];
        Process? childProcess;
        var connectAttempts = 0;

        final result = await runZoned(
          () => HttpOverrides.runZoned(
            () => runDartAndCollectCoverage(
              command: const ['tool/exit_after_service.dart'],
              scopeOutput: const {_pkgName},
              workingDirectory: dir,
              forwardOutput: false,
              port: '0',
              branchCoverage: false,
              functionCoverage: false,
              onProcessStarted: (p) => childProcess = p,
            ).timeout(const Duration(seconds: 20)),
            createHttpClient: (_) => _FailingHttpClient(
              onConnectAttempt: () {
                connectAttempts++;
                if (connectAttempts == 1) {
                  unawaited(childProcess!.stdin.close());
                }
              },
            ),
          ),
          zoneSpecification: ZoneSpecification(
            createTimer: (self, parent, zone, duration, f) {
              final timer = parent.createTimer(zone, duration, f);
              createdTimers.add(timer);
              if (recordAfterReturn) {
                postReturnTimers.add(timer);
              }
              return timer;
            },
          ),
        );

        recordAfterReturn = true;
        final activeTimerCount = createdTimers.where((t) => t.isActive).length;
        await Future<void>.delayed(const Duration(milliseconds: 300));
        return (
          exitCode: result.exitCode,
          hasCoverage: result.coverage != null,
          diagnostic: result.diagnostic,
          connectAttempts: connectAttempts,
          activeTimerCount: activeTimerCount,
          postReturnTimerCount: postReturnTimers.length,
        );
      });

      expect(outcome.connectAttempts, greaterThanOrEqualTo(1));
      expect(outcome.exitCode, 1);
      expect(outcome.hasCoverage, isFalse);
      expect(
        outcome.diagnostic,
        contains('before coverage collection finished'),
      );
      expect(
        outcome.activeTimerCount,
        0,
        reason: 'Expected all timers to be cancelled before return',
      );
      expect(
        outcome.postReturnTimerCount,
        0,
        reason: 'Expected no retry timers to be scheduled after return',
      );
    },
  );

  test(
    'preserves collection error in diagnostic when child exits after RPC error',
    () async {
      // Run inside a fresh isolate so dart:io's WebSocket.connect has not yet
      // cached a static HttpClient from earlier tests.
      final dir = sandboxDir;
      final outcome = await Isolate.run(() async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final realClient = HttpClient();
        Process? childProcess;
        var rpcErrorSent = false;

        final serverSub = server.listen((request) async {
          final socket = await WebSocketTransformer.upgrade(request);
          socket.listen(
            (data) {
              final msg = jsonDecode(data as String) as Map<String, dynamic>;
              final id = msg['id'];
              final method = msg['method'];
              if (method == 'getVersion') {
                socket.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': id,
                    'result': {'type': 'Version', 'major': 4, 'minor': 0},
                  }),
                );
              } else {
                rpcErrorSent = true;
                socket.add(
                  jsonEncode({
                    'jsonrpc': '2.0',
                    'id': id,
                    'error': {
                      'code': -32000,
                      'message': 'simulated RPC failure',
                    },
                  }),
                );
              }
            },
            onDone: () {
              if (rpcErrorSent) {
                unawaited(childProcess?.stdin.close());
              }
            },
          );
        });

        try {
          final result = await HttpOverrides.runZoned(
            () => runDartAndCollectCoverage(
              command: const ['tool/exit_after_service.dart'],
              scopeOutput: const {_pkgName},
              workingDirectory: dir,
              forwardOutput: false,
              port: '0',
              branchCoverage: false,
              functionCoverage: false,
              onProcessStarted: (p) => childProcess = p,
            ).timeout(const Duration(seconds: 20)),
            createHttpClient: (_) => _RedirectingHttpClient(
              delegate: realClient,
              targetHost: server.address.host,
              targetPort: server.port,
            ),
          );

          return (
            exitCode: result.exitCode,
            hasCoverage: result.coverage != null,
            diagnostic: result.diagnostic,
            rpcErrorSent: rpcErrorSent,
          );
        } finally {
          await serverSub.cancel();
          await server.close(force: true);
          realClient.close(force: true);
        }
      });

      expect(outcome.rpcErrorSent, isTrue);
      expect(outcome.exitCode, 1);
      expect(outcome.hasCoverage, isFalse);
      expect(
        outcome.diagnostic,
        allOf(
          contains('before coverage collection finished'),
          contains('simulated RPC failure'),
        ),
      );
    },
  );
}

final class _RedirectingHttpClient implements HttpClient {
  _RedirectingHttpClient({
    required this.delegate,
    required this.targetHost,
    required this.targetPort,
  });

  final HttpClient delegate;
  final String targetHost;
  final int targetPort;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      delegate.openUrl(method, url.replace(host: targetHost, port: targetPort));

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FailingHttpClient implements HttpClient {
  _FailingHttpClient({required this.onConnectAttempt});

  final void Function() onConnectAttempt;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) {
    onConnectAttempt();
    return Future.error(const SocketException('Simulated connection failure'));
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
