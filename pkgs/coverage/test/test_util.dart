// Copyright (c) 2015, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:test_descriptor/test_descriptor.dart' as d;
import 'package:test_process/test_process.dart';

final String testAppPath = p.join('test', 'test_files', 'test_app.dart');

final String _packageRoot = () {
  final libUri = Isolate.resolvePackageUriSync(
    Uri.parse('package:coverage/coverage.dart'),
  );
  if (libUri == null) {
    throw StateError('Could not resolve package:coverage/coverage.dart');
  }
  return File.fromUri(libUri).parent.parent.path;
}();

String _pubCachePath(String suiteName) =>
    p.join(_packageRoot, 'var', 'pub-cache', suiteName);

/// Returns an isolated `PUB_CACHE` environment for the given test [suiteName].
///
/// Uses a per-suite subdirectory under the gitignored `var/pub-cache/` outside
/// `test/` so cached packages are never picked up by `dart test`, parallel
/// suites do not contend on the same cache, and `pkgs/coverage`'s
/// `.dart_tool/package_config.json` remains valid after
/// `dart pub global activate -s path`.
Map<String, String> testPubCacheEnv(String suiteName) => {
  'PUB_CACHE': _pubCachePath(suiteName),
};

/// Creates a temporary directory with [prefix] and registers teardown cleanup
/// that retries [FileSystemException]s (e.g. transient Windows file locks left
/// briefly after child processes exit).
Directory createTempDirWithRetryingTearDown(String prefix) {
  final dir = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() async {
    const maxAttempts = 15;
    for (var attempt = 1; ; attempt++) {
      if (!dir.existsSync()) return;
      try {
        await dir.delete(recursive: true);
        return;
      } on FileSystemException {
        if (attempt >= maxAttempts) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 200));
      }
    }
  });
  return dir;
}

/// Creates a Dart package in a fresh temporary directory with a `pubspec.yaml`
/// and [entries], runs `dart pub get` using [testPubCacheEnv], and registers
/// retrying teardown cleanup.
Future<String> createSandboxPackage({
  required String name,
  required String pubCacheSuite,
  required List<d.Descriptor> entries,
  bool includeCoverageDep = false,
}) async {
  final dir = createTempDirWithRetryingTearDown('coverage_sandbox_');

  final coverageDevDep = includeCoverageDep ? '\n  coverage: any' : '';
  final coverageOverride = includeCoverageDep
      ? '\ndependency_overrides:\n  coverage:\n    path: $_packageRoot\n'
      : '';
  await d
      .file('pubspec.yaml', '''
name: $name
publish_to: none

environment:
  sdk: ^3.9.0

dev_dependencies:
  test: any$coverageDevDep
$coverageOverride''')
      .create(dir.path);

  for (final entry in entries) {
    await entry.create(dir.path);
  }

  final pubGet = await Process.run(
    Platform.executable,
    ['pub', 'get'],
    workingDirectory: dir.path,
    environment: testPubCacheEnv(pubCacheSuite),
  );
  expect(pubGet.exitCode, 0, reason: '${pubGet.stdout}\n${pubGet.stderr}');
  return dir.path;
}

const Duration timeout = Duration(seconds: 60);

Future<TestProcess> runTestApp() =>
    TestProcess.start(Platform.resolvedExecutable, [
      '--enable-vm-service=0',
      '--pause_isolates_on_exit',
      '--branch-coverage',
      testAppPath,
    ]);

List<Map<String, dynamic>> coverageDataFromJson(Map<String, dynamic> json) {
  expect(json.keys, unorderedEquals(<String>['type', 'coverage']));
  expect(json, containsPair('type', 'CodeCoverage'));

  return (json['coverage'] as List).cast<Map<String, dynamic>>();
}

final _versionPattern = RegExp('([0-9]+)\\.([0-9]+)\\.([0-9]+)');

bool platformVersionCheck(int minMajor, int minMinor) {
  final match = _versionPattern.matchAsPrefix(Platform.version);
  if (match == null) return false;
  if (match.groupCount < 3) return false;
  final major = int.parse(match.group(1)!);
  final minor = int.parse(match.group(2)!);
  return major > minMajor || (major == minMajor && minor >= minMinor);
}

/// Returns a mapping of (URL: (function_name: hit_count)) from [sources].
Map<String, Map<String, int>> functionInfoFromSources(
  Map<String, List<Map<dynamic, dynamic>>> sources,
) {
  Map<int, String> getFuncNames(List list) {
    return {
      for (var i = 0; i < list.length; i += 2)
        list[i] as int: list[i + 1] as String,
    };
  }

  Map<int, int> getFuncHits(List list) {
    return {
      for (var i = 0; i < list.length; i += 2)
        list[i] as int: list[i + 1] as int,
    };
  }

  return {
    for (var entry in sources.entries)
      entry.key: entry.value.fold({}, (previousValue, element) {
        expect(element['source'], entry.key);
        final names = getFuncNames(element['funcNames'] as List);
        final hits = getFuncHits(element['funcHits'] as List);

        for (var pair in hits.entries) {
          previousValue[names[pair.key]!] =
              (previousValue[names[pair.key]!] ?? 0) + pair.value;
        }

        return previousValue;
      }),
  };
}

Map<String, Map<int, int>> lineHitsFromSources(
  Map<String, List<Map<dynamic, dynamic>>> sources,
) {
  Map<int, int> parseHits(List list) {
    return {
      for (var i = 0; i < list.length; i += 2)
        list[i] as int: list[i + 1] as int,
    };
  }

  return {
    for (var entry in sources.entries)
      entry.key: entry.value.fold(<int, int>{}, (previousValue, element) {
        final hits = parseHits(element['hits'] as List);
        for (var pair in hits.entries) {
          previousValue[pair.key] = (previousValue[pair.key] ?? 0) + pair.value;
        }
        return previousValue;
      }),
  };
}

extension ListTestExtension on List {
  Map<String, List<Map<dynamic, dynamic>>> sources() => cast<Map>().fold(
    <String, List<Map>>{},
    (Map<String, List<Map>> map, value) {
      final sourceUri = value['source'] as String;
      map.putIfAbsent(sourceUri, () => <Map>[]).add(value);
      return map;
    },
  );
}
