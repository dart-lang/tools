// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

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
        contextLines: 1,
        limit: 5,
      );

      expect(report.keys.toList(), [
        'status',
        'coverage',
        'next_command',
        'targets',
      ]);
      expect(report['status'], 'next_targets');
      expect(report['next_command'], 'dart run coverage:agentic');
      final coverage = report['coverage'] as Map<String, Object?>;
      expect(coverage.keys.toList(), [
        'uncovered_files',
        'percent',
        'uncovered_lines',
        'uncovered_blocks',
      ]);
      expect(coverage.containsKey('covered_lines'), isFalse);
      expect(coverage.containsKey('total_lines'), isFalse);
      expect(coverage, {
        'uncovered_files': {
          'lib/a.dart': {'percent': 50.0, 'uncovered_lines': 2},
        },
        'percent': 50.0,
        'uncovered_lines': 2,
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

    test(
      'sorts targets by block size descending with deterministic tie-breaks',
      () {
        final hitMaps = {
          'lib/b.dart': HitMap({
            1: 0,
            2: 0,
            3: 1,
            4: 0,
            5: 0,
            6: 0,
            7: 1,
            8: 0,
          }),
          'lib/a.dart': HitMap({1: 0, 2: 1, 3: 0, 4: 0, 5: 1, 6: 0, 7: 0}),
        };
        // Expected sorted order:
        // 1. lib/b.dart:4 (size 3)
        // 2. lib/a.dart:3 (size 2)
        // 3. lib/a.dart:6 (size 2)
        // 4. lib/b.dart:1 (size 2)
        // 5. lib/a.dart:1 (size 1)
        // 6. lib/b.dart:8 (size 1)
        const expectedAll = [
          'lib/b.dart:4',
          'lib/a.dart:3',
          'lib/a.dart:6',
          'lib/b.dart:1',
          'lib/a.dart:1',
          'lib/b.dart:8',
        ];
        List<String> targetKeys(int limit) {
          final report = buildAgenticReport(
            hitMaps: hitMaps,
            readLines: (_) => [for (var i = 1; i <= 8; i++) 'l$i'],
            nextCommand: 'dart run coverage:agentic',
            contextLines: 0,
            limit: limit,
          );
          final targets = (report['targets'] as List<Object?>)
              .cast<Map<String, Object?>>();
          return [for (final t in targets) '${t['file']}:${t['start_line']}'];
        }

        expect(targetKeys(1), expectedAll.sublist(0, 1));
        expect(targetKeys(3), expectedAll.sublist(0, 3));
        expect(targetKeys(0), isEmpty);
        expect(targetKeys(10), expectedAll);
      },
    );

    test('returns empty targets without reading files when limit is 0', () {
      final hitMaps = {
        'lib/a.dart': HitMap({1: 1, 2: 0, 3: 0, 4: 1}),
      };
      var readCalls = 0;
      final report = buildAgenticReport(
        hitMaps: hitMaps,
        readLines: (_) {
          readCalls++;
          return ['l1', 'l2', 'l3', 'l4'];
        },
        nextCommand: 'dart run coverage:agentic --limit=0',
        contextLines: 1,
        limit: 0,
      );

      expect(readCalls, 0);
      expect(report, {
        'status': 'next_targets',
        'coverage': {
          'uncovered_files': {
            'lib/a.dart': {'percent': 50.0, 'uncovered_lines': 2},
          },
          'percent': 50.0,
          'uncovered_lines': 2,
          'uncovered_blocks': 1,
        },
        'next_command': 'dart run coverage:agentic --limit=0',
        'targets': <Object?>[],
      });
    });

    test('returns complete without targets when 100% covered', () {
      final hitMaps = {
        'lib/b.dart': HitMap({1: 2}),
        'lib/a.dart': HitMap({1: 1, 2: 3}),
      };
      final report = buildAgenticReport(
        hitMaps: hitMaps,
        readLines: (_) => ['l1', 'l2'],
        nextCommand: 'dart run coverage:agentic',
        contextLines: 5,
        limit: 5,
      );
      expect(report.keys.toList(), ['status', 'coverage', 'next_command']);
      final coverage = report['coverage'] as Map<String, Object?>;
      expect(coverage.keys.toList(), [
        'uncovered_files',
        'percent',
        'uncovered_lines',
        'uncovered_blocks',
      ]);
      expect(coverage.containsKey('covered_lines'), isFalse);
      expect(coverage.containsKey('total_lines'), isFalse);
      final files = coverage['uncovered_files'] as Map<String, Object?>;
      expect(files, isEmpty);
      expect(report, {
        'status': 'complete',
        'coverage': {
          'uncovered_files': <String, Object?>{},
          'percent': 100.0,
          'uncovered_lines': 0,
          'uncovered_blocks': 0,
        },
        'next_command': 'dart run coverage:agentic',
      });
      expect(report.containsKey('targets'), isFalse);
    });

    test(
      'sorts files by uncovered_lines descending with alphabetical tie-breaks '
      'and omits fully covered and empty files',
      () {
        final hitMaps = {
          'lib/a_covered.dart': HitMap({1: 1, 2: 1}),
          'lib/ignored.dart': HitMap({}),
          'lib/c_two.dart': HitMap({1: 0, 2: 0, 3: 1, 4: 1}),
          'lib/b_two.dart': HitMap({1: 0, 2: 0}),
          'lib/z_most.dart': HitMap({1: 0, 2: 0, 3: 0, 4: 1}),
          'lib/d_covered.dart': HitMap({1: 1}),
        };
        final report = buildAgenticReport(
          hitMaps: hitMaps,
          readLines: (_) => ['l1', 'l2', 'l3', 'l4'],
          nextCommand: 'dart run coverage:agentic',
          contextLines: 1,
          limit: 5,
        );

        expect(report.keys.toList(), [
          'status',
          'coverage',
          'next_command',
          'targets',
        ]);
        expect(report['status'], 'next_targets');
        final coverage = report['coverage'] as Map<String, Object?>;
        expect(coverage.keys.toList(), [
          'uncovered_files',
          'percent',
          'uncovered_lines',
          'uncovered_blocks',
        ]);
        expect(coverage.containsKey('covered_lines'), isFalse);
        expect(coverage.containsKey('total_lines'), isFalse);
        final files = coverage['uncovered_files'] as Map<String, Object?>;
        expect(files.keys.toList(), [
          'lib/z_most.dart',
          'lib/b_two.dart',
          'lib/c_two.dart',
        ]);
        expect(files.containsKey('lib/ignored.dart'), isFalse);
        expect(files.containsKey('lib/a_covered.dart'), isFalse);
        expect(files.containsKey('lib/d_covered.dart'), isFalse);
        expect(files, {
          'lib/z_most.dart': {'percent': 25.0, 'uncovered_lines': 3},
          'lib/b_two.dart': {'percent': 0.0, 'uncovered_lines': 2},
          'lib/c_two.dart': {'percent': 50.0, 'uncovered_lines': 2},
        });
        expect(coverage['percent'], 46.15);
        expect(coverage['uncovered_lines'], 7);
        expect(coverage['uncovered_blocks'], 3);
      },
    );

    test('rounds per-file and overall percent to at most 2 decimal places', () {
      final report = buildAgenticReport(
        hitMaps: {
          'lib/one_third.dart': HitMap({1: 1, 2: 0, 3: 0}),
          'lib/two_thirds.dart': HitMap({1: 1, 2: 1, 3: 0}),
          'lib/covered.dart': HitMap({1: 1}),
        },
        readLines: (_) => ['l1', 'l2', 'l3'],
        nextCommand: 'dart run coverage:agentic',
        contextLines: 0,
        limit: 5,
      );
      final coverage = report['coverage'] as Map<String, Object?>;
      expect(coverage['percent'], 57.14);
      expect(coverage['uncovered_files'], {
        'lib/one_third.dart': {'percent': 33.33, 'uncovered_lines': 2},
        'lib/two_thirds.dart': {'percent': 66.67, 'uncovered_lines': 1},
      });
    });

    test('handles empty hitmap and all-ignored hitmap as complete', () {
      for (final hitMaps in [
        <String, HitMap>{},
        {'lib/ignored.dart': HitMap({})},
      ]) {
        final report = buildAgenticReport(
          hitMaps: hitMaps,
          readLines: (_) => null,
          nextCommand: 'dart run coverage:agentic',
          contextLines: 5,
          limit: 5,
        );
        expect(report.keys.toList(), ['status', 'coverage', 'next_command']);
        final coverage = report['coverage'] as Map<String, Object?>;
        expect(coverage.keys.toList(), [
          'uncovered_files',
          'percent',
          'uncovered_lines',
          'uncovered_blocks',
        ]);
        expect(coverage.containsKey('covered_lines'), isFalse);
        expect(coverage.containsKey('total_lines'), isFalse);
        expect(report, {
          'status': 'complete',
          'coverage': {
            'uncovered_files': <String, Object?>{},
            'percent': 0.0,
            'uncovered_lines': 0,
            'uncovered_blocks': 0,
          },
          'next_command': 'dart run coverage:agentic',
        });
      }
    });

    test('handles null readLines gracefully with empty snippet', () {
      final report = buildAgenticReport(
        hitMaps: {
          'lib/missing.dart': HitMap({1: 0}),
        },
        readLines: (_) => null,
        nextCommand: 'dart run coverage:agentic',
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
          '--context-lines=3',
          '--limit',
          '0',
          '--',
          'test',
          '-N',
          'sum',
        ]),
        'dart run coverage:agentic --context-lines=3 --limit 0 -- test -N sum',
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
