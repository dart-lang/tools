// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

@Tags(['integration'])
library;

import 'dart:async';
import 'dart:io';

import 'package:coverage/src/agentic_runner.dart';
import 'package:coverage/src/util.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:test_descriptor/test_descriptor.dart' as d;

import 'test_util.dart';

const _pkgName = 'agentic_runner_fixture';

void main() {
  late final String sandboxDir;

  setUpAll(() async {
    sandboxDir = await createSandboxPackage(
      name: _pkgName,
      pubCacheSuite: 'agentic_runner',
      entries: [
        d.dir('lib', [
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
        ]),
        d.dir('test', [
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
        ]),
        d.dir('tool', [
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
        ]),
      ],
    );
  });

  test('collects in-memory hitmap for dart test, respects ignores, writes no '
      'coverage dir, and prints nothing', () async {
    final printed = <String>[];
    final result = await runZoned(
      () => runAndCollectHitMaps(
        packageDir: sandboxDir,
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

    const samplePath = 'lib/sample.dart';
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
    expect(Directory(p.join(sandboxDir, 'coverage')).existsSync(), isFalse);
  });

  test('collects coverage for custom Dart script command', () async {
    final result = await runAndCollectHitMaps(
      packageDir: sandboxDir,
      command: const ['tool/runner.dart'],
      scopeOutput: const {_pkgName},
    );

    expect(result, isA<AgenticRunSuccess>());
    final hitMaps = (result as AgenticRunSuccess).hitMaps;
    final lineHits = hitMaps['lib/sample.dart']!.lineHits;
    expect(lineHits[1], 0);
    expect(lineHits[2], 0);
    expect(lineHits[5], greaterThan(0));
    expect(lineHits[6], greaterThan(0));
  });

  test('returns AgenticRunFailure on failing test with output', () async {
    final result = await runAndCollectHitMaps(
      packageDir: sandboxDir,
      command: const ['test', '-N', 'failing_case'],
      scopeOutput: const {_pkgName},
    );

    expect(result, isA<AgenticRunFailure>());
    final failure = result as AgenticRunFailure;
    expect(failure.exitCode, isNot(0));
    expect(failure.output, contains('Expected: <99>'));
  });

  test('returns AgenticRunFailure on failing custom script', () async {
    final result = await runAndCollectHitMaps(
      packageDir: sandboxDir,
      command: const ['tool/failing.dart'],
      scopeOutput: const {_pkgName},
    );

    expect(result, isA<AgenticRunFailure>());
    final failure = result as AgenticRunFailure;
    expect(failure.exitCode, 2);
    expect(failure.output, contains('custom script failure'));
  });

  test('fails promptly on compile error without hanging', () async {
    final result = await runAndCollectHitMaps(
      packageDir: sandboxDir,
      command: const ['tool/broken.dart'],
      scopeOutput: const {_pkgName},
    );

    expect(result, isA<AgenticRunFailure>());
    final failure = result as AgenticRunFailure;
    expect(failure.exitCode, isNot(0));
    expect(failure.output, isNotEmpty);
  });

  test('fails promptly on non-existent script without hanging', () async {
    final result = await runAndCollectHitMaps(
      packageDir: sandboxDir,
      command: const ['tool/does_not_exist.dart'],
      scopeOutput: const {_pkgName},
    );

    expect(result, isA<AgenticRunFailure>());
    final failure = result as AgenticRunFailure;
    expect(failure.exitCode, isNot(0));
  });

  test('fails promptly when script calls exit(0) without hanging', () async {
    final result = await runAndCollectHitMaps(
      packageDir: sandboxDir,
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

  test(
    'resolves relative hitmap paths cleanly when packageDir is a symlink',
    () async {
      final linkParent = createTempDirWithRetryingTearDown(
        'agentic_symlink_test_',
      );
      final linkPath = p.join(linkParent.path, 'pkg_link');
      Link(linkPath).createSync(sandboxDir);

      final result = await runAndCollectHitMaps(
        packageDir: linkPath,
        command: const ['tool/runner.dart'],
        scopeOutput: const {_pkgName},
      );

      expect(result, isA<AgenticRunSuccess>());
      final hitMaps = (result as AgenticRunSuccess).hitMaps;
      const samplePath = 'lib/sample.dart';
      expect(hitMaps.keys, [samplePath]);
      final lineHits = hitMaps[samplePath]!.lineHits;
      expect(lineHits[1], 0);
      expect(lineHits[2], 0);
      expect(lineHits[5], greaterThan(0));
      expect(lineHits[6], greaterThan(0));
    },
    skip: Platform.isWindows
        ? 'Symlinks may require elevated privileges on Windows'
        : null,
  );

  test('resolves package URIs and relative paths across a multi-package pub '
      'workspace', () async {
    final wsDir = createTempDirWithRetryingTearDown('agentic_workspace_test_');

    void writeFile(String relativePath, String content) {
      final file = File(p.join(wsDir.path, relativePath));
      file.parent.createSync(recursive: true);
      file.writeAsStringSync(content);
    }

    writeFile('pubspec.yaml', '''
name: ws_root
publish_to: none

environment:
  sdk: ^3.9.0

workspace:
  - pkgs/pkg_a
  - pkgs/pkg_b
''');
    writeFile(p.join('pkgs', 'pkg_a', 'pubspec.yaml'), '''
name: pkg_a
publish_to: none

environment:
  sdk: ^3.9.0

resolution: workspace
''');
    writeFile(p.join('pkgs', 'pkg_a', 'lib', 'a.dart'), '''
int doubleIt(int x) {
  return x * 2;
}

int unusedA(int x) {
  return x * 3;
}
''');
    writeFile(p.join('pkgs', 'pkg_b', 'pubspec.yaml'), '''
name: pkg_b
publish_to: none

environment:
  sdk: ^3.9.0

resolution: workspace

dependencies:
  pkg_a: any
''');
    writeFile(p.join('pkgs', 'pkg_b', 'lib', 'b.dart'), '''
import 'package:pkg_a/a.dart';

int doubleAndAddOne(int x) {
  return doubleIt(x) + 1;
}

int unusedB(int x) {
  return x - 1;
}
''');
    writeFile(p.join('pkgs', 'pkg_b', 'tool', 'run_ws.dart'), '''
import 'package:pkg_b/b.dart';

void main() {
  print(doubleAndAddOne(4));
}
''');

    final pubGet = await Process.run(
      Platform.executable,
      ['pub', 'get', '--offline'],
      workingDirectory: wsDir.path,
      environment: testPubCacheEnv('agentic_runner'),
    );
    expect(pubGet.exitCode, 0, reason: '${pubGet.stdout}\n${pubGet.stderr}');

    // From workspace root with auto-resolved workspace scope.
    final scope = resolveScopeOutput(const [], wsDir.path);
    expect(scope, {'ws_root', 'pkg_a', 'pkg_b'});

    final rootResult = await runAndCollectHitMaps(
      packageDir: wsDir.path,
      command: [p.join('pkgs', 'pkg_b', 'tool', 'run_ws.dart')],
      scopeOutput: scope,
    );
    expect(rootResult, isA<AgenticRunSuccess>());
    final rootHitMaps = (rootResult as AgenticRunSuccess).hitMaps;
    const aRelPath = 'pkgs/pkg_a/lib/a.dart';
    const bRelPath = 'pkgs/pkg_b/lib/b.dart';
    expect(rootHitMaps.keys, unorderedEquals([aRelPath, bRelPath]));
    expect(rootHitMaps[aRelPath]!.lineHits[1], greaterThan(0));
    expect(rootHitMaps[aRelPath]!.lineHits[2], greaterThan(0));
    expect(rootHitMaps[aRelPath]!.lineHits[5], 0);
    expect(rootHitMaps[aRelPath]!.lineHits[6], 0);
    expect(rootHitMaps[bRelPath]!.lineHits[3], greaterThan(0));
    expect(rootHitMaps[bRelPath]!.lineHits[4], greaterThan(0));
    expect(rootHitMaps[bRelPath]!.lineHits[7], 0);
    expect(rootHitMaps[bRelPath]!.lineHits[8], 0);

    // From a member package directory scoped to that member.
    final pkgBDir = p.join(wsDir.path, 'pkgs', 'pkg_b');
    final memberResult = await runAndCollectHitMaps(
      packageDir: pkgBDir,
      command: const ['tool/run_ws.dart'],
      scopeOutput: const {'pkg_b'},
    );
    expect(memberResult, isA<AgenticRunSuccess>());
    final memberHitMaps = (memberResult as AgenticRunSuccess).hitMaps;
    expect(memberHitMaps.keys, ['lib/b.dart']);
    expect(memberHitMaps['lib/b.dart']!.lineHits[3], greaterThan(0));
    expect(memberHitMaps['lib/b.dart']!.lineHits[7], 0);
  });

  group('relativePosixPath', () {
    test('normalizes Windows separators to POSIX /', () {
      expect(
        relativePosixPath(
          r'C:\repo\pkg\lib\src\math.dart',
          from: r'C:\repo\pkg',
          pathContext: p.windows,
        ),
        'lib/src/math.dart',
      );
      expect(
        relativePosixPath(
          r'C:\repo\other\lib\foo.dart',
          from: r'C:\repo\pkg',
          pathContext: p.windows,
        ),
        '../other/lib/foo.dart',
      );
      expect(
        relativePosixPath(
          r'C:\repo\pkg\lib\my dir\file name.dart',
          from: r'C:\repo\pkg',
          pathContext: p.windows,
        ),
        'lib/my dir/file name.dart',
      );
      expect(
        relativePosixPath(
          r'D:\other\foo.dart',
          from: r'C:\repo\pkg',
          pathContext: p.windows,
        ),
        'D:/other/foo.dart',
      );
      expect(
        relativePosixPath(
          r'\\server\share\foo.dart',
          from: r'C:\repo\pkg',
          pathContext: p.windows,
        ),
        '//server/share/foo.dart',
      );
      expect(
        relativePosixPath(
          r'C:\repo\pkg',
          from: r'C:\repo\pkg',
          pathContext: p.windows,
        ),
        '.',
      );
    });

    test('preserves POSIX relative paths', () {
      expect(
        relativePosixPath(
          '/repo/pkg/lib/src/math.dart',
          from: '/repo/pkg',
          pathContext: p.posix,
        ),
        'lib/src/math.dart',
      );
      expect(
        relativePosixPath(
          '/repo/other/lib/foo.dart',
          from: '/repo/pkg',
          pathContext: p.posix,
        ),
        '../other/lib/foo.dart',
      );
    });
  });
}
