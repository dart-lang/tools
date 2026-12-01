// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:math';

import 'package:coverage/src/agentic.dart';
import 'package:coverage/src/hitmap.dart';
import 'package:test/test.dart';

void main() {
  group('extractUncoveredBlocks', () {
    test('returns empty list for empty hitmap', () {
      expect(extractUncoveredBlocks({}), isEmpty);
    });

    test('returns empty list when all lines are covered', () {
      final hitMaps = {
        'lib/a.dart': HitMap({1: 1, 2: 5, 10: 2}),
      };
      expect(extractUncoveredBlocks(hitMaps), isEmpty);
    });

    test('extracts a single uncovered line', () {
      final hitMaps = {
        'lib/a.dart': HitMap({1: 1, 2: 0, 3: 1}),
      };
      final blocks = extractUncoveredBlocks(hitMaps);
      expect(blocks, hasLength(1));
      expect(blocks.single.file, 'lib/a.dart');
      expect(blocks.single.startLine, 2);
      expect(blocks.single.endLine, 2);
      expect(blocks.single.uncoveredLines, [2]);
    });

    test('bridges non-coverable gaps between uncovered lines', () {
      final hitMaps = {
        'lib/a.dart': HitMap({1: 1, 3: 0, 6: 0, 10: 0, 15: 2}),
      };
      final blocks = extractUncoveredBlocks(hitMaps);
      expect(blocks, hasLength(1));
      expect(blocks.single.startLine, 3);
      expect(blocks.single.endLine, 10);
      expect(blocks.single.uncoveredLines, [3, 6, 10]);
    });

    test('splits multiple blocks separated by covered lines', () {
      final hitMaps = {
        'lib/a.dart': HitMap({1: 0, 2: 0, 5: 1, 8: 0, 10: 0, 12: 3, 20: 0}),
      };
      final blocks = extractUncoveredBlocks(hitMaps);
      expect(blocks, hasLength(3));
      expect(blocks[0].startLine, 1);
      expect(blocks[0].endLine, 2);
      expect(blocks[0].uncoveredLines, [1, 2]);
      expect(blocks[1].startLine, 8);
      expect(blocks[1].endLine, 10);
      expect(blocks[1].uncoveredLines, [8, 10]);
      expect(blocks[2].startLine, 20);
      expect(blocks[2].endLine, 20);
      expect(blocks[2].uncoveredLines, [20]);
    });

    test(
      'handles unsorted keys in hitmap and sorts files deterministically',
      () {
        final hitMaps = {
          'lib/z.dart': HitMap({10: 0, 2: 0, 5: 1}),
          'lib/a.dart': HitMap({4: 0, 1: 0}),
        };
        final blocks = extractUncoveredBlocks(hitMaps);
        expect(blocks, hasLength(3));
        expect(blocks[0].file, 'lib/a.dart');
        expect(blocks[0].uncoveredLines, [1, 4]);
        expect(blocks[1].file, 'lib/z.dart');
        expect(blocks[1].uncoveredLines, [2]);
        expect(blocks[2].file, 'lib/z.dart');
        expect(blocks[2].uncoveredLines, [10]);
      },
    );
  });

  group('renderSnippet', () {
    test('returns empty string for empty sourceLines', () {
      final block = UncoveredBlock(file: 'lib/a.dart', uncoveredLines: [1]);
      expect(renderSnippet(const [], const {1: 0}, block, contextLines: 5), '');
    });

    test('renders markers, hit counts, blanks, and 5 context lines', () {
      final sourceLines = [for (var i = 1; i <= 16; i++) 'line $i'];
      final lineHits = {3: 12, 5: 1, 7: 0, 9: 0, 12: 4};
      final block = UncoveredBlock(file: 'lib/a.dart', uncoveredLines: [7, 9]);
      final snippet = renderSnippet(
        sourceLines,
        lineHits,
        block,
        contextLines: 5,
      );
      expect(
        snippet,
        [
          '  2    | line 2',
          '  3 12 | line 3',
          '  4    | line 4',
          '  5  1 | line 5',
          '  6    | line 6',
          '> 7  0 | line 7',
          '  8    | line 8',
          '> 9  0 | line 9',
          ' 10    | line 10',
          ' 11    | line 11',
          ' 12  4 | line 12',
          ' 13    | line 13',
          ' 14    | line 14',
        ].join('\n'),
      );
    });

    test('supports custom contextLines including zero', () {
      final sourceLines = ['a', 'b', 'c', 'd', 'e'];
      final lineHits = {1: 1, 3: 0, 5: 2};
      final block = UncoveredBlock(file: 'lib/a.dart', uncoveredLines: [3]);

      expect(
        renderSnippet(sourceLines, lineHits, block, contextLines: 0),
        '>3 0 | c',
      );
      expect(
        renderSnippet(sourceLines, lineHits, block, contextLines: 1),
        [' 2   | b', '>3 0 | c', ' 4   | d'].join('\n'),
      );
    });

    test('clamps window to start and end of file', () {
      final sourceLines = ['first', 'second', 'third'];
      final lineHits = {1: 0, 3: 100};
      final block = UncoveredBlock(file: 'lib/a.dart', uncoveredLines: [1]);
      expect(
        renderSnippet(sourceLines, lineHits, block, contextLines: 5),
        ['>1   0 | first', ' 2     | second', ' 3 100 | third'].join('\n'),
      );
    });
  });

  group('buildAgenticReport', () {
    test('returns next_targets with coverage and targets fields', () {
      final hitMaps = {
        'lib/a.dart': HitMap({1: 1, 2: 0, 3: 0, 4: 1}),
      };
      final report = buildAgenticReport(
        hitMaps: hitMaps,
        readLines: (_) => ['l1', 'l2', 'l3', 'l4'],
        nextCommand: 'dart run coverage:agentic',
        random: Random(0),
        contextLines: 1,
        limit: 5,
      );

      expect(report['status'], 'next_targets');
      expect(report['next_command'], 'dart run coverage:agentic');
      expect(report['coverage'], {
        'percent': 50.0,
        'covered_lines': 2,
        'total_lines': 4,
        'uncovered_blocks': 1,
      });
      expect(report['targets'], [
        {
          'file': 'lib/a.dart',
          'start_line': 2,
          'end_line': 3,
          'uncovered_lines': [2, 3],
          'snippet': [
            ' 1 1 | l1',
            '>2 0 | l2',
            '>3 0 | l3',
            ' 4 1 | l4',
          ].join('\n'),
        },
      ]);
      expect(report.containsKey('target'), isFalse);
    });

    test('limit == 1 selects a single block uniformly across files', () {
      final hitMaps = {
        'lib/a.dart': HitMap({1: 0, 2: 1, 3: 0}),
        'lib/b.dart': HitMap({1: 0}),
      };
      final seen = <String>{};
      for (var seed = 0; seed < 50; seed++) {
        final report = buildAgenticReport(
          hitMaps: hitMaps,
          readLines: (_) => ['l1', 'l2', 'l3'],
          nextCommand: 'dart run coverage:agentic',
          random: Random(seed),
          contextLines: 5,
          limit: 1,
        );
        final targets = report['targets'] as List<Object?>;
        expect(targets, hasLength(1));
        final target = targets.single as Map<String, Object?>;
        seen.add('${target['file']}:${target['start_line']}');
      }
      expect(seen, {'lib/a.dart:1', 'lib/a.dart:3', 'lib/b.dart:1'});
    });

    test('selects limit distinct blocks uniformly when limit < blocks', () {
      final hitMaps = {
        'lib/a.dart': HitMap({1: 0, 2: 1, 3: 0, 4: 1, 5: 0}),
        'lib/b.dart': HitMap({1: 0, 2: 1, 3: 0}),
      };
      final seen = <String>{};
      for (var seed = 0; seed < 50; seed++) {
        final report = buildAgenticReport(
          hitMaps: hitMaps,
          readLines: (_) => ['l1', 'l2', 'l3', 'l4', 'l5'],
          nextCommand: 'dart run coverage:agentic',
          random: Random(seed),
          contextLines: 1,
          limit: 2,
        );
        final targets = (report['targets'] as List<Object?>)
            .cast<Map<String, Object?>>();
        expect(targets, hasLength(2));
        final keys = [
          for (final t in targets) '${t['file']}:${t['start_line']}',
        ];
        expect(keys.toSet(), hasLength(2));
        seen.addAll(keys);
      }
      expect(seen, {
        'lib/a.dart:1',
        'lib/a.dart:3',
        'lib/a.dart:5',
        'lib/b.dart:1',
        'lib/b.dart:3',
      });
    });

    test('limit == 0 returns all blocks in deterministic sorted order', () {
      final hitMaps = {
        'lib/z.dart': HitMap({1: 0, 2: 1, 3: 0}),
        'lib/a.dart': HitMap({1: 0, 2: 1, 3: 0}),
      };
      final report = buildAgenticReport(
        hitMaps: hitMaps,
        readLines: (_) => ['l1', 'l2', 'l3'],
        nextCommand: 'dart run coverage:agentic --limit=0',
        random: Random(0),
        contextLines: 0,
        limit: 0,
      );
      final targets = (report['targets'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(
        [for (final t in targets) '${t['file']}:${t['start_line']}'],
        ['lib/a.dart:1', 'lib/a.dart:3', 'lib/z.dart:1', 'lib/z.dart:3'],
      );
    });

    test('limit > blocks.length returns all blocks in sorted order', () {
      final hitMaps = {
        'lib/b.dart': HitMap({2: 0}),
        'lib/a.dart': HitMap({1: 0, 2: 1, 3: 0}),
      };
      final report = buildAgenticReport(
        hitMaps: hitMaps,
        readLines: (_) => ['l1', 'l2', 'l3'],
        nextCommand: 'dart run coverage:agentic',
        random: Random(0),
        contextLines: 0,
        limit: 10,
      );
      final targets = (report['targets'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(
        [for (final t in targets) '${t['file']}:${t['start_line']}'],
        ['lib/a.dart:1', 'lib/a.dart:3', 'lib/b.dart:2'],
      );
    });

    test('returns complete without targets when 100% covered', () {
      final hitMaps = {
        'lib/a.dart': HitMap({1: 1, 2: 3}),
      };
      final report = buildAgenticReport(
        hitMaps: hitMaps,
        readLines: (_) => ['l1', 'l2'],
        nextCommand: 'dart run coverage:agentic',
        random: Random(0),
        contextLines: 5,
        limit: 5,
      );
      expect(report, {
        'status': 'complete',
        'coverage': {
          'percent': 100.0,
          'covered_lines': 2,
          'total_lines': 2,
          'uncovered_blocks': 0,
        },
        'next_command': 'dart run coverage:agentic',
      });
      expect(report.containsKey('targets'), isFalse);
    });

    test('returns complete when coverage meets or exceeds targetPercent', () {
      final hitMaps = {
        'lib/a.dart': HitMap({1: 1, 2: 0}),
      };
      final atBoundary = buildAgenticReport(
        hitMaps: hitMaps,
        readLines: (_) => ['l1', 'l2'],
        nextCommand: 'dart run coverage:agentic --target=50',
        random: Random(0),
        contextLines: 5,
        limit: 5,
        targetPercent: 50.0,
      );
      expect(atBoundary['status'], 'complete');
      expect(atBoundary.containsKey('targets'), isFalse);
      expect(
        (atBoundary['coverage'] as Map<String, Object?>)['uncovered_blocks'],
        1,
      );

      final belowTarget = buildAgenticReport(
        hitMaps: hitMaps,
        readLines: (_) => ['l1', 'l2'],
        nextCommand: 'dart run coverage:agentic --target=50.1',
        random: Random(0),
        contextLines: 5,
        limit: 5,
        targetPercent: 50.1,
      );
      expect(belowTarget['status'], 'next_targets');
      expect(belowTarget.containsKey('targets'), isTrue);
    });

    test('handles empty hitmap as complete', () {
      final report = buildAgenticReport(
        hitMaps: {},
        readLines: (_) => null,
        nextCommand: 'dart run coverage:agentic',
        random: Random(0),
        contextLines: 5,
        limit: 5,
      );
      expect(report, {
        'status': 'complete',
        'coverage': {
          'percent': 0.0,
          'covered_lines': 0,
          'total_lines': 0,
          'uncovered_blocks': 0,
        },
        'next_command': 'dart run coverage:agentic',
      });
    });

    test('handles null readLines gracefully with empty snippet', () {
      final report = buildAgenticReport(
        hitMaps: {
          'lib/missing.dart': HitMap({1: 0}),
        },
        readLines: (_) => null,
        nextCommand: 'dart run coverage:agentic',
        random: Random(0),
        contextLines: 5,
        limit: 5,
      );
      final targets = report['targets'] as List<Object?>;
      final target = targets.single as Map<String, Object?>;
      expect(target['snippet'], '');
    });
  });

  group('buildTestFailedReport', () {
    test('returns exact keys without coverage or targets', () {
      final report = buildTestFailedReport(
        exitCode: 1,
        testOutput: 'FAIL: expected 1, got 2',
        nextCommand: 'dart run coverage:agentic -- test',
      );
      expect(report, {
        'status': 'test_failed',
        'exit_code': 1,
        'test_output': 'FAIL: expected 1, got 2',
        'next_command': 'dart run coverage:agentic -- test',
      });
      expect(report.containsKey('coverage'), isFalse);
      expect(report.containsKey('targets'), isFalse);
    });
  });

  group('formatNextCommand', () {
    test('formats command with no arguments', () {
      expect(formatNextCommand(const []), 'dart run coverage:agentic');
    });

    test('preserves flags and trailing command arguments', () {
      expect(
        formatNextCommand(const [
          '--target=80',
          '--limit',
          '0',
          '--',
          'test',
          '-N',
          'sum',
        ]),
        'dart run coverage:agentic --target=80 --limit 0 -- test -N sum',
      );
      expect(
        formatNextCommand(const ['--limit=2']),
        'dart run coverage:agentic --limit=2',
      );
    });

    test('quotes arguments with whitespace or shell metacharacters', () {
      expect(
        formatNextCommand(const [
          '--package=/tmp/my pkg',
          '--',
          'test',
          '-N',
          "it's (foo)",
        ]),
        "dart run coverage:agentic '--package=/tmp/my pkg' -- test -N "
        r"'it'\''s (foo)'",
      );
    });

    test('quotes empty string argument', () {
      expect(formatNextCommand(const ['']), "dart run coverage:agentic ''");
    });
  });
}
