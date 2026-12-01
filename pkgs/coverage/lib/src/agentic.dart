// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:math';

import 'coverage_percentage.dart';
import 'hitmap.dart';

/// A contiguous run of uncovered lines within a file, bridging non-coverable
/// lines such as blanks, comments, and closing braces.
class UncoveredBlock {
  UncoveredBlock({required this.file, required this.uncoveredLines})
    : assert(uncoveredLines.isNotEmpty);

  final String file;

  /// Sorted 1-based line numbers with zero hits.
  final List<int> uncoveredLines;

  int get startLine => uncoveredLines.first;
  int get endLine => uncoveredLines.last;
}

/// Extracts all uncovered line blocks across [hitMaps], ordered
/// deterministically by file path and line number.
List<UncoveredBlock> extractUncoveredBlocks(Map<String, HitMap> hitMaps) {
  final blocks = <UncoveredBlock>[];
  final sortedFiles = hitMaps.keys.toList()..sort();

  for (final file in sortedFiles) {
    final lineHits = hitMaps[file]!.lineHits;
    final sortedLines = lineHits.keys.toList()..sort();
    var current = <int>[];

    for (final line in sortedLines) {
      if (lineHits[line] == 0) {
        current.add(line);
      } else if (current.isNotEmpty) {
        blocks.add(UncoveredBlock(file: file, uncoveredLines: current));
        current = <int>[];
      }
    }
    if (current.isNotEmpty) {
      blocks.add(UncoveredBlock(file: file, uncoveredLines: current));
    }
  }

  return blocks;
}

/// Renders an annotated source snippet around [block] with up to
/// [contextLines] above and below.
String renderSnippet(
  List<String> sourceLines,
  Map<int, int> lineHits,
  UncoveredBlock block, {
  required int contextLines,
}) {
  assert(contextLines >= 0);

  final windowStart = max(1, block.startLine - contextLines);
  final windowEnd = min(sourceLines.length, block.endLine + contextLines);
  if (windowStart > windowEnd) return '';

  final lineWidth = windowEnd.toString().length;
  var hitWidth = 1;
  for (var line = windowStart; line <= windowEnd; line++) {
    final hits = lineHits[line];
    if (hits != null) {
      hitWidth = max(hitWidth, hits.toString().length);
    }
  }

  final rendered = <String>[
    for (var line = windowStart; line <= windowEnd; line++)
      _formatSnippetLine(
        line: line,
        source: sourceLines[line - 1],
        hits: lineHits[line],
        lineWidth: lineWidth,
        hitWidth: hitWidth,
      ),
  ];
  return rendered.join('\n');
}

String _formatSnippetLine({
  required int line,
  required String source,
  required int? hits,
  required int lineWidth,
  required int hitWidth,
}) {
  final marker = hits == 0 ? '>' : ' ';
  final lineCol = line.toString().padLeft(lineWidth);
  final hitCol = (hits?.toString() ?? '').padLeft(hitWidth);
  return '$marker$lineCol $hitCol | $source';
}

/// Builds the JSON-encodable report for a successful coverage run.
Map<String, Object?> buildAgenticReport({
  required Map<String, HitMap> hitMaps,
  required List<String>? Function(String file) readLines,
  required String nextCommand,
  required int contextLines,
  required int limit,
}) {
  assert(contextLines >= 0);
  assert(limit >= 0);
  final coverage = calculateCoveragePercentage(hitMaps);
  final blocks = extractUncoveredBlocks(hitMaps)
    ..sort((a, b) {
      final lengthCmp = b.uncoveredLines.length.compareTo(
        a.uncoveredLines.length,
      );
      if (lengthCmp != 0) return lengthCmp;
      final fileCmp = a.file.compareTo(b.file);
      if (fileCmp != 0) return fileCmp;
      return a.startLine.compareTo(b.startLine);
    });
  final fileSummaries =
      [
        for (final MapEntry(key: file, value: hitMap) in hitMaps.entries)
          if (hitMap.lineHits.isNotEmpty)
            (file: file, coverage: calculateCoveragePercentage({file: hitMap})),
      ].where((e) => _uncoveredLines(e.coverage) > 0).toList()..sort((a, b) {
        final uncoveredCmp = _uncoveredLines(
          b.coverage,
        ).compareTo(_uncoveredLines(a.coverage));
        return uncoveredCmp != 0 ? uncoveredCmp : a.file.compareTo(b.file);
      });
  final uncoveredFilesJson = {
    for (final entry in fileSummaries)
      entry.file: _coverageSummaryJson(entry.coverage),
  };
  final coverageJson = {
    'uncovered_files': uncoveredFilesJson,
    ..._coverageSummaryJson(coverage),
    'uncovered_blocks': blocks.length,
  };

  if (blocks.isEmpty) {
    return {
      'status': 'complete',
      'coverage': coverageJson,
      'next_command': nextCommand,
    };
  }

  final selectedBlocks = limit == 0 || limit >= blocks.length
      ? blocks
      : blocks.take(limit);
  final linesCache = <String, List<String>>{};
  final targets = [
    for (final block in selectedBlocks)
      {
        'file': block.file,
        'start_line': block.startLine,
        'end_line': block.endLine,
        'uncovered_lines': block.uncoveredLines,
        'snippet': renderSnippet(
          linesCache.putIfAbsent(
            block.file,
            () => readLines(block.file) ?? const <String>[],
          ),
          hitMaps[block.file]!.lineHits,
          block,
          contextLines: contextLines,
        ),
      },
  ];

  return {
    'status': 'next_targets',
    'coverage': coverageJson,
    'targets': targets,
    'next_command': nextCommand,
  };
}

int _uncoveredLines(CoverageResult coverage) =>
    coverage.totalLines - coverage.coveredLines;

Map<String, Object> _coverageSummaryJson(CoverageResult coverage) => {
  'percent': (coverage.percentage * 100).round() / 100,
  'uncovered_lines': _uncoveredLines(coverage),
};

/// Builds the JSON-encodable report when the test command fails.
Map<String, Object?> buildTestFailedReport({
  required int exitCode,
  required String testOutput,
  required String nextCommand,
}) => {
  'status': 'test_failed',
  'exit_code': exitCode,
  'test_output': testOutput,
  'next_command': nextCommand,
};

final _safeShellArg = RegExp(r'^[a-zA-Z0-9_@%+=:,./-]+$');

/// Reconstructs the `dart run coverage:agentic` command with [arguments]
/// safely shell-quoted where needed.
String formatNextCommand(List<String> arguments) => [
  'dart run coverage:agentic',
  for (final arg in arguments) _quoteShellArg(arg),
].join(' ');

String _quoteShellArg(String arg) {
  if (arg.isEmpty) return "''";
  if (_safeShellArg.hasMatch(arg)) return arg;
  return "'${arg.replaceAll("'", r"'\''")}'";
}
