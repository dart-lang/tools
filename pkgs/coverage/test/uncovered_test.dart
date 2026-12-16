// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

import 'package:coverage/coverage.dart';
import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  late String root;
  late Resolver resolver;
  late Map<String, HitMap> hitmap;

  String write(String relativePath, String content) {
    final file = File(p.join(root, relativePath))
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
    return file.path;
  }

  /// Creates a resolver for packages in [root], given as their names and
  /// relative paths.
  Future<Resolver> resolverFor(Map<String, String> packages) {
    write(
      '.dart_tool/package_config.json',
      jsonEncode({
        'configVersion': 2,
        'packages': [
          for (final MapEntry(key: name, value: path) in packages.entries)
            {'name': name, 'rootUri': '../$path', 'packageUri': 'lib/'},
        ],
      }),
    );
    return Resolver.create(packagePath: root);
  }

  setUp(() async {
    final tempDir = Directory.systemTemp.createTempSync('coverage_uncovered_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    root = tempDir.resolveSymbolicLinksSync();
    final covered = write('lib/src/covered.dart', 'void a() {\n  print(1);\n}');
    write('lib/src/uncovered.dart', '// A comment.\n\nvoid b() {}\n');
    write('lib/src/exports.dart', "export 'covered.dart'\n    show a;\n");
    write('tool/script.dart', 'void main() {}\n');
    write('.dart_tool/lib/src/hidden.dart', 'void c() {}\n');
    resolver = await Resolver.create(packagePath: root);
    hitmap = {
      p.toUri(covered).toString(): HitMap({1: 1, 2: 1}),
    };
  });

  Glob glob(String pattern) => Glob(pattern, context: p.Context(current: root));

  bool inLibSrc(String path) => glob('**/lib/src/**').matches(path);

  List<String> find({
    Resolver? from,
    bool Function(String path)? include,
    List<String>? reportOn,
    Set<Glob>? ignoreGlobs,
    Set<String> scopeOutput = const {},
    bool checkIgnoredLines = false,
  }) => [
    for (final path in findUncoveredFiles(
      hitmap,
      from ?? resolver,
      include: include ?? inLibSrc,
      reportOn: reportOn,
      ignoreGlobs: ignoreGlobs,
      scopeOutput: scopeOutput,
      checkIgnoredLines: checkIgnoredLines,
    ).keys)
      p.basename(path),
  ];

  test('reports every line of the unloaded files with zero hits', () {
    final files = findUncoveredFiles(hitmap, resolver, include: inLibSrc);

    expect(files.keys, [
      p.join(root, 'lib', 'src', 'exports.dart'),
      p.join(root, 'lib', 'src', 'uncovered.dart'),
    ]);
    expect(files.values.first.lineHits, {1: 0, 2: 0});
    expect(files.values.last.lineHits, {1: 0, 2: 0, 3: 0});
  });

  test('only searches reportOn when it is given', () {
    final tool = p.join(root, 'tool');

    expect(find(include: (_) => true, reportOn: [tool]), ['script.dart']);
    expect(
      find(include: (_) => true, reportOn: [p.join(tool, 'script.dart')]),
      ['script.dart'],
    );
  });

  test('leaves out files that match ignoreGlobs', () {
    expect(find(ignoreGlobs: {glob('**/uncovered.dart')}), ['exports.dart']);
  });

  test('does not report loaded files of a symlinked package', () async {
    final link = Link('${root}_link')..createSync(root);
    addTearDown(link.deleteSync);

    expect(find(from: await Resolver.create(packagePath: link.path)), [
      'exports.dart',
      'uncovered.dart',
    ]);
  }, testOn: '!windows');

  test('honors ignore comments when asked to', () {
    write('lib/src/skipped.dart', '// coverage:ignore-file\nvoid d() {}\n');
    write('lib/src/partly.dart', 'void e() {} // coverage:ignore-line\n\n');

    expect(find(), contains('skipped.dart'));

    final files = findUncoveredFiles(
      hitmap,
      resolver,
      include: inLibSrc,
      checkIgnoredLines: true,
    );
    expect(files.keys.map(p.basename), isNot(contains('skipped.dart')));
    expect(files[p.join(root, 'lib', 'src', 'partly.dart')]!.lineHits, {2: 0});
  });

  test('leaves out empty and unreadable files', () {
    write('lib/src/empty.dart', '');
    File(
      p.join(root, 'lib', 'src', 'latin1.dart'),
    ).writeAsBytesSync([...utf8.encode('// caf'), 0xe9]);

    expect(find(), ['exports.dart', 'uncovered.dart']);
  });

  test('finds nothing with a Bazel resolver', () {
    expect(find(from: BazelResolver(), reportOn: [root]), isEmpty);
  });

  group('nested packages', () {
    setUp(() async {
      write('pubspec.yaml', 'name: root_pkg\n');
      write('pkgs/member/pubspec.yaml', 'name: member\n');
      write('pkgs/member/lib/src/member.dart', 'void d() {}\n');
      write('example/pubspec.yaml', 'name: example\n');
      write('example/lib/src/example.dart', 'void e() {}\n');
      resolver = await resolverFor({'root_pkg': '', 'member': 'pkgs/member'});
    });

    test('are only searched if they are in the package config', () {
      expect(find(), ['exports.dart', 'uncovered.dart', 'member.dart']);
    });

    test('are limited by scopeOutput', () {
      expect(find(scopeOutput: {'member'}), ['member.dart']);
      expect(find(scopeOutput: {'root_pkg'}), [
        'exports.dart',
        'uncovered.dart',
      ]);
      expect(find(scopeOutput: {'other'}), isEmpty);
    });

    test('are recognized when reportOn is inside one', () {
      final memberSrc = p.join(root, 'pkgs', 'member', 'lib', 'src');

      expect(find(reportOn: [memberSrc], scopeOutput: {'member'}), [
        'member.dart',
      ]);
      expect(find(reportOn: [memberSrc], scopeOutput: {'root_pkg'}), isEmpty);
    });
  });
}
