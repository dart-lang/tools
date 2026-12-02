// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'collect.dart';
import 'hitmap.dart';
import 'resolver.dart';
import 'util.dart';

const _connectTimeout = Duration(seconds: 10);
const _earlyExitCollectTimeout = Duration(seconds: 3);
const _exitAfterCollectTimeout = Duration(seconds: 10);
const _errorKillTimeout = Duration(seconds: 3);
const _streamDrainTimeout = Duration(seconds: 3);

const _earlyExitMessage =
    'Process exited with code 0 before coverage could be collected.';

/// Result of running a command and collecting in-memory coverage.
sealed class AgenticRunResult {}

final class AgenticRunSuccess implements AgenticRunResult {
  const AgenticRunSuccess(this.hitMaps);

  /// Coverage hitmaps keyed by path relative to the package root.
  final Map<String, HitMap> hitMaps;
}

final class AgenticRunFailure implements AgenticRunResult {
  const AgenticRunFailure({required this.exitCode, required this.output})
    : assert(exitCode != 0);

  final int exitCode;
  final String output;
}

final class _CollectionError {
  const _CollectionError(this.error, this.stackTrace);

  final Object error;
  final StackTrace stackTrace;
}

sealed class _ProcessOutcome {}

final class _CollectedOutcome implements _ProcessOutcome {
  const _CollectedOutcome(this.rawCoverage);

  final List<Map<String, dynamic>> rawCoverage;
}

final class _FailedOutcome implements _ProcessOutcome {
  const _FailedOutcome(this.exitCode, [this.diagnostic]);

  final int exitCode;
  final String? diagnostic;
}

String _appendMessage(String childOutput, String message) {
  if (childOutput.isEmpty) return '$message\n';
  final sep = childOutput.endsWith('\n') ? '' : '\n';
  return '$childOutput$sep$message\n';
}

Future<_ProcessOutcome> _collectAndAwaitExit({
  required Uri serviceUri,
  required Set<String> scopeOutput,
  required Process process,
  required Future<int> exitCodeFuture,
}) async {
  // Suppress StdoutLog prints inside collect() so stdout stays pure JSON.
  final collectionFuture = runZoned(
    () => collect(
      serviceUri,
      true,
      true,
      false,
      scopeOutput,
      timeout: _connectTimeout,
    ),
    zoneSpecification: ZoneSpecification(print: (_, _, _, _) {}),
  );
  final safeCollection = collectionFuture.then<Object?>(
    (value) => value,
    onError: _CollectionError.new,
  );

  final raced = await Future.any<Object?>([safeCollection, exitCodeFuture]);
  final Object? collected;
  if (raced is int) {
    if (raced != 0) return _FailedOutcome(raced);
    collected = await safeCollection.timeout(
      _earlyExitCollectTimeout,
      onTimeout: () => null,
    );
    if (collected == null || collected is _CollectionError) {
      return const _FailedOutcome(1, _earlyExitMessage);
    }
  } else {
    collected = raced;
    var timedOutWaitingForExit = false;
    final exitTimeout = collected is _CollectionError
        ? _errorKillTimeout
        : _exitAfterCollectTimeout;
    final exitCode = await exitCodeFuture.timeout(
      exitTimeout,
      onTimeout: () {
        timedOutWaitingForExit = true;
        process.kill();
        return 1;
      },
    );

    if (collected is _CollectionError &&
        (timedOutWaitingForExit || exitCode == 0)) {
      Error.throwWithStackTrace(collected.error, collected.stackTrace);
    }
    if (exitCode != 0) {
      return _FailedOutcome(
        exitCode,
        timedOutWaitingForExit && collected is! _CollectionError
            ? 'Process did not exit within '
                  '${_exitAfterCollectTimeout.inSeconds}s after coverage '
                  'collection and was killed.'
            : null,
      );
    }
  }

  final rawCoverage = ((collected as Map<String, dynamic>)['coverage'] as List)
      .cast<Map<String, dynamic>>();
  return _CollectedOutcome(rawCoverage);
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
    final relativePath = p.relative(resolvedPath, from: canonicalPackageDir);
    resolvedHitMaps.merge({relativePath: hitMap});
  }
  return resolvedHitMaps;
}

/// Runs `dart run ... [command]` in [packageDir], collects line coverage in
/// memory via the VM service without writing any files to disk, and returns
/// either resolved relative-path hitmaps or captured failure output.
Future<AgenticRunResult> runAndCollectHitMap({
  required String packageDir,
  required List<String> command,
  required Set<String> scopeOutput,
  void Function(Process process)? onProcessStarted,
}) async {
  assert(command.isNotEmpty);
  final canonicalPackageDir = Directory(packageDir).resolveSymbolicLinksSync();
  final process = await Process.start(dartExecutable, [
    'run',
    '--pause-isolates-on-exit',
    '--disable-service-auth-codes',
    '--enable-vm-service=0',
    ...command,
  ], workingDirectory: canonicalPackageDir);
  onProcessStarted?.call(process);

  final output = StringBuffer();
  final serviceUriCompleter = Completer<Uri>();

  final stdoutSub = process.stdout.lines().listen((line) {
    if (!serviceUriCompleter.isCompleted) {
      final uri = extractVMServiceUri(line);
      if (uri != null) {
        serviceUriCompleter.complete(uri);
        return;
      }
    }
    output.writeln(line);
  });

  final stderrSub = process.stderr.lines().listen((line) {
    output.writeln(line);
    if (!serviceUriCompleter.isCompleted &&
        line.contains('Could not start the VM service')) {
      process.kill(ProcessSignal.sigkill);
    }
  });

  final stdoutDone = stdoutSub.asFuture<void>().catchError((_) {});
  final stderrDone = stderrSub.asFuture<void>().catchError((_) {});

  try {
    final exitCodeFuture = process.exitCode;
    final firstReady = await Future.any<Object?>([
      serviceUriCompleter.future,
      exitCodeFuture,
    ]);

    final _ProcessOutcome outcome;
    if (firstReady is int) {
      outcome = firstReady == 0
          ? const _FailedOutcome(1, _earlyExitMessage)
          : _FailedOutcome(firstReady);
    } else {
      outcome = await _collectAndAwaitExit(
        serviceUri: firstReady as Uri,
        scopeOutput: scopeOutput,
        process: process,
        exitCodeFuture: exitCodeFuture,
      );
    }

    await Future.wait([
      stdoutDone,
      stderrDone,
    ]).timeout(_streamDrainTimeout, onTimeout: () => const []);

    return switch (outcome) {
      _FailedOutcome(:final exitCode, :final diagnostic) => AgenticRunFailure(
        exitCode: exitCode,
        output: diagnostic == null
            ? output.toString()
            : _appendMessage(output.toString(), diagnostic),
      ),
      _CollectedOutcome(:final rawCoverage) => AgenticRunSuccess(
        await _resolveRelativeHitMaps(
          rawCoverage: rawCoverage,
          canonicalPackageDir: canonicalPackageDir,
          scopeOutput: scopeOutput,
        ),
      ),
    };
  } finally {
    await stdoutSub.cancel();
    await stderrSub.cancel();
  }
}
