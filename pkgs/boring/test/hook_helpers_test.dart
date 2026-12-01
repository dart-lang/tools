// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

@TestOn('vm')
library;

import 'dart:io';

import 'package:boring/src/hook_helpers/build_options.dart';
import 'package:boring/src/hook_helpers/fetch.dart';
import 'package:boring/src/hook_helpers/hashes.dart';
import 'package:boring/src/hook_helpers/targets.dart';
import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:test/test.dart';

void main() {
  group('hashes.dart', () {
    // If the asset naming and the hashes file drift apart, `fetch` finds no
    // hash and fails for every user.
    test('pins exactly the assets of the prebuilt targets', () {
      final expected = {
        for (final (os, arch, iosSdk) in prebuiltTargets)
          for (final static in [false, true])
            releaseAssetName(os, arch, iosSdk: iosSdk, static: static),
      };
      if (sourceCommit.isEmpty) {
        // A release built elsewhere may predate some of the prebuilt targets.
        expect(fileHashes, isNotEmpty);
        expect(expected, containsAll(fileHashes.keys));
      } else {
        expect(fileHashes.keys, unorderedEquals(expected));
      }
    });

    test('has SHA-256 hashes', () {
      for (final MapEntry(key: asset, value: hash) in fileHashes.entries) {
        expect(hash, matches(RegExp(r'^[0-9a-f]{64}$')), reason: asset);
      }
    });

    test('pins a release', () {
      expect(releaseRepository, matches(RegExp(r'^[\w.-]+/[\w.-]+$')));
      expect(releaseTag, isNotEmpty);
      expect(sourceCommit, anyOf(isEmpty, matches(RegExp(r'^[0-9a-f]{40}$'))));
      expect(
        releaseAssetUrl(
          repository: releaseRepository,
          tag: releaseTag,
          assetName: 'boring-linux-x64-libbssl_dart.so',
        ).toString(),
        'https://github.com/$releaseRepository/releases/download/$releaseTag/'
        'boring-linux-x64-libbssl_dart.so',
      );
    });
  });

  group('releaseAssetName', () {
    test('uses the platform library names', () {
      expect(
        releaseAssetName(OS.linux, Architecture.x64, static: false),
        'boring-linux-x64-libbssl_dart.so',
      );
      expect(
        releaseAssetName(OS.linux, Architecture.arm64, static: true),
        'boring-linux-arm64-libbssl_dart_static.a',
      );
      expect(
        releaseAssetName(OS.macOS, Architecture.arm64, static: false),
        'boring-macos-arm64-libbssl_dart.dylib',
      );
      expect(
        releaseAssetName(OS.windows, Architecture.x64, static: false),
        'boring-windows-x64-bssl_dart.dll',
      );
      expect(
        releaseAssetName(OS.windows, Architecture.x64, static: true),
        'boring-windows-x64-bssl_dart_static.lib',
      );
    });

    test('distinguishes the iOS SDKs', () {
      expect(
        releaseAssetName(
          OS.iOS,
          Architecture.arm64,
          iosSdk: IOSSdk.iPhoneSimulator,
          static: true,
        ),
        'boring-ios-arm64-iphonesimulator-libbssl_dart_static.a',
      );
    });
  });

  group('BuildOptions.fromDefines', () {
    test('defaults to fetch', () {
      final options = BuildOptions.fromDefines(_userDefines({}));
      expect(options.buildMode, BuildModeEnum.fetch);
      expect(options.localPath, isNull);
    });

    test('parses every build mode', () {
      for (final mode in BuildModeEnum.values) {
        expect(
          BuildOptions.fromDefines(_userDefines({'buildMode': mode.name}))
              .buildMode,
          mode,
        );
      }
    });

    test('resolves localPath against the pubspec', () {
      final options = BuildOptions.fromDefines(
        _userDefines({'buildMode': 'local', 'localPath': 'lib/libfoo.so'}),
      );
      expect(options.buildMode, BuildModeEnum.local);
      expect(options.localPath, _basePath.resolve('lib/libfoo.so'));
    });

    test('rejects an unknown build mode instead of fetching', () {
      expect(
        () => BuildOptions.fromDefines(_userDefines({'buildMode': 'chekout'})),
        throwsA(
          isA<BuildError>().having(
            (e) => e.message,
            'message',
            allOf(contains("'chekout'"), contains('`checkout`')),
          ),
        ),
      );
    });

    test('rejects a build mode that is not a string', () {
      expect(
        () => BuildOptions.fromDefines(_userDefines({'buildMode': true})),
        throwsA(isA<BuildError>()),
      );
    });
  });

  group('fetchPrebuiltLibrary', () {
    test('throws a BuildError when no prebuilt binary exists for target', () {
      final builder = BuildInputBuilder()
        ..setupShared(
          packageRoot: _basePath,
          packageName: 'boring',
          outputDirectoryShared: _basePath.resolve('.dart_tool/shared/'),
          outputFile: _basePath.resolve('.dart_tool/output.json'),
        )
        ..config.setupBuild(linkingEnabled: false)
        ..addExtension(
          CodeAssetExtension(
            targetOS: OS.linux,
            targetArchitecture: Architecture.riscv64,
            linkModePreference: LinkModePreference.dynamic,
          ),
        );
      expect(
        () => fetchPrebuiltLibrary(builder.build(), static: false),
        throwsA(
          isA<BuildError>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('linux-riscv64'),
              contains('buildMode: checkout'),
            ),
          ),
        ),
      );
    });
  });

  group('downloadBytes', () {
    test(
      'retries transient 5xx and connection drops before succeeding',
      () async {
        var requests = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          requests++;
          switch (requests) {
            case 1:
              request.response.statusCode = HttpStatus.gatewayTimeout;
              await request.response.close();
            case 2:
              final socket = await request.response.detachSocket(
                writeHeaders: false,
              );
              socket.destroy();
            default:
              request.response.add(const [1, 2, 3, 4]);
              await request.response.close();
          }
        });

        final delays = <Duration>[];
        final bytes = await downloadBytes(
          Uri.parse('http://${server.address.host}:${server.port}/asset.bin'),
          delay: (duration) async => delays.add(duration),
        );

        expect(bytes, [1, 2, 3, 4]);
        expect(requests, 3);
        expect(delays, [
          const Duration(seconds: 1),
          const Duration(seconds: 2),
        ]);
      },
    );

    test('refuses redirects to http URLs without retrying', () async {
      var requests = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        requests++;
        await request.response.redirect(
          Uri.parse('http://${server.address.host}:${server.port}/plain'),
        );
      });

      await expectLater(
        () => downloadBytes(
          Uri.parse('http://${server.address.host}:${server.port}/asset.bin'),
          delay: (_) async {},
        ),
        throwsA(
          isA<BuildError>().having(
            (e) => e.message,
            'message',
            contains('which is not an https URL'),
          ),
        ),
      );
      expect(requests, 1);
    });

    test('refuses invalid redirect locations', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set(HttpHeaders.locationHeader, 'https://[::1');
        await request.response.close();
      });

      await expectLater(
        () => downloadBytes(
          Uri.parse('http://${server.address.host}:${server.port}/asset.bin'),
          delay: (_) async {},
        ),
        throwsA(
          isA<BuildError>().having(
            (e) => e.message,
            'message',
            contains('invalid redirect location'),
          ),
        ),
      );
    });

    test('does not retry permanent 404 responses', () async {
      var requests = 0;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        requests++;
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });

      final delays = <Duration>[];
      await expectLater(
        () => downloadBytes(
          Uri.parse('http://${server.address.host}:${server.port}/missing.bin'),
          delay: (duration) async => delays.add(duration),
        ),
        throwsA(
          isA<BuildError>().having(
            (e) => e.message,
            'message',
            contains('HTTP 404'),
          ),
        ),
      );

      expect(requests, 1);
      expect(delays, isEmpty);
    });

    test(
      'throws BuildError after exhausting retries on persistent 504',
      () async {
        var requests = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          requests++;
          request.response.statusCode = HttpStatus.gatewayTimeout;
          await request.response.close();
        });

        final delays = <Duration>[];
        await expectLater(
          () => downloadBytes(
            Uri.parse('http://${server.address.host}:${server.port}/flaky.bin'),
            maxAttempts: 3,
            delay: (duration) async => delays.add(duration),
          ),
          throwsA(
            isA<BuildError>().having(
              (e) => e.message,
              'message',
              allOf(contains('HTTP 504'), contains('buildMode: checkout')),
            ),
          ),
        );

        expect(requests, 3);
        expect(delays, [
          const Duration(seconds: 1),
          const Duration(seconds: 2),
        ]);
      },
    );

    test(
      'retries 403 rate-limit responses and honors Retry-After capped at 60s',
      () async {
        var requests = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          requests++;
          switch (requests) {
            case 1:
              request.response.statusCode = HttpStatus.forbidden;
              request.response.headers.set('x-ratelimit-remaining', '0');
              request.response.headers.set(HttpHeaders.retryAfterHeader, '12');
              await request.response.close();
            case 2:
              request.response.statusCode = HttpStatus.tooManyRequests;
              request.response.headers.set(HttpHeaders.retryAfterHeader, '300');
              await request.response.close();
            default:
              request.response.add(const [9, 8, 7]);
              await request.response.close();
          }
        });

        final delays = <Duration>[];
        final bytes = await downloadBytes(
          Uri.parse('http://${server.address.host}:${server.port}/throttled'),
          delay: (duration) async => delays.add(duration),
        );

        expect(bytes, [9, 8, 7]);
        expect(requests, 3);
        expect(delays, [
          const Duration(seconds: 12),
          const Duration(seconds: 60),
        ]);
      },
    );

    test(
      'retries 403 with only x-ratelimit-remaining: 0 and 408 using backoff',
      () async {
        var requests = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          requests++;
          switch (requests) {
            case 1:
              request.response.statusCode = HttpStatus.forbidden;
              request.response.headers.set('x-ratelimit-remaining', '0');
              await request.response.close();
            case 2:
              request.response.statusCode = HttpStatus.requestTimeout;
              await request.response.close();
            default:
              request.response.add(const [3, 1, 4]);
              await request.response.close();
          }
        });

        final delays = <Duration>[];
        final bytes = await downloadBytes(
          Uri.parse('http://${server.address.host}:${server.port}/limited'),
          delay: (duration) async => delays.add(duration),
        );

        expect(bytes, [3, 1, 4]);
        expect(requests, 3);
        expect(delays, [
          const Duration(seconds: 1),
          const Duration(seconds: 2),
        ]);
      },
    );

    test(
      'does not retry plain 403 responses without rate-limit headers',
      () async {
        var requests = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          requests++;
          request.response.statusCode = HttpStatus.forbidden;
          await request.response.close();
        });

        final delays = <Duration>[];
        await expectLater(
          () => downloadBytes(
            Uri.parse('http://${server.address.host}:${server.port}/denied'),
            delay: (duration) async => delays.add(duration),
          ),
          throwsA(
            isA<BuildError>().having(
              (e) => e.message,
              'message',
              contains('HTTP 403'),
            ),
          ),
        );

        expect(requests, 1);
        expect(delays, isEmpty);
      },
    );

    test(
      'does not retry plain 403 responses with duplicate header lines',
      () async {
        // HttpServer folds repeated headers into one line, so emit raw
        // duplicate lines the way some proxies do.
        var requests = 0;
        final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(server.close);
        server.listen((socket) async {
          requests++;
          await socket.first;
          socket.write(
            'HTTP/1.1 403 Forbidden\r\n'
            'x-ratelimit-remaining: 5\r\n'
            'x-ratelimit-remaining: 5\r\n'
            'content-length: 0\r\n'
            '\r\n',
          );
          await socket.flush();
          await socket.close();
        });

        final delays = <Duration>[];
        await expectLater(
          () => downloadBytes(
            Uri.parse('http://${server.address.host}:${server.port}/denied'),
            delay: (duration) async => delays.add(duration),
          ),
          throwsA(
            isA<BuildError>().having(
              (e) => e.message,
              'message',
              contains('HTTP 403'),
            ),
          ),
        );

        expect(requests, 1);
        expect(delays, isEmpty);
      },
    );

    test('honors HTTP-date Retry-After headers', () async {
      var requests = 0;
      final fixedNow = DateTime.utc(2026, 11, 18, 12, 0, 0);
      final retryAt = fixedNow.add(const Duration(seconds: 9));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        requests++;
        if (requests == 1) {
          request.response.statusCode = HttpStatus.serviceUnavailable;
          request.response.headers.set(
            HttpHeaders.retryAfterHeader,
            HttpDate.format(retryAt),
          );
          await request.response.close();
          return;
        }
        request.response.add(const [5, 6]);
        await request.response.close();
      });

      final delays = <Duration>[];
      final bytes = await downloadBytes(
        Uri.parse('http://${server.address.host}:${server.port}/date-retry'),
        now: () => fixedNow,
        delay: (duration) async => delays.add(duration),
      );

      expect(bytes, [5, 6]);
      expect(requests, 2);
      expect(delays, [const Duration(seconds: 9)]);
    });

    test(
      'enforces overall totalTimeout deadline across stalled body reads',
      () async {
        var requests = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          requests++;
          request.response.bufferOutput = false;
          request.response.add(const [1]);
          await request.response.flush();
          // Leave the response stream open past totalTimeout to simulate a
          // stalled download.
        });

        final delays = <Duration>[];
        await expectLater(
          () => downloadBytes(
            Uri.parse('http://${server.address.host}:${server.port}/stalled'),
            maxAttempts: 4,
            totalTimeout: const Duration(milliseconds: 80),
            delay: (duration) async => delays.add(duration),
          ),
          throwsA(
            isA<BuildError>().having(
              (e) => e.message,
              'message',
              allOf(contains('Timed out'), contains('buildMode: checkout')),
            ),
          ),
        );

        // The client may time out before the handler runs on a loaded machine,
        // so only assert that the request was never retried.
        expect(requests, lessThanOrEqualTo(1));
        expect(delays, isEmpty);
      },
    );
  });

  group('fetchHttpWithRetry', () {
    test(
      'reuses a caller-supplied HttpClient across 404 and retried 504 requests',
      () async {
        var requests = 0;
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((request) async {
          requests++;
          if (request.uri.path == '/missing.so') {
            request.response.statusCode = HttpStatus.notFound;
            await request.response.close();
            return;
          }
          if (requests == 2) {
            request.response.statusCode = HttpStatus.gatewayTimeout;
            await request.response.close();
            return;
          }
          request.response.add(const [42, 43]);
          await request.response.close();
        });

        final client = HttpClient();
        addTearDown(() => client.close(force: true));
        final delays = <Duration>[];

        final missing = await fetchHttpWithRetry(
          Uri.parse('http://${server.address.host}:${server.port}/missing.so'),
          client: client,
          delay: (duration) async => delays.add(duration),
        );
        expect(missing.statusCode, HttpStatus.notFound);
        expect(missing.bytes, isEmpty);
        expect(requests, 1);
        expect(delays, isEmpty);

        final found = await fetchHttpWithRetry(
          Uri.parse('http://${server.address.host}:${server.port}/present.so'),
          client: client,
          delay: (duration) async => delays.add(duration),
        );
        expect(found.statusCode, HttpStatus.ok);
        expect(found.bytes, [42, 43]);
        expect(requests, 3);
        expect(delays, [const Duration(seconds: 1)]);
      },
    );
  });
}

final _basePath = Directory.current.uri;

/// The user-defines of a root package whose pubspec.yaml has [defines] under
/// `hooks.user_defines.boring`.
HookInputUserDefines _userDefines(Map<String, Object?> defines) {
  final builder = BuildInputBuilder()
    ..setupShared(
      packageRoot: _basePath,
      packageName: 'boring',
      outputDirectoryShared: _basePath.resolve('.dart_tool/shared/'),
      outputFile: _basePath.resolve('.dart_tool/output.json'),
      userDefines: PackageUserDefines(
        workspacePubspec: PackageUserDefinesSource(
          defines: defines,
          basePath: _basePath,
        ),
      ),
    )
    ..config.setupBuild(linkingEnabled: false);
  return builder.build().userDefines;
}
