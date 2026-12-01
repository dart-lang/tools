// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:io';

import 'package:cli_util/cli_util.dart';
import 'package:path/path.dart' as p;

import 'collect.dart';
import 'hitmap.dart';
import 'resolver.dart';
import 'util.dart';

/// Result of running a command and collecting in-memory coverage.
sealed class AgenticRunResult {
  const AgenticRunResult();
}

final class AgenticRunSuccess extends AgenticRunResult {
  const AgenticRunSuccess(this.hitMaps);

  /// Coverage hitmaps keyed by path relative to the package root.
  final Map<String, HitMap> hitMaps;
}

final class AgenticRunFailure extends AgenticRunResult {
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

String _withEarlyExitMessage(String childOutput) {
  const message =
      'Process exited with code 0 before coverage could be collected.';
  if (childOutput.isEmpty) return '$message\n';
  final sep = childOutput.endsWith('\n') ? '' : '\n';
  return '$childOutput$sep$message\n';
}

String get _dartExecutable =>
    dartExecutable ?? (throw StateError('Could not locate a Dart executable.'));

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
  final process = await Process.start(_dartExecutable, [
    'run',
    '--pause-isolates-on-exit',
    '--disable-service-auth-codes',
    '--enable-vm-service=0',
    ...command,
  ], workingDirectory: packageDir);
  onProcessStarted?.call(process);

  final output = StringBuffer();
  final serviceUriCompleter = Completer<Uri>();
  final stdoutDone = Completer<void>();
  final stderrDone = Completer<void>();

  final stdoutSub = process.stdout.lines().listen(
    (line) {
      if (!serviceUriCompleter.isCompleted) {
        final uri = extractVMServiceUri(line);
        if (uri != null) {
          serviceUriCompleter.complete(uri);
          return;
        }
      }
      output.writeln(line);
    },
    onDone: () {
      if (!stdoutDone.isCompleted) stdoutDone.complete();
    },
    onError: (_) {
      if (!stdoutDone.isCompleted) stdoutDone.complete();
    },
  );

  final stderrSub = process.stderr.lines().listen(
    (line) {
      output.writeln(line);
      if (!serviceUriCompleter.isCompleted &&
          line.contains('Could not start the VM service')) {
        process.kill(ProcessSignal.sigkill);
      }
    },
    onDone: () {
      if (!stderrDone.isCompleted) stderrDone.complete();
    },
    onError: (_) {
      if (!stderrDone.isCompleted) stderrDone.complete();
    },
  );

  Future<void> drainStreams() => Future.wait([
    stdoutDone.future,
    stderrDone.future,
  ]).timeout(const Duration(seconds: 3), onTimeout: () => const []);

  try {
    final exitCodeFuture = process.exitCode;

    final firstReady = await Future.any<Object?>([
      serviceUriCompleter.future,
      exitCodeFuture,
    ]);
    if (firstReady is int) {
      await drainStreams();
      return AgenticRunFailure(
        exitCode: firstReady == 0 ? 1 : firstReady,
        output: firstReady == 0
            ? _withEarlyExitMessage(output.toString())
            : output.toString(),
      );
    }

    final serviceUri = firstReady as Uri;

    // Suppress StdoutLog prints inside collect() so stdout stays pure JSON.
    final collectionFuture = runZoned(
      () => collect(
        serviceUri,
        true,
        true,
        false,
        scopeOutput,
        timeout: const Duration(seconds: 10),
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
      if (raced != 0) {
        await drainStreams();
        return AgenticRunFailure(exitCode: raced, output: output.toString());
      }
      collected = await safeCollection.timeout(
        const Duration(seconds: 3),
        onTimeout: () => null,
      );
      await drainStreams();
      if (collected == null || collected is _CollectionError) {
        return AgenticRunFailure(
          exitCode: 1,
          output: _withEarlyExitMessage(output.toString()),
        );
      }
    } else {
      collected = raced;
      var timedOutWaitingForExit = false;
      final exitTimeout = collected is _CollectionError
          ? const Duration(seconds: 3)
          : const Duration(seconds: 10);
      final exitCode = await exitCodeFuture.timeout(
        exitTimeout,
        onTimeout: () {
          timedOutWaitingForExit = true;
          process.kill();
          return 1;
        },
      );
      await drainStreams();

      if (collected is _CollectionError &&
          (timedOutWaitingForExit || exitCode == 0)) {
        Error.throwWithStackTrace(collected.error, collected.stackTrace);
      }
      if (exitCode != 0) {
        return AgenticRunFailure(exitCode: exitCode, output: output.toString());
      }
    }

    final rawCoverage =
        ((collected as Map<String, dynamic>)['coverage'] as List)
            .cast<Map<String, dynamic>>();
    final resolver = await Resolver.create(packagePath: packageDir);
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

    return AgenticRunSuccess(resolvedHitMaps);
  } finally {
    await stdoutSub.cancel();
    await stderrSub.cancel();
  }
}
