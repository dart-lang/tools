// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'package:coverage/src/agentic_report.dart';
import 'package:coverage/src/hitmap.dart';
import 'package:test/test.dart';

void main() {
  group('extractUncoveredRanges', () {
    test('returns empty list for empty hitmap', () {
      expect(extractUncoveredRanges(HitMap({})), isEmpty);
    });

    test('returns empty list when all lines are covered', () {
      expect(extractUncoveredRanges(HitMap({1: 1, 2: 5, 10: 2})), isEmpty);
    });

    test('formats a single uncovered line without a dash', () {
      expect(extractUncoveredRanges(HitMap({100: 1, 101: 0, 102: 1})), ['101']);
    });

    test(
      'formats a multi-line uncovered block bridging non-coverable lines',
      () {
        expect(
          extractUncoveredRanges(
            HitMap({1: 1, 208: 0, 250: 0, 293: 0, 300: 2}),
          ),
          ['208-293'],
        );
      },
    );

    test('splits multiple ranges on covered lines in ascending order', () {
      expect(
        extractUncoveredRanges(
          HitMap({
            100: 1,
            101: 0,
            102: 2,
            104: 0,
            105: 1,
            208: 0,
            293: 0,
            300: 3,
            327: 0,
            380: 0,
          }),
        ),
        ['101', '104', '208-293', '327-380'],
      );
    });

    test('handles unsorted lineHits keys', () {
      expect(
        extractUncoveredRanges(HitMap({20: 0, 2: 0, 5: 1, 10: 0, 1: 0, 15: 2})),
        ['1-2', '10', '20'],
      );
    });
  });

  group('buildAgenticReport', () {
    test('emits coverage and files with exact key ordering', () {
      final hitMaps = {
        'lib/a.dart': HitMap({1: 1, 2: 0, 3: 0, 4: 1}),
      };
      final report = buildAgenticReport(hitMaps);

      expect(report.keys.toList(), ['coverage', 'files']);
      final coverage = report['coverage'] as Map<String, Object?>;
      expect(coverage.keys.toList(), [
        'percent',
        'uncovered_lines',
        'total_lines',
      ]);
      expect(coverage, {
        'percent': 50.0,
        'uncovered_lines': 2,
        'total_lines': 4,
      });

      final files = (report['files'] as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(files, hasLength(1));
      expect(files.single.keys.toList(), [
        'file',
        'percent',
        'uncovered_lines',
        'uncovered_ranges',
      ]);
      expect(files.single, {
        'file': 'lib/a.dart',
        'percent': 50.0,
        'uncovered_lines': 2,
        'uncovered_ranges': ['2-3'],
      });
    });

    test('returns empty files list when 100% covered', () {
      final hitMaps = {
        'lib/b.dart': HitMap({1: 2}),
        'lib/a.dart': HitMap({1: 1, 2: 3}),
      };
      final report = buildAgenticReport(hitMaps);

      expect(report, {
        'coverage': {'percent': 100.0, 'uncovered_lines': 0, 'total_lines': 3},
        'files': <Object?>[],
      });
    });

    test('sorts files by uncovered_lines descending with file ascending '
        'tie-breaks and omits fully covered and empty files', () {
      final hitMaps = {
        'lib/a_covered.dart': HitMap({1: 1, 2: 1}),
        'lib/ignored.dart': HitMap({}),
        'lib/c_two.dart': HitMap({1: 0, 2: 1, 5: 0, 6: 1}),
        'lib/b_two.dart': HitMap({10: 0, 12: 0}),
        'lib/z_most.dart': HitMap({1: 0, 2: 0, 4: 0, 5: 1}),
        'lib/d_covered.dart': HitMap({1: 1}),
      };
      final report = buildAgenticReport(hitMaps);

      expect(report, {
        'coverage': {'percent': 46.15, 'uncovered_lines': 7, 'total_lines': 13},
        'files': [
          {
            'file': 'lib/z_most.dart',
            'percent': 25.0,
            'uncovered_lines': 3,
            'uncovered_ranges': ['1-4'],
          },
          {
            'file': 'lib/b_two.dart',
            'percent': 0.0,
            'uncovered_lines': 2,
            'uncovered_ranges': ['10-12'],
          },
          {
            'file': 'lib/c_two.dart',
            'percent': 50.0,
            'uncovered_lines': 2,
            'uncovered_ranges': ['1', '5'],
          },
        ],
      });
    });

    test('floors per-file and overall percent to at most 2 decimal places', () {
      final report = buildAgenticReport({
        'lib/one_third.dart': HitMap({1: 1, 2: 0, 3: 0}),
        'lib/two_thirds.dart': HitMap({1: 1, 2: 1, 3: 0}),
        'lib/covered.dart': HitMap({1: 1}),
      });
      expect(report, {
        'coverage': {'percent': 57.14, 'uncovered_lines': 3, 'total_lines': 7},
        'files': [
          {
            'file': 'lib/one_third.dart',
            'percent': 33.33,
            'uncovered_lines': 2,
            'uncovered_ranges': ['2-3'],
          },
          {
            'file': 'lib/two_thirds.dart',
            'percent': 66.66,
            'uncovered_lines': 1,
            'uncovered_ranges': ['3'],
          },
        ],
      });
    });

    test('never reports 100.0 when uncovered lines remain', () {
      // 20000 / 20001 = 99.99500025%, which floors to 99.99.
      final almostCovered = HitMap({
        for (var line = 1; line <= 20000; line++) line: 1,
        20001: 0,
      });
      final report = buildAgenticReport({'lib/almost.dart': almostCovered});
      expect(report, {
        'coverage': {
          'percent': 99.99,
          'uncovered_lines': 1,
          'total_lines': 20001,
        },
        'files': [
          {
            'file': 'lib/almost.dart',
            'percent': 99.99,
            'uncovered_lines': 1,
            'uncovered_ranges': ['20001'],
          },
        ],
      });

      // True 100% coverage still reports 100.0.
      final fullyCovered = HitMap({
        for (var line = 1; line <= 20001; line++) line: 1,
      });
      expect(buildAgenticReport({'lib/full.dart': fullyCovered}), {
        'coverage': {
          'percent': 100.0,
          'uncovered_lines': 0,
          'total_lines': 20001,
        },
        'files': <Object?>[],
      });
    });

    test('handles empty hitmap and all-ignored hitmap', () {
      for (final hitMaps in [
        <String, HitMap>{},
        {'lib/ignored.dart': HitMap({})},
      ]) {
        expect(buildAgenticReport(hitMaps), {
          'coverage': {'percent': null, 'uncovered_lines': 0, 'total_lines': 0},
          'files': <Object?>[],
        });
      }
    });

    test('treats non-positive hit counts consistently as uncovered', () {
      final hitMap = HitMap({1: 1, 2: -1, 3: 0, 4: 2});
      expect(extractUncoveredRanges(hitMap), ['2-3']);
      expect(buildAgenticReport({'lib/a.dart': hitMap}), {
        'coverage': {'percent': 50.0, 'uncovered_lines': 2, 'total_lines': 4},
        'files': [
          {
            'file': 'lib/a.dart',
            'percent': 50.0,
            'uncovered_lines': 2,
            'uncovered_ranges': ['2-3'],
          },
        ],
      });
    });

    test('ignores branchHits when computing line counts and percentages', () {
      final report = buildAgenticReport({
        'lib/branched.dart': HitMap(
          {1: 1, 2: 0, 3: 1, 4: 1},
          null,
          null,
          {1: 0, 2: 0, 3: 0, 4: 0, 5: 0, 6: 0},
        ),
      });
      expect(report, {
        'coverage': {'percent': 75.0, 'uncovered_lines': 1, 'total_lines': 4},
        'files': [
          {
            'file': 'lib/branched.dart',
            'percent': 75.0,
            'uncovered_lines': 1,
            'uncovered_ranges': ['2'],
          },
        ],
      });
    });
  });

  group('buildTestFailedReport', () {
    test('returns status, exit_code, and test_output', () {
      final report = buildTestFailedReport(
        exitCode: 1,
        testOutput: 'FAIL: expected 1, got 2',
      );
      expect(report.keys.toList(), ['status', 'exit_code', 'test_output']);
      expect(report, {
        'status': 'test_failed',
        'exit_code': 1,
        'test_output': 'FAIL: expected 1, got 2',
      });
    });
  });

  group('buildErrorReport', () {
    test('returns status and message', () {
      final report = buildErrorReport('unbalanced ignore comment');
      expect(report.keys.toList(), ['status', 'message']);
      expect(report, {
        'status': 'error',
        'message': 'unbalanced ignore comment',
      });
    });
  });
}
