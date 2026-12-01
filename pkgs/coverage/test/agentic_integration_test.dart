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
  }
  if (x == 3) {
    total += 3;
  }
  if (x == 4) {
    total += 4;
  }
  if (x == 5) {
    total += 5;
  }
  if (x == 6) {
    total += 6;
  }
  if (x == 7) {
    total += 7;
  }
  return total;
}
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
      expect(json['status'], 'next_targets');
      expect(json['next_command'], 'dart run coverage:agentic -- test -N sum');

      final coverage = json['coverage'] as Map<String, Object?>;
      expect(coverage['covered_lines'], 2);
      expect(coverage['total_lines'], 4);
      expect(coverage['percent'], closeTo(50.0, 0.01));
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
      expect(json['status'], 'complete');
      expect(json.containsKey('targets'), isFalse);

      final coverage = json['coverage'] as Map<String, Object?>;
      expect(coverage['covered_lines'], 4);
      expect(coverage['total_lines'], 4);
      expect(coverage['percent'], 100.0);
      expect(coverage['uncovered_blocks'], 0);
    },
  );

  test('returns complete JSON when --target threshold is met', () async {
    final result = await _run([
      'run',
      _agenticPath,
      '--target=20',
      '--',
      'test',
      '-N',
      'sum',
    ]);

    expect(result.exitCode, 0, reason: 'stderr:\n${result.stderr}');
    final json = _decodeStdoutJson(result);
    expect(json['status'], 'complete');
    expect(json.containsKey('targets'), isFalse);
    expect(
      json['next_command'],
      'dart run coverage:agentic --target=20 -- test -N sum',
    );

    final coverage = json['coverage'] as Map<String, Object?>;
    expect(coverage['uncovered_blocks'], 1);
    expect(coverage['percent'], closeTo(50.0, 0.01));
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
    expect(coverage['covered_lines'], 2);
    expect(coverage['total_lines'], 4);
    expect(coverage['uncovered_blocks'], 1);

    final targets = (json['targets'] as List<Object?>)
        .cast<Map<String, Object?>>();
    expect(targets, hasLength(1));
    expect(targets.single['uncovered_lines'], [1, 2]);
  });

  test('respects default and explicit --limit values', () async {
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
    expect(defaultTargets, hasLength(5));
    expect({for (final t in defaultTargets) t['start_line']}, hasLength(5));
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
    expect(limitOneTargets, hasLength(1));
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
    final limitZeroTargets = (limitZeroJson['targets'] as List<Object?>)
        .cast<Map<String, Object?>>();
    expect(limitZeroTargets, hasLength(7));
    final startLines = [
      for (final t in limitZeroTargets) t['start_line'] as int,
    ];
    expect(startLines, orderedEquals([...startLines]..sort()));
    expect(
      limitZeroJson['next_command'],
      'dart run coverage:agentic --limit=0 -- tool/many_runner.dart',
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
    expect(result.stdout, contains('--target'));
    expect(result.stdout, contains('--context-lines'));
    expect(result.stdout, contains('--limit'));
  });

  test(
    'rejects invalid flags on stderr with empty stdout and exit 1',
    () async {
      for (final badArgs in const [
        ['--target=150'],
        ['--target=-1'],
        ['--target=abc'],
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
