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

final _pkgDir = p.absolute('');
final _agenticPath = p.join(_pkgDir, 'bin', 'agentic.dart');
final _pubCachePath = p.join(_pkgDir, 'var', 'pub-cache');
final _env = {'PUB_CACHE': _pubCachePath};

const _fixturePkgName = 'agentic_integration_fixture';

Future<ProcessResult> _run(List<String> args, {String? workingDirectory}) =>
    Process.run(
      Platform.executable,
      args,
      workingDirectory: workingDirectory ?? d.sandbox,
      environment: _env,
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
      d.file('many_runner.dart', '''
import 'package:$_fixturePkgName/many.dart';

void main() {
  print('branch=\${branch(0)}');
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
    'returns next_targets JSON for partial test run with no coverage dir',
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
      expect(json.keys.toList(), [
        'status',
        'coverage',
        'next_command',
        'targets',
      ]);
      expect(json['status'], 'next_targets');
      expect(json['next_command'], 'dart run coverage:agentic -- test -N sum');

      final coverage = json['coverage'] as Map<String, Object?>;
      expect(coverage.keys.toList(), [
        'uncovered_files',
        'percent',
        'uncovered_lines',
        'uncovered_blocks',
      ]);
      expect(coverage.containsKey('covered_lines'), isFalse);
      expect(coverage.containsKey('total_lines'), isFalse);
      expect(coverage['uncovered_files'], {
        p.join('lib', 'math.dart'): {'percent': 50.0, 'uncovered_lines': 2},
      });
      expect(coverage['uncovered_lines'], 2);
      expect(coverage['percent'], 50.0);
      expect(coverage['uncovered_blocks'], 1);

      final targets = (json['targets'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(targets, hasLength(1));
      final target = targets.single;
      expect(target['file'], p.join('lib', 'math.dart'));
      expect(target['start_line'], 5);
      expect(target['end_line'], 6);
      expect(target['uncovered_lines'], [5, 6]);
      final snippet = target['snippet'] as String;
      expect(snippet, contains('> 5 0 | int product(int a, int b) {'));
      expect(snippet, contains('> 6 0 |   final result = a * b;'));

      expect(Directory(p.join(d.sandbox, 'coverage')).existsSync(), isFalse);
    },
  );

  test(
    'returns complete JSON at 100% coverage respecting ignore comments',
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
      expect(json.keys.toList(), ['status', 'coverage', 'next_command']);
      expect(json['status'], 'complete');
      expect(json.containsKey('targets'), isFalse);

      final coverage = json['coverage'] as Map<String, Object?>;
      expect(coverage.keys.toList(), [
        'uncovered_files',
        'percent',
        'uncovered_lines',
        'uncovered_blocks',
      ]);
      expect(coverage.containsKey('covered_lines'), isFalse);
      expect(coverage.containsKey('total_lines'), isFalse);
      expect(coverage['uncovered_files'], isEmpty);
      expect(coverage['uncovered_lines'], 0);
      expect(coverage['percent'], 100.0);
      expect(coverage['uncovered_blocks'], 0);
    },
  );

  test('reports sorted per-file coverage before percent and omits covered and '
      'ignored files', () async {
    final result = await _run([
      'run',
      _agenticPath,
      '--',
      'tool/multi_runner.dart',
    ]);

    expect(result.exitCode, 0, reason: 'stderr:\n${result.stderr}');
    final json = _decodeStdoutJson(result);
    expect(json['status'], 'next_targets');

    final coverage = json['coverage'] as Map<String, Object?>;
    expect(coverage.keys.toList(), [
      'uncovered_files',
      'percent',
      'uncovered_lines',
      'uncovered_blocks',
    ]);
    expect(coverage.containsKey('covered_lines'), isFalse);
    expect(coverage.containsKey('total_lines'), isFalse);
    final files = coverage['uncovered_files'] as Map<String, Object?>;
    final manyPath = p.join('lib', 'many.dart');
    final mathPath = p.join('lib', 'math.dart');
    expect(files.keys.toList(), [manyPath, mathPath]);
    expect(files.containsKey(p.join('lib', 'covered.dart')), isFalse);
    expect(files.containsKey(p.join('lib', 'ignored_only.dart')), isFalse);
    expect(files[mathPath], {'percent': 50.0, 'uncovered_lines': 2});
    final manyEntry = files[manyPath] as Map<String, Object?>;
    expect(manyEntry.keys.toList(), ['percent', 'uncovered_lines']);
    expect(manyEntry.containsKey('covered_lines'), isFalse);
    expect(manyEntry.containsKey('total_lines'), isFalse);
    expect(manyEntry['uncovered_lines'], 16);
    final manyPercent = manyEntry['percent'] as double;
    expect(manyPercent, greaterThan(0.0));
    expect(manyPercent, lessThan(100.0));
    expect((manyPercent * 100).round() / 100, manyPercent);
    final totalPercent = coverage['percent'] as double;
    expect((totalPercent * 100).round() / 100, totalPercent);
    expect(coverage['uncovered_lines'], 18);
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
    expect(json['status'], 'test_failed');
    expect(json['exit_code'], isNot(0));
    expect(json['test_output'], contains('Expected: <99>'));
    expect(json.containsKey('coverage'), isFalse);
    expect(json.containsKey('targets'), isFalse);
    expect(
      json['next_command'],
      'dart run coverage:agentic -- test -N failing_test',
    );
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
    expect(json['status'], 'next_targets');

    final coverage = json['coverage'] as Map<String, Object?>;
    expect(coverage.keys.toList(), [
      'uncovered_files',
      'percent',
      'uncovered_lines',
      'uncovered_blocks',
    ]);
    expect(coverage.containsKey('covered_lines'), isFalse);
    expect(coverage.containsKey('total_lines'), isFalse);
    expect(coverage['uncovered_lines'], 2);
    expect(coverage['uncovered_blocks'], 1);

    final targets = (json['targets'] as List<Object?>)
        .cast<Map<String, Object?>>();
    expect(targets, hasLength(1));
    expect(targets.single['uncovered_lines'], [1, 2]);
  });

  test('respects default and explicit --limit values', () async {
    // Blocks in many.dart sorted by uncovered_lines length desc, then
    // start_line asc: branch 4 (4 lines, start 16), branch 2 (3 lines,
    // start 7), branch 7 (3 lines, start 29), branch 3 (2 lines, start 12),
    // branch 5 (2 lines, start 22), branch 1 (1 line, start 4), branch 6
    // (1 line, start 26).
    const expectedAllStartLines = [16, 7, 29, 12, 22, 4, 26];

    final defaultResult = await _run([
      'run',
      _agenticPath,
      '--',
      'tool/many_runner.dart',
    ]);
    expect(
      defaultResult.exitCode,
      0,
      reason: 'stderr:\n${defaultResult.stderr}',
    );
    final defaultJson = _decodeStdoutJson(defaultResult);
    expect(defaultJson['status'], 'next_targets');
    final defaultCoverage = defaultJson['coverage'] as Map<String, Object?>;
    expect(defaultCoverage['uncovered_blocks'], 7);
    final defaultTargets = (defaultJson['targets'] as List<Object?>)
        .cast<Map<String, Object?>>();
    expect([
      for (final t in defaultTargets) t['start_line'],
    ], expectedAllStartLines.sublist(0, 5));
    expect(
      defaultJson['next_command'],
      'dart run coverage:agentic -- tool/many_runner.dart',
    );

    final limitOneResult = await _run([
      'run',
      _agenticPath,
      '--limit=1',
      '--',
      'tool/many_runner.dart',
    ]);
    expect(
      limitOneResult.exitCode,
      0,
      reason: 'stderr:\n${limitOneResult.stderr}',
    );
    final limitOneJson = _decodeStdoutJson(limitOneResult);
    final limitOneTargets = (limitOneJson['targets'] as List<Object?>)
        .cast<Map<String, Object?>>();
    expect([
      for (final t in limitOneTargets) t['start_line'],
    ], expectedAllStartLines.sublist(0, 1));
    expect(
      limitOneJson['next_command'],
      'dart run coverage:agentic --limit=1 -- tool/many_runner.dart',
    );

    final limitZeroResult = await _run([
      'run',
      _agenticPath,
      '--limit=0',
      '--',
      'tool/many_runner.dart',
    ]);
    expect(
      limitZeroResult.exitCode,
      0,
      reason: 'stderr:\n${limitZeroResult.stderr}',
    );
    final limitZeroJson = _decodeStdoutJson(limitZeroResult);
    expect(limitZeroJson.keys.toList(), [
      'status',
      'coverage',
      'next_command',
      'targets',
    ]);
    expect(limitZeroJson['status'], 'next_targets');
    expect(limitZeroJson['targets'], isEmpty);
    final limitZeroCoverage = limitZeroJson['coverage'] as Map<String, Object?>;
    expect(limitZeroCoverage['uncovered_blocks'], 7);
    expect(limitZeroCoverage['uncovered_lines'], 16);
    final limitZeroFiles =
        limitZeroCoverage['uncovered_files'] as Map<String, Object?>;
    expect(limitZeroFiles.keys.toList(), [p.join('lib', 'many.dart')]);
    expect(
      limitZeroJson['next_command'],
      'dart run coverage:agentic --limit=0 -- tool/many_runner.dart',
    );

    final limitAllResult = await _run([
      'run',
      _agenticPath,
      '--limit=100',
      '--',
      'tool/many_runner.dart',
    ]);
    expect(
      limitAllResult.exitCode,
      0,
      reason: 'stderr:\n${limitAllResult.stderr}',
    );
    final limitAllJson = _decodeStdoutJson(limitAllResult);
    final limitAllTargets = (limitAllJson['targets'] as List<Object?>)
        .cast<Map<String, Object?>>();
    expect([
      for (final t in limitAllTargets) t['start_line'],
    ], expectedAllStartLines);
    expect(
      limitAllJson['next_command'],
      'dart run coverage:agentic --limit=100 -- tool/many_runner.dart',
    );
  });

  test('respects --context-lines option', () async {
    final result = await _run([
      'run',
      _agenticPath,
      '--context-lines=1',
      '--',
      'test',
      '-N',
      'sum',
    ]);

    expect(result.exitCode, 0, reason: 'stderr:\n${result.stderr}');
    final json = _decodeStdoutJson(result);
    final targets = (json['targets'] as List<Object?>)
        .cast<Map<String, Object?>>();
    final target = targets.single;
    final snippetLines = (target['snippet'] as String).split('\n');
    // Uncovered lines are 5..6, so with context-lines=1, window is 4..7.
    expect(snippetLines, hasLength(4));
    expect(snippetLines.first, startsWith(' 4'));
    expect(snippetLines.last, startsWith(' 7'));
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
    expect(json['status'], 'next_targets');
  });

  test('--help prints usage and exits 0', () async {
    final result = await _run(['run', _agenticPath, '--help']);
    expect(result.exitCode, 0);
    expect(result.stdout, contains('Usage:'));
    expect(result.stdout, isNot(contains('--target')));
    expect(result.stdout, contains('--context-lines'));
    expect(result.stdout, contains('--limit'));
    expect(
      result.stdout,
      contains(
        'Tip: After writing new tests, run `dart test` on them first to verify '
        'they pass\n'
        'before re-running `coverage:agentic`, as plain `dart test` is faster.',
      ),
    );
  });

  test(
    'rejects invalid flags on stderr with empty stdout and exit 1',
    () async {
      for (final badArgs in const [
        ['--target=80'],
        ['--context-lines=-1'],
        ['--context-lines=abc'],
        ['--limit=-1'],
        ['--limit=abc'],
        ['--package=/no/such/dir/for_agentic_test'],
        ['--unknown-flag'],
      ]) {
        final result = await _run(['run', _agenticPath, ...badArgs]);
        expect(result.exitCode, 1, reason: 'args=$badArgs');
        expect(result.stdout, isEmpty, reason: 'args=$badArgs');
        expect(result.stderr, isNotEmpty, reason: 'args=$badArgs');
      }
    },
  );
}
