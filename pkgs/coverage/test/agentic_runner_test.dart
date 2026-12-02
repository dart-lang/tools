// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

@Tags(['integration'])
library;

import 'dart:async';
import 'dart:io';

import 'package:coverage/src/agentic_runner.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:test_descriptor/test_descriptor.dart' as d;

import 'test_util.dart';

const _pkgName = 'agentic_runner_fixture';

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
      d.file('sample.dart', '''
int add(int a, int b) {
  return a + b;
}

int subtract(int a, int b) {
  return a - b;
}

int ignoredSingle(int a) {
  return a * 2; // coverage:ignore-line
}

// coverage:ignore-start
int ignoredBlock(int a) {
  return a * 3;
}
// coverage:ignore-end
'''),
    ]).create();

    await d.dir('test', [
      d.file('sample_test.dart', '''
import 'package:$_pkgName/sample.dart';
import 'package:test/test.dart';

void main() {
  test('add works', () {
    expect(add(2, 3), 5);
  });

  test('failing_case', () {
    expect(add(1, 1), 99);
  });
}
'''),
    ]).create();

    await d.dir('tool', [
      d.file('runner.dart', '''
import 'package:$_pkgName/sample.dart';

void main() {
  print('result=\${subtract(5, 2)}');
}
'''),
      d.file('failing.dart', '''
import 'dart:io';

void main() {
  stderr.writeln('custom script failure');
  exit(2);
}
'''),
      d.file('broken.dart', '''
void main() {
  final int x = 'not an int';
  print(x);
}
'''),
      d.file('exit_zero.dart', '''
import 'dart:io';

void main() {
  print('exiting immediately');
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

  test('collects in-memory hitmap for dart test, respects ignores, writes no '
      'coverage dir, and prints nothing', () async {
    final printed = <String>[];
    final result = await runZoned(
      () => runAndCollectHitMap(
        packageDir: d.sandbox,
        command: const ['test', '-N', 'add works'],
        scopeOutput: const {_pkgName},
      ),
      zoneSpecification: ZoneSpecification(
        print: (_, _, _, line) => printed.add(line),
      ),
    );

    expect(printed, isEmpty);
    expect(result, isA<AgenticRunSuccess>());
    final hitMaps = (result as AgenticRunSuccess).hitMaps;

    final samplePath = p.join('lib', 'sample.dart');
    expect(hitMaps.keys, [samplePath]);

    final lineHits = hitMaps[samplePath]!.lineHits;
    // add() is covered; subtract() is uncovered.
    expect(lineHits[1], greaterThan(0));
    expect(lineHits[2], greaterThan(0));
    expect(lineHits[5], 0);
    expect(lineHits[6], 0);
    // Ignored lines are stripped.
    expect(lineHits.containsKey(10), isFalse);
    expect(lineHits.containsKey(14), isFalse);
    expect(lineHits.containsKey(15), isFalse);

    // No coverage/ directory written on disk.
    expect(Directory(p.join(d.sandbox, 'coverage')).existsSync(), isFalse);
  });

  test('collects coverage for custom Dart script command', () async {
    final result = await runAndCollectHitMap(
      packageDir: d.sandbox,
      command: const ['tool/runner.dart'],
      scopeOutput: const {_pkgName},
    );

    expect(result, isA<AgenticRunSuccess>());
    final hitMaps = (result as AgenticRunSuccess).hitMaps;
    final lineHits = hitMaps[p.join('lib', 'sample.dart')]!.lineHits;
    expect(lineHits[1], 0);
    expect(lineHits[2], 0);
    expect(lineHits[5], greaterThan(0));
    expect(lineHits[6], greaterThan(0));
  });

  test('returns AgenticRunFailure on failing test with output', () async {
    final result = await runAndCollectHitMap(
      packageDir: d.sandbox,
      command: const ['test', '-N', 'failing_case'],
      scopeOutput: const {_pkgName},
    );

    expect(result, isA<AgenticRunFailure>());
    final failure = result as AgenticRunFailure;
    expect(failure.exitCode, isNot(0));
    expect(failure.output, contains('Expected: <99>'));
  });

  test('returns AgenticRunFailure on failing custom script', () async {
    final result = await runAndCollectHitMap(
      packageDir: d.sandbox,
      command: const ['tool/failing.dart'],
      scopeOutput: const {_pkgName},
    );

    expect(result, isA<AgenticRunFailure>());
    final failure = result as AgenticRunFailure;
    expect(failure.exitCode, 2);
    expect(failure.output, contains('custom script failure'));
  });

  test('fails promptly on compile error without hanging', () async {
    final result = await runAndCollectHitMap(
      packageDir: d.sandbox,
      command: const ['tool/broken.dart'],
      scopeOutput: const {_pkgName},
    );

    expect(result, isA<AgenticRunFailure>());
    final failure = result as AgenticRunFailure;
    expect(failure.exitCode, isNot(0));
    expect(failure.output, isNotEmpty);
  });

  test('fails promptly on non-existent script without hanging', () async {
    final result = await runAndCollectHitMap(
      packageDir: d.sandbox,
      command: const ['tool/does_not_exist.dart'],
      scopeOutput: const {_pkgName},
    );

    expect(result, isA<AgenticRunFailure>());
    final failure = result as AgenticRunFailure;
    expect(failure.exitCode, isNot(0));
  });

  test('fails promptly when script calls exit(0) without hanging', () async {
    final result = await runAndCollectHitMap(
      packageDir: d.sandbox,
      command: const ['tool/exit_zero.dart'],
      scopeOutput: const {_pkgName},
    ).timeout(const Duration(seconds: 20));

    expect(result, isA<AgenticRunFailure>());
    final failure = result as AgenticRunFailure;
    expect(failure.exitCode, 1);
    expect(failure.output, contains('exiting immediately'));
    expect(
      failure.output,
      contains('exited with code 0 before coverage could be collected'),
    );
  });
}
