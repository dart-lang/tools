// Copyright (c) 2024, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:test_process/test_process.dart';

import '../bin/format_coverage.dart';

void main() {
  late Directory testDir;
  setUp(() {
    testDir = Directory.systemTemp.createTempSync('coverage_test_temp');
  });

  tearDown(() async {
    if (testDir.existsSync()) testDir.deleteSync(recursive: true);
  });

  test('considers all json files', () async {
    final fileA = File(p.join(testDir.path, 'coverage_a.json'));
    fileA.createSync();
    final fileB = File(p.join(testDir.path, 'coverage_b.json'));
    fileB.createSync();
    final fileC = File(p.join(testDir.path, 'not_coverage.foo'));
    fileC.createSync();

    final files = filesToProcess(testDir.path);
    expect(files.length, equals(2));
    expect(
      files.map((f) => f.path),
      containsAll([endsWith('coverage_a.json'), endsWith('coverage_b.json')]),
    );
  });

  group('files that were never loaded', () {
    late String root;
    late String input;

    String write(String relativePath, String content) {
      final file = File(p.join(root, relativePath))
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
      return file.path;
    }

    Future<TestProcess> formatCoverage(List<String> args) async =>
        TestProcess.start(Platform.resolvedExecutable, [
          '--packages=${await Isolate.packageConfig}',
          p.absolute('bin', 'format_coverage.dart'),
          '--in=$input',
          ...args,
        ], workingDirectory: root);

    /// The base names of the files reported in lcov format.
    Future<List<String>> reportedFiles(List<String> args) async {
      final process = await formatCoverage(['--lcov', ...args]);
      final lines = await process.stdout.rest.toList();
      await process.shouldExit(0);
      return [
        for (final line in lines)
          if (line.startsWith('SF:')) p.basename(line.substring(3)),
      ];
    }

    setUp(() {
      root = testDir.resolveSymbolicLinksSync();
      write('pubspec.yaml', 'name: root_pkg\nworkspace:\n  - pkgs/member\n');
      write('lib/src/covered.dart', 'void a() {}\nvoid b() {}\n');
      write('lib/src/uncovered.dart', '\n\n\n\n\nvoid c() {}\n');
      write('lib/other/other.dart', 'void d() {}\n');
      write('pkgs/member/pubspec.yaml', 'name: member\n');
      write('pkgs/member/lib/src/loaded.dart', 'void e() {}\n');
      write('pkgs/member/lib/src/member.dart', 'void f() {}\n');
      write(
        '.dart_tool/package_config.json',
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {'name': 'root_pkg', 'rootUri': '../', 'packageUri': 'lib/'},
            {
              'name': 'member',
              'rootUri': '../pkgs/member',
              'packageUri': 'lib/',
            },
          ],
        }),
      );
      input = write(
        'coverage.json',
        jsonEncode({
          'type': 'CodeCoverage',
          'coverage': [
            {
              'source': 'package:root_pkg/src/covered.dart',
              'hits': [1, 1, 2, 1],
            },
            {
              'source': 'package:member/src/loaded.dart',
              'hits': [1, 1],
            },
          ],
        }),
      );
    });

    test('are reported under lib/src by default', () async {
      expect(await reportedFiles([]), [
        'covered.dart',
        'loaded.dart',
        'uncovered.dart',
        'member.dart',
      ]);
    });

    test('are found by a glob that contains a comma', () async {
      expect(await reportedFiles(['--include-uncovered=lib/{src,other}/**']), [
        'covered.dart',
        'loaded.dart',
        'other.dart',
        'uncovered.dart',
      ]);
    });

    test('are limited by --scope-output, like loaded files', () async {
      expect(await reportedFiles(['--scope-output=member']), [
        'loaded.dart',
        'member.dart',
      ]);
    });

    test('are left out if they match --ignore-files', () async {
      expect(await reportedFiles(['--ignore-files=**/uncovered.dart']), [
        'covered.dart',
        'loaded.dart',
        'member.dart',
      ]);
    });

    test('are not searched for with --bazel', () async {
      final process = await formatCoverage([
        '--lcov',
        '--bazel',
        '--include-uncovered=**',
      ]);

      expect(
        await process.stdout.rest.toList(),
        isNot(contains(endsWith('uncovered.dart'))),
      );
      await expectLater(
        process.stderr,
        emitsThrough(contains('ignoring --include-uncovered')),
      );
      await process.shouldExit(0);
    });

    test('count toward --fail-under', () async {
      final output = p.join(root, 'lcov.info');

      final process = await formatCoverage([
        '--lcov',
        '--out=$output',
        '--scope-output=root_pkg',
        '--fail-under=100',
      ]);

      // 2 covered lines and 6 in the file that was never loaded.
      await expectLater(
        process.stdout,
        emitsThrough(contains('Coverage 25.00% is less than required')),
      );
      await process.shouldExit(1);
      expect(File(output).readAsStringSync(), contains('uncovered.dart'));
    });
  }, tags: 'integration');
}
