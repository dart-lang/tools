// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

@Tags(['integration'])
library;

import 'dart:io';

import 'package:coverage/src/vm_coverage_runner.dart';
import 'package:test/test.dart';
import 'package:test_descriptor/test_descriptor.dart' as d;

import 'test_util.dart';

const _pkgName = 'vm_coverage_runner_fixture';

void main() {
  setUpAll(() async {
    await d.file('pubspec.yaml', '''
name: $_pkgName
publish_to: none

environment:
  sdk: ^3.9.0

dev_dependencies:
  test: any
''').create();

    await d.dir('lib', [
      d.file('math.dart', '''
int classify(int x) {
  if (x > 0) {
    return 1;
  }
  return -1;
}
'''),
    ]).create();

    await d.dir('test', [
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
    ]).create();

    await d.dir('tool', [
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
    ]).create();

    final pubGet = await Process.run(
      Platform.executable,
      ['pub', 'get'],
      workingDirectory: d.sandbox,
      environment: testPubCacheEnv,
    );
    expect(pubGet.exitCode, 0, reason: '${pubGet.stdout}\n${pubGet.stderr}');
  });

  test(
    'captures output when forwardOutput is false and omits VM service URI',
    () async {
      Process? started;
      final result = await runDartAndCollectCoverage(
        command: const ['tool/run_positive.dart'],
        scopeOutput: const {_pkgName},
        workingDirectory: d.sandbox,
        forwardOutput: false,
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

      final entries = coverageDataFromJson(result.coverage!);
      expect(
        entries.any((e) => e['source'] == 'package:$_pkgName/math.dart'),
        isTrue,
      );
    },
  );

  test('collects branchCoverage and functionCoverage when enabled', () async {
    final result = await runDartAndCollectCoverage(
      command: const ['tool/run_positive.dart'],
      scopeOutput: const {_pkgName},
      workingDirectory: d.sandbox,
      forwardOutput: false,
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
      workingDirectory: d.sandbox,
      forwardOutput: false,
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
      workingDirectory: d.sandbox,
      forwardOutput: false,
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

  test('leaves capturedOutput null when forwardOutput is true', () async {
    final result = await runDartAndCollectCoverage(
      command: const ['tool/run_positive.dart'],
      scopeOutput: const {_pkgName},
      workingDirectory: d.sandbox,
      forwardOutput: true,
    );

    expect(result.exitCode, 0);
    expect(result.diagnostic, isNull);
    expect(result.capturedOutput, isNull);
    expect(result.coverage, isNotNull);
  });

  test(
    'returns exitCode 1 with diagnostic when VM service port is occupied',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      try {
        final result = await runDartAndCollectCoverage(
          command: const ['tool/run_positive.dart'],
          scopeOutput: const {_pkgName},
          workingDirectory: d.sandbox,
          forwardOutput: false,
          port: '${server.port}',
        ).timeout(const Duration(seconds: 20));

        expect(result.exitCode, 1);
        expect(result.coverage, isNull);
        expect(result.diagnostic, contains('Could not start the VM service'));
      } finally {
        await server.close();
      }
    },
  );
}
