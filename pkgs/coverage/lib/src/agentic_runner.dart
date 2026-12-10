// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import 'hitmap.dart';
import 'resolver.dart';
import 'vm_coverage_runner.dart';

/// Result of running a command and collecting in-memory coverage.
sealed class AgenticRunResult {}

final class AgenticRunSuccess implements AgenticRunResult {
  const AgenticRunSuccess(this.hitMaps);

  /// Coverage hitmaps keyed by POSIX-style path relative to the package root.
  final Map<String, HitMap> hitMaps;
}

final class AgenticRunFailure implements AgenticRunResult {
  const AgenticRunFailure({required this.exitCode, required this.output})
    : assert(exitCode != 0);

  final int exitCode;
  final String output;
}

String _appendMessage(String childOutput, String message) {
  if (childOutput.isEmpty) return '$message\n';
  final sep = childOutput.endsWith('\n') ? '' : '\n';
  return '$childOutput$sep$message\n';
}

/// Returns [filePath] relative to [from] with POSIX `/` path separators.
@visibleForTesting
String relativePosixPath(
  String filePath, {
  required String from,
  required p.Context pathContext,
}) {
  final relativePath = pathContext.relative(filePath, from: from);
  if (pathContext.style == p.Style.windows) {
    return relativePath.replaceAll(r'\', '/');
  }
  return relativePath;
}

Future<Map<String, HitMap>> _resolveRelativeHitMaps({
  required List<Map<String, dynamic>> rawCoverage,
  required String canonicalPackageDir,
  required Set<String> scopeOutput,
}) async {
  final resolver = await Resolver.create(packagePath: canonicalPackageDir);
  final parsed = HitMap.parseJsonSync(
    rawCoverage,
    checkIgnoredLines: true,
    ignoredLinesInFilesCache: {},
    resolver: resolver,
    scopeOutput: scopeOutput,
  );

  final resolvedHitMaps = <String, HitMap>{};
  for (final MapEntry(key: uri, value: hitMap) in parsed.entries) {
    final resolvedPath = resolver.resolve(uri);
    if (resolvedPath == null) continue;
    final relativePath = relativePosixPath(
      resolvedPath,
      from: canonicalPackageDir,
      pathContext: p.context,
    );
    resolvedHitMaps.merge({relativePath: hitMap});
  }
  return resolvedHitMaps;
}

/// Runs `dart run ... [command]` in [packageDir], collects line coverage in
/// memory via the VM service without writing any files to disk, and returns
/// either resolved relative-path hitmaps or captured failure output.
Future<AgenticRunResult> runAndCollectHitMaps({
  required String packageDir,
  required List<String> command,
  required Set<String> scopeOutput,
  void Function(Process process)? onProcessStarted,
}) async {
  final canonicalPackageDir = Directory(packageDir).resolveSymbolicLinksSync();
  final result = await runDartAndCollectCoverage(
    command: command,
    scopeOutput: scopeOutput,
    workingDirectory: canonicalPackageDir,
    forwardOutput: false,
    port: '0',
    branchCoverage: false,
    functionCoverage: false,
    onProcessStarted: onProcessStarted,
  );

  final coverage = result.coverage;
  if (result.exitCode != 0 || coverage == null) {
    final childOutput = result.capturedOutput ?? '';
    final diagnostic = result.diagnostic;
    return AgenticRunFailure(
      exitCode: result.exitCode,
      output: diagnostic == null
          ? childOutput
          : _appendMessage(childOutput, diagnostic),
    );
  }

  final rawCoverage = (coverage['coverage'] as List)
      .cast<Map<String, dynamic>>();
  return AgenticRunSuccess(
    await _resolveRelativeHitMaps(
      rawCoverage: rawCoverage,
      canonicalPackageDir: canonicalPackageDir,
      scopeOutput: scopeOutput,
    ),
  );
}
