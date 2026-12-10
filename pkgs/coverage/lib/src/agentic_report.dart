// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'package:meta/meta.dart';

import 'hitmap.dart';

/// Extracts contiguous uncovered line ranges from [hitMap] in ascending line
/// order, bridging non-coverable lines absent from `lineHits` and breaking on
/// covered lines.
///
/// Formats single-line ranges as `"101"` and multi-line ranges as `"208-293"`.
@visibleForTesting
List<String> extractUncoveredRanges(HitMap hitMap) {
  final lineHits = hitMap.lineHits;
  final sortedLines = lineHits.keys.toList()..sort();
  final ranges = <String>[];

  int? rangeStart;
  int? rangeEnd;
  for (final line in sortedLines) {
    if (lineHits[line]! <= 0) {
      rangeStart ??= line;
      rangeEnd = line;
    } else if (rangeStart != null) {
      ranges.add(_formatRange(rangeStart, rangeEnd!));
      rangeStart = null;
      rangeEnd = null;
    }
  }
  if (rangeStart != null) {
    ranges.add(_formatRange(rangeStart, rangeEnd!));
  }

  return ranges;
}

String _formatRange(int start, int end) =>
    start == end ? '$start' : '$start-$end';

double _percent(int coveredLines, int totalLines) {
  assert(totalLines > 0);
  return (coveredLines * 10000 ~/ totalLines) / 100;
}

/// Builds the JSON-encodable report for a successful coverage run.
Map<String, Object?> buildAgenticReport(Map<String, HitMap> hitMaps) {
  var totalLines = 0;
  var coveredLines = 0;
  final fileEntries =
      <({String file, HitMap hitMap, double percent, int uncovered})>[];

  for (final MapEntry(key: file, value: hitMap) in hitMaps.entries) {
    final lineHits = hitMap.lineHits;
    final fileTotal = lineHits.length;
    var fileCovered = 0;
    for (final hits in lineHits.values) {
      if (hits > 0) fileCovered++;
    }
    totalLines += fileTotal;
    coveredLines += fileCovered;
    final uncovered = fileTotal - fileCovered;
    if (uncovered > 0) {
      fileEntries.add((
        file: file,
        hitMap: hitMap,
        percent: _percent(fileCovered, fileTotal),
        uncovered: uncovered,
      ));
    }
  }
  fileEntries.sort((a, b) {
    final uncoveredCmp = b.uncovered.compareTo(a.uncovered);
    return uncoveredCmp != 0 ? uncoveredCmp : a.file.compareTo(b.file);
  });

  return {
    'coverage': {
      'percent': totalLines == 0 ? null : _percent(coveredLines, totalLines),
      'uncovered_lines': totalLines - coveredLines,
      'total_lines': totalLines,
    },
    'files': [
      for (final entry in fileEntries)
        {
          'file': entry.file,
          'percent': entry.percent,
          'uncovered_lines': entry.uncovered,
          'uncovered_ranges': extractUncoveredRanges(entry.hitMap),
        },
    ],
  };
}

/// Builds the JSON-encodable report when the test command fails.
Map<String, Object?> buildTestFailedReport({
  required int exitCode,
  required String testOutput,
}) {
  assert(exitCode != 0);
  return {
    'status': 'test_failed',
    'exit_code': exitCode,
    'test_output': testOutput,
  };
}

/// Builds the JSON-encodable report when coverage collection fails.
Map<String, Object?> buildErrorReport(String message) => {
  'status': 'error',
  'message': message,
};
