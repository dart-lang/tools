// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

@Tags(['integration'])
library;

import 'dart:io';
import 'dart:isolate';

import 'package:coverage/coverage.dart';
import 'package:coverage/src/uncovered.dart';
import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:test_process/test_process.dart';

void main() {
  late Directory tempDir;
  late String root;
  late Resolver resolver;
  late Map<String, HitMap> hitmap;

  String write(String relativePath, String content) {
    final file = File(p.join(root, relativePath))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
    return file.path;
  }

  setUp(() async {
    tempDir = Directory.systemTemp.createTempSync('coverage_uncovered_');
    root = tempDir.resolveSymbolicLinksSync();
    final covered = write('lib/src/covered.dart', 'void a() {\n  print(1);\n}');
    write('lib/src/uncovered.dart', '''
// A comment.
import 'dart:io';

/* A block
   comment. */
void b() {
  print(2);
}
''');
    write('lib/src/exports.dart', "export 'covered.dart'\n    show a;\n");
    write('tool/script.dart', 'void main() {}\n');
    write('.dart_tool/lib/src/hidden.dart', 'void c() {}\n');
    resolver = await Resolver.create(packagePath: root);
    hitmap = {
      p.toUri(covered).toString(): HitMap({1: 1, 2: 1}),
    };
  });

  tearDown(() => tempDir.deleteSync(recursive: true));

  String record(String relativePath, List<String> lines) => [
    'SF:${p.joinAll([root, ...relativePath.split('/')])}',
    ...lines,
    'end_of_record\n',
  ].join('\n');

  final uncoveredLines = ['DA:6,0', 'DA:7,0', 'LF:2', 'LH:0'];

  test('formatLcov ignores unloaded files by default', () {
    final lcov = hitmap.formatLcov(resolver, reportOn: [root]);

    expect(lcov, isNot(contains('uncovered.dart')));
  });

  test('without includeUncovered the output only has loaded files', () async {
    final covered = p.join(root, 'lib', 'src', 'covered.dart');

    expect(
      hitmap.formatLcov(resolver),
      'SF:$covered\nDA:1,1\nDA:2,1\nLF:2\nLH:2\nend_of_record\n',
    );
    expect(
      await hitmap.prettyPrint(resolver, Loader()),
      '$covered\n      1|void a() {\n      1|  print(1);\n       |}\n',
    );
  });

  test('findUncoveredFiles lists the unloaded files with zero hits', () {
    final files = findUncoveredFiles(
      hitmap,
      resolver,
      include: FileHitMapsFormatter.isInLibSrc,
    );

    // exports.dart only has a directive, so it has no lines to report.
    expect(files.keys, [p.join(root, 'lib', 'src', 'uncovered.dart')]);
    expect(files.values.single.lineHits, {6: 0, 7: 0});
  });

  test('formatLcov includes unloaded files under lib/src', () {
    final lcov = hitmap.formatLcov(
      resolver,
      includeUncovered: FileHitMapsFormatter.isInLibSrc,
    );

    expect(lcov, contains(record('lib/src/uncovered.dart', uncoveredLines)));
    expect('SF:'.allMatches(lcov), hasLength(2));
  });

  test('formatLcov applies basePath, reportOn and ignoreGlobs', () {
    final lcov = hitmap.formatLcov(
      resolver,
      basePath: root,
      reportOn: [p.join(root, 'tool')],
      includeUncovered: (_) => true,
    );
    expect(lcov, startsWith('SF:${p.join('tool', 'script.dart')}\n'));
    expect('SF:'.allMatches(lcov), hasLength(1));

    final ignored = hitmap.formatLcov(
      resolver,
      ignoreGlobs: {
        Glob('**/uncovered.dart', context: p.Context(current: root)),
      },
      includeUncovered: FileHitMapsFormatter.isInLibSrc,
    );
    expect(ignored, isNot(contains('uncovered.dart')));
  });

  test('a symlinked package does not report loaded files twice', () async {
    final link = Link('${root}_link')..createSync(root);
    addTearDown(link.deleteSync);

    final lcov = hitmap.formatLcov(
      await Resolver.create(packagePath: link.path),
      includeUncovered: FileHitMapsFormatter.isInLibSrc,
    );

    expect('SF:'.allMatches(lcov), hasLength(2));
  }, testOn: '!windows');

  test('formatLcov honors ignore comments when asked to', () {
    write('lib/src/skipped.dart', '// coverage:ignore-file\nvoid d() {}\n');
    write('lib/src/partly.dart', 'void e() {} // coverage:ignore-line\n');

    final lcov = hitmap.formatLcov(
      resolver,
      includeUncovered: FileHitMapsFormatter.isInLibSrc,
      checkIgnoredLines: true,
    );

    expect(lcov, isNot(contains('skipped.dart')));
    expect(lcov, isNot(contains('partly.dart')));
  });

  test('prettyPrint includes unloaded files in every mode', () async {
    for (final (funcs, branches) in [
      (false, false),
      (true, false),
      (false, true),
    ]) {
      final output = await <String, HitMap>{}.prettyPrint(
        resolver,
        Loader(),
        includeUncovered: (path) => path.endsWith('uncovered.dart'),
        reportFuncs: funcs,
        reportBranches: branches,
      );

      expect(output, contains('uncovered.dart'));
      expect(
        output,
        contains(funcs || branches ? '       |  print(2);' : '      0|  print'),
      );
    }
  });

  test('files with nothing to execute are left out', () {
    write('lib/src/interface.dart', '''
typedef Callback = void Function(String);

const names = ['a => b', 'f() {'];

// bool f() => true;
abstract class Shape {
  double get area;
  void draw({bool fill});
}

enum Color { red, green }
''');
    write('lib/src/data.dart', '''
class Point {
  final int x;
  Point(this.x);
}
''');
    write('lib/src/globs.dart', '''
const pattern = 'lib/**';

int zero() => 0;
''');

    final files = findUncoveredFiles(
      hitmap,
      resolver,
      include: FileHitMapsFormatter.isInLibSrc,
    );

    expect(files.keys.map(p.basename), [
      'data.dart',
      'globs.dart',
      'uncovered.dart',
    ]);
  });

  test('a constructor with named parameters counts as code', () {
    write('lib/src/named.dart', '''
class Point {
  final int x;
  Point({required this.x});
}
''');

    final files = findUncoveredFiles(
      hitmap,
      resolver,
      include: (path) => path.endsWith('named.dart'),
    );

    expect(files.keys.map(p.basename), ['named.dart']);
  });

  test('code that looks like a directive or follows a comment counts', () {
    write('lib/src/lines.dart', '''
void f(List part) {
  part.clear();
  /* before */ print(part);
  print(part); /* a comment
  still the comment
  */
}
''');

    final files = findUncoveredFiles(
      hitmap,
      resolver,
      include: (path) => path.endsWith('lines.dart'),
    );

    expect(files.values.single.lineHits.keys, [1, 2, 3, 4]);
  });

  test('only nested packages in the workspace are searched', () {
    write('pkgs/member/pubspec.yaml', 'name: member\nresolution: workspace\n');
    write('pkgs/member/lib/src/member.dart', 'void d() {}\n');
    write('example/pubspec.yaml', 'name: example\n');
    write('example/lib/src/example.dart', 'void e() {}\n');

    final files = findUncoveredFiles(
      hitmap,
      resolver,
      include: FileHitMapsFormatter.isInLibSrc,
    );

    expect(files.keys.map(p.basename), ['uncovered.dart', 'member.dart']);
  });

  test('format_coverage --bazel does not search for files', () async {
    final input = write(
      'coverage.json',
      '{"type": "CodeCoverage", "coverage": []}',
    );

    final process = await TestProcess.start(Platform.resolvedExecutable, [
      '--packages=${await Isolate.packageConfig}',
      p.absolute('bin', 'format_coverage.dart'),
      '--lcov',
      '--bazel',
      '--in=$input',
    ], workingDirectory: root);

    expect(await process.stdout.rest.toList(), isEmpty);
    await process.shouldExit(0);
  });

  test(
    'format_coverage --include-uncovered counts toward --fail-under',
    () async {
      final input = write(
        'coverage.json',
        '{"type": "CodeCoverage", "coverage": [{"source": '
            '"${p.toUri(p.join(root, 'lib/src/covered.dart'))}", '
            '"hits": [1, 1, 2, 1]}]}',
      );
      final output = p.join(root, 'lcov.info');

      final process = await TestProcess.start(Platform.resolvedExecutable, [
        p.join('bin', 'format_coverage.dart'),
        '--lcov',
        '--package=$root',
        '--in=$input',
        '--out=$output',
        '--include-uncovered=**/lib/src/**',
        '--fail-under=100',
      ]);

      await expectLater(
        process.stdout,
        emitsThrough(contains('Coverage 50.00% is less than required')),
      );
      await process.shouldExit(1);
      expect(File(output).readAsStringSync(), contains('uncovered.dart'));
    },
  );
}
