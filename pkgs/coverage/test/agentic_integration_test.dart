// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

@Tags(['integration'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:test_descriptor/test_descriptor.dart' as d;

import 'test_util.dart';

final _pkgDir = p.absolute('');
final _agenticPath = p.join(_pkgDir, 'bin', 'agentic.dart');

const _fixturePkgName = 'agentic_integration_fixture';

Future<ProcessResult> _run(List<String> args, {String? workingDirectory}) =>
    Process.run(
      Platform.executable,
      args,
      workingDirectory: workingDirectory ?? d.sandbox,
      environment: testPubCacheEnv,
    );

Map<String, Object?> _decodeStdoutJson(ProcessResult result) {
  final raw = (result.stdout as String).trim();
  expect(raw, isNotEmpty, reason: 'stderr:\n${result.stderr}');
  return jsonDecode(raw) as Map<String, Object?>;
}

void main() {
  setUpAll(() async {
    await d.file('pubspec.yaml', '''
name: $_fixturePkgName
publish_to: none

environment:
  sdk: ^3.9.0

dev_dependencies:
  coverage: any
  test: ^1.24.0

dependency_overrides:
  coverage:
    path: $_pkgDir
''').create();

    await d.dir('lib', [
      d.file('math.dart', '''
int sum(int a, int b) {
  return a + b;
}

int product(int a, int b) {
  final result = a * b;
  return result;
}

int ignoredHelper(int x) => x + 1; // coverage:ignore-line

// coverage:ignore-start
int ignoredBlock(int x) {
  return x - 1;
}
// coverage:ignore-end
'''),
      d.file('many.dart', '''
int branch(int x) {
  var total = 0;
  if (x == 1) {
    total += 1;
  }
  if (x == 2) {
    total += 2;
    total += 20;
    total += 200;
  }
  if (x == 3) {
    total += 3;
    total += 30;
  }
  if (x == 4) {
    total += 4;
    total += 40;
    total += 400;
    total += 4000;
  }
  if (x == 5) {
    total += 5;
    total += 50;
  }
  if (x == 6) {
    total += 6;
  }
  if (x == 7) {
    total += 7;
    total += 70;
    total += 700;
  }
  return total;
}
'''),
      d.file('ignored_only.dart', '''
// coverage:ignore-file
int alwaysIgnored(int x) => x * 2;
'''),
      d.file('covered.dart', '''
int alwaysCovered(int x) => x + 1;
'''),
    ]).create();

    await d.dir('test', [
      d.file('math_test.dart', '''
import 'package:$_fixturePkgName/math.dart';
import 'package:test/test.dart';

void main() {
  test('sum', () {
    expect(sum(2, 3), 5);
  });

  test('product', () {
    expect(product(2, 3), 6);
  });

  test('failing_test', () {
    expect(sum(1, 1), 99);
  }, tags: ['fail']);
}
'''),
    ]).create();

    await d.dir('tool', [
      d.file('custom_runner.dart', '''
import 'package:$_fixturePkgName/math.dart';

void main() {
  print('product=\${product(3, 4)}');
}
'''),
      d.file('multi_runner.dart', '''
import 'package:$_fixturePkgName/covered.dart';
import 'package:$_fixturePkgName/ignored_only.dart';
import 'package:$_fixturePkgName/many.dart';
import 'package:$_fixturePkgName/math.dart';

void main() {
  print(
    '\${alwaysCovered(1)} \${sum(1, 2)} \${branch(0)} \${alwaysIgnored(3)}',
  );
}
'''),
    ]).create();

    final pubGet = await _run(['pub', 'get']);
    expect(pubGet.exitCode, 0, reason: '${pubGet.stdout}\n${pubGet.stderr}');
  });

  test(
    'returns coverage and files JSON for partial test run with no coverage dir',
    () async {
      final result = await _run([
        'run',
        _agenticPath,
        '--',
        'test',
        '-N',
        'sum',
      ]);

      expect(result.exitCode, 0, reason: 'stderr:\n${result.stderr}');
      final json = _decodeStdoutJson(result);
      expect(json.keys.toList(), ['coverage', 'files']);
      expect(json, {
        'coverage': {'percent': 50.0, 'uncovered_lines': 2, 'total_lines': 4},
        'files': [
          {
            'file': p.join('lib', 'math.dart'),
            'percent': 50.0,
            'uncovered_lines': 2,
            'uncovered_ranges': ['5-6'],
          },
        ],
      });

      expect(Directory(p.join(d.sandbox, 'coverage')).existsSync(), isFalse);
    },
  );

  test(
    'returns empty files list at 100% coverage respecting ignore comments',
    () async {
      final result = await _run([
        'run',
        _agenticPath,
        '--',
        'test',
        '-x',
        'fail',
      ]);

      expect(result.exitCode, 0, reason: 'stderr:\n${result.stderr}');
      final json = _decodeStdoutJson(result);
      expect(json.keys.toList(), ['coverage', 'files']);
      expect(json, {
        'coverage': {'percent': 100.0, 'uncovered_lines': 0, 'total_lines': 4},
        'files': <Object?>[],
      });
    },
  );

  test('sorts multi-file results by uncovered_lines desc with accurate ranges '
      'and omits covered and ignored files', () async {
    final result = await _run([
      'run',
      _agenticPath,
      '--',
      'tool/multi_runner.dart',
    ]);

    expect(result.exitCode, 0, reason: 'stderr:\n${result.stderr}');
    final json = _decodeStdoutJson(result);
    expect(json.keys.toList(), ['coverage', 'files']);

    final coverage = json['coverage'] as Map<String, Object?>;
    expect(coverage.keys.toList(), [
      'percent',
      'uncovered_lines',
      'total_lines',
    ]);
    expect(coverage['uncovered_lines'], 18);
    final totalLines = coverage['total_lines'] as int;
    expect(totalLines, greaterThan(18));
    final totalPercent = coverage['percent'] as double;
    expect((totalPercent * 100).round() / 100, totalPercent);

    final files = (json['files'] as List<Object?>).cast<Map<String, Object?>>();
    final manyPath = p.join('lib', 'many.dart');
    final mathPath = p.join('lib', 'math.dart');
    expect([for (final f in files) f['file']], [manyPath, mathPath]);

    final manyEntry = files[0];
    expect(manyEntry.keys.toList(), [
      'file',
      'percent',
      'uncovered_lines',
      'uncovered_ranges',
    ]);
    expect(manyEntry['uncovered_lines'], 16);
    final manyPercent = manyEntry['percent'] as double;
    expect(manyPercent, greaterThan(0.0));
    expect(manyPercent, lessThan(100.0));
    expect((manyPercent * 100).round() / 100, manyPercent);
    expect(manyEntry['uncovered_ranges'], [
      '4',
      '7-9',
      '12-13',
      '16-19',
      '22-23',
      '26',
      '29-31',
    ]);

    expect(files[1], {
      'file': mathPath,
      'percent': 50.0,
      'uncovered_lines': 2,
      'uncovered_ranges': ['5-6'],
    });
  });

  test('returns test_failed JSON with non-zero exit on failing test', () async {
    final result = await _run([
      'run',
      _agenticPath,
      '--',
      'test',
      '-N',
      'failing_test',
    ]);

    expect(result.exitCode, isNot(0));
    final json = _decodeStdoutJson(result);
    expect(json.keys.toList(), ['status', 'exit_code', 'test_output']);
    expect(json['status'], 'test_failed');
    expect(json['exit_code'], isNot(0));
    expect(json['test_output'], contains('Expected: <99>'));
  });

  test('supports custom Dart command after --', () async {
    final result = await _run([
      'run',
      _agenticPath,
      '--',
      'tool/custom_runner.dart',
    ]);

    expect(result.exitCode, 0, reason: 'stderr:\n${result.stderr}');
    final json = _decodeStdoutJson(result);
    expect(json, {
      'coverage': {'percent': 50.0, 'uncovered_lines': 2, 'total_lines': 4},
      'files': [
        {
          'file': p.join('lib', 'math.dart'),
          'percent': 50.0,
          'uncovered_lines': 2,
          'uncovered_ranges': ['1-2'],
        },
      ],
    });
  });

  test('works when invoked via dart run coverage:agentic', () async {
    final result = await _run([
      'run',
      'coverage:agentic',
      '--',
      'test',
      '-N',
      'sum',
    ]);

    expect(result.exitCode, 0, reason: 'stderr:\n${result.stderr}');
    final json = _decodeStdoutJson(result);
    expect(json.keys.toList(), ['coverage', 'files']);
    expect((json['coverage'] as Map<String, Object?>)['percent'], 50.0);
  });

  test('--help prints usage and exits 0', () async {
    final result = await _run(['run', _agenticPath, '--help']);
    expect(result.exitCode, 0);
    expect(result.stdout, contains('Usage:'));
    expect(result.stdout, contains('Options:'));
    expect(result.stdout, contains('--package'));
    expect(result.stdout, contains('--scope-output'));
    expect(result.stdout, contains('Output:'));
    expect(result.stdout, contains('uncovered_ranges'));
    expect(result.stdout, contains('test_failed'));
    expect(result.stdout, contains('Workflow:'));
    expect(result.stdout, contains('dart test'));
    expect(result.stdout, contains('Ignoring lines:'));
    expect(result.stdout, contains('// coverage:ignore-line'));
    expect(result.stdout, contains('// coverage:ignore-start'));
    expect(result.stdout, contains('// coverage:ignore-file'));
  });

  test(
    'rejects invalid flags on stderr with empty stdout and exit 1',
    () async {
      await d.dir('empty_dir').create();
      for (final badArgs in [
        const ['--package=/no/such/dir/for_agentic_test'],
        ['--package', p.join(d.sandbox, 'empty_dir')],
        const ['--unknown-flag'],
      ]) {
        final result = await _run(['run', _agenticPath, ...badArgs]);
        expect(result.exitCode, 1, reason: 'args=$badArgs');
        expect(result.stdout, isEmpty, reason: 'args=$badArgs');
        expect(result.stderr, isNotEmpty, reason: 'args=$badArgs');
      }
    },
  );

  test('--package runs against a target package from a different working '
      'directory', () async {
    final result = await _run([
      'run',
      _agenticPath,
      '--package',
      d.sandbox,
      '--',
      'tool/custom_runner.dart',
    ], workingDirectory: _pkgDir);

    expect(result.exitCode, 0, reason: 'stderr:\n${result.stderr}');
    final json = _decodeStdoutJson(result);
    expect(json, {
      'coverage': {'percent': 50.0, 'uncovered_lines': 2, 'total_lines': 4},
      'files': [
        {
          'file': p.join('lib', 'math.dart'),
          'percent': 50.0,
          'uncovered_lines': 2,
          'uncovered_ranges': ['1-2'],
        },
      ],
    });
  });

  test('--scope-output filters reported packages', () async {
    final emptyScopeResult = await _run([
      'run',
      _agenticPath,
      '--scope-output',
      'non_matching_pkg',
      '--',
      'tool/custom_runner.dart',
    ]);
    expect(
      emptyScopeResult.exitCode,
      0,
      reason: 'stderr:\n${emptyScopeResult.stderr}',
    );
    expect(_decodeStdoutJson(emptyScopeResult), {
      'coverage': {'percent': 0.0, 'uncovered_lines': 0, 'total_lines': 0},
      'files': <Object?>[],
    });

    final matchingScopeResult = await _run([
      'run',
      _agenticPath,
      '--scope-output',
      _fixturePkgName,
      '--',
      'tool/custom_runner.dart',
    ]);
    expect(
      matchingScopeResult.exitCode,
      0,
      reason: 'stderr:\n${matchingScopeResult.stderr}',
    );
    final json = _decodeStdoutJson(matchingScopeResult);
    expect((json['coverage'] as Map<String, Object?>)['total_lines'], 4);
    expect(json['files'] as List<Object?>, hasLength(1));
  });
}
