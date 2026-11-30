// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:io';
import 'dart:isolate';

import 'package:api_summary/model.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

void main() {
  late String pkgDir;

  setUpAll(() async {
    final modelUri = await Isolate.resolvePackageUri(
      Uri.parse('package:api_summary/model.dart'),
    );
    pkgDir = p.dirname(p.dirname(modelUri!.toFilePath()));
  });

  test('apiSummaryVersion matches pubspec.yaml version', () {
    final pubspecContent = File(
      p.join(pkgDir, 'pubspec.yaml'),
    ).readAsStringSync();
    final yaml = loadYaml(pubspecContent) as YamlMap;
    expect(apiSummaryVersion, equals(yaml['version']));
    expect(apiSummaryToolVersion, equals('api_summary:$apiSummaryVersion'));
  });

  test('model.dart round-trips ApiSummary and renders text summary', () {
    final summary = ApiSummary(
      name: 'example',
      environment: const {'sdk': '^3.12.0'},
      libraries: [
        ApiLibrary(
          uri: 'package:example/example.dart',
          isPublicEntryPoint: true,
          classes: [
            ApiClass(
              name: 'Greeter',
              typeParameters: const {},
              interfaces: const [],
              mixins: const [],
              modifiers: const [ApiClassModifier.isFinal],
              constructors: const [],
              methods: const [],
            ),
          ],
          enums: const [],
          mixins: const [],
          extensions: const [],
          extensionTypes: const [],
          functions: const [],
          typeAliases: const [],
        ),
      ],
    );

    final rehydrated = ApiSummary.fromJson(summary.toJson());
    expect(renderTextSummary(rehydrated), equals(summary.toString()));
    expect(renderTextSummary(rehydrated), contains('Greeter (class, final)'));
  });

  test(
    'model.dart excludes analysis-runner libraries and direct dart:io imports',
    () {
      final directivePattern = RegExp(
        r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''',
        multiLine: true,
      );
      final visited = <String>{};
      final queue = <String>[p.join(pkgDir, 'lib', 'model.dart')];
      final externalUris = <String>{};

      while (queue.isNotEmpty) {
        final current = p.normalize(queue.removeLast());
        if (!visited.add(current)) continue;
        final source = File(current).readAsStringSync();
        for (final match in directivePattern.allMatches(source)) {
          final target = match.group(1)!;
          if (target.startsWith('dart:') || target.startsWith('package:')) {
            externalUris.add(target);
          } else {
            queue.add(p.join(p.dirname(current), target));
          }
        }
      }

      expect(externalUris, isNot(contains('dart:io')));
      expect(externalUris, isNot(contains(startsWith('package:cli_util/'))));
      // Only `package:analyzer/dart/element/element.dart` is retained for 1.x
      // compatibility with static `*Facet.fromElement` helpers.
      expect(
        externalUris.where((u) => u.startsWith('package:')),
        unorderedEquals([
          'package:analyzer/dart/element/element.dart',
          'package:collection/collection.dart',
        ]),
      );
      expect(
        visited.map((f) => p.relative(f, from: pkgDir)),
        isNot(
          anyOf(
            contains(p.join('lib', 'api_summary.dart')),
            contains(p.join('lib', 'src', 'api_builder.dart')),
            contains(p.join('lib', 'src', 'verify.dart')),
            contains(p.join('lib', 'src', 'analyzer_extensions.dart')),
          ),
        ),
      );
    },
  );

  test('model.dart compiles cleanly for the web platform', () async {
    final tempDir = Directory.systemTemp.createTempSync('api_summary_web_');
    addTearDown(() => tempDir.deleteSync(recursive: true));

    final entryFile = File(p.join(tempDir.path, 'main.dart'))
      ..writeAsStringSync('''
import 'package:api_summary/model.dart';

void main() {
  final summary = ApiSummary.fromJson({
    'name': 'demo',
    'libraries': [
      {
        'uri': 'package:demo/demo.dart',
        'isPublicEntryPoint': true,
        'facets': [
          {'namespace': 'meta', 'contracts': ['experimental']},
          {'namespace': 'js', 'name': 'Demo'},
        ],
      },
    ],
  });
  if (renderTextSummary(summary).isEmpty || apiSummaryToolVersion.isEmpty) {
    throw StateError('Unexpected empty output');
  }
}
''');

    final packageConfigUri = await Isolate.packageConfig;
    final result = await Process.run(Platform.resolvedExecutable, [
      'compile',
      'js',
      '--cfe-only',
      '--packages=${packageConfigUri!.toFilePath()}',
      '-o',
      p.join(tempDir.path, 'out.dill'),
      entryFile.path,
    ]);
    expect(
      result.exitCode,
      0,
      reason: 'stdout:\n${result.stdout}\nstderr:\n${result.stderr}',
    );
  });
}
