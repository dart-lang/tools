// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:io';

import 'collect.dart';
import 'util.dart';

const _connectTimeout = Duration(seconds: 10);
const _earlyExitCollectTimeout = Duration(seconds: 3);
const _nonZeroExitCollectGrace = Duration(seconds: 1);
const _exitAfterCollectTimeout = Duration(seconds: 10);
const _errorKillTimeout = Duration(seconds: 3);
const _streamDrainTimeout = Duration(seconds: 3);

const _earlyExitZeroMessage =
    'Process exited with code 0 before coverage could be collected.';

String _earlyExitMessage(int exitCode) =>
    'Process exited with code $exitCode before coverage collection finished.';

/// Result of running a Dart VM command and collecting coverage over the VM
/// service.
final class VmCoverageRunResult {
  const VmCoverageRunResult({
    required this.exitCode,
    this.coverage,
    this.diagnostic,
    this.capturedOutput,
  }) : assert(coverage != null || exitCode != 0);

  final int exitCode;
  final Map<String, dynamic>? coverage;
  final String? diagnostic;
  final String? capturedOutput;
}

final class _CollectionError {
  const _CollectionError({required this.error, required this.stackTrace});

  final Object error;
  final StackTrace stackTrace;
}

Future<({int exitCode, Map<String, dynamic>? coverage, String? diagnostic})>
_collectAndAwaitExit({
  required Uri serviceUri,
  required Set<String> scopeOutput,
  required Process process,
  required Future<int> exitCodeFuture,
  required bool forwardOutput,
  required bool branchCoverage,
  required bool functionCoverage,
}) async {
  Future<Map<String, dynamic>> startCollect() => collect(
    serviceUri,
    true,
    true,
    false,
    scopeOutput,
    timeout: _connectTimeout,
    functionCoverage: functionCoverage,
    branchCoverage: branchCoverage,
  );

  // When capturing output silently, suppress StdoutLog prints inside collect().
  final collectionFuture = forwardOutput
      ? startCollect()
      : runZoned(
          startCollect,
          zoneSpecification: ZoneSpecification(print: (_, _, _, _) {}),
        );

  final safeCollection = collectionFuture.then<Object?>(
    (value) => value,
    onError: (Object error, StackTrace stackTrace) =>
        _CollectionError(error: error, stackTrace: stackTrace),
  );

  final raced = await Future.any<Object?>([safeCollection, exitCodeFuture]);
  if (raced is int) {
    final lateCollection = await safeCollection.timeout(
      raced == 0 ? _earlyExitCollectTimeout : _nonZeroExitCollectGrace,
      onTimeout: () => null,
    );
    if (lateCollection is Map<String, dynamic>) {
      return (exitCode: raced, coverage: lateCollection, diagnostic: null);
    }
    return (
      exitCode: raced == 0 ? 1 : raced,
      coverage: null,
      diagnostic: raced == 0 ? _earlyExitZeroMessage : _earlyExitMessage(raced),
    );
  }

  final collected = raced;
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

  if (collected is _CollectionError) {
    if (timedOutWaitingForExit || exitCode == 0) {
      Error.throwWithStackTrace(collected.error, collected.stackTrace);
    }
    return (
      exitCode: exitCode,
      coverage: null,
      diagnostic: _earlyExitMessage(exitCode),
    );
  }

  return (
    exitCode: exitCode,
    coverage: collected as Map<String, dynamic>,
    diagnostic: timedOutWaitingForExit
        ? 'Process did not exit within '
              '${_exitAfterCollectTimeout.inSeconds}s after coverage '
              'collection and was killed.'
        : null,
  );
}

/// Runs `dart [branch-coverage] run ... [command]` in [workingDirectory] and
/// collects coverage over the VM service.
Future<VmCoverageRunResult> runDartAndCollectCoverage({
  required List<String> command,
  required Set<String> scopeOutput,
  required String workingDirectory,
  required bool forwardOutput,
  String port = '0',
  bool branchCoverage = false,
  bool functionCoverage = false,
  void Function(Process process)? onProcessStarted,
}) async {
  assert(command.isNotEmpty);
  final process = await Process.start(dartExecutable, [
    if (branchCoverage) '--branch-coverage',
    'run',
    '--pause-isolates-on-exit',
    '--disable-service-auth-codes',
    '--enable-vm-service=$port',
    ...command,
  ], workingDirectory: workingDirectory);
  onProcessStarted?.call(process);

  final serviceUriCompleter = Completer<Uri>();
  final subscriptions = <StreamSubscription<dynamic>>[];
  final StringBuffer? output;
  var vmServiceStartFailed = false;

  bool consumeServiceUri(String line) {
    if (serviceUriCompleter.isCompleted) return false;
    final uri = extractVMServiceUri(line);
    if (uri == null) return false;
    serviceUriCompleter.complete(uri);
    return true;
  }

  void handleStderrLine(String line) {
    if (!serviceUriCompleter.isCompleted &&
        line.contains('Could not start the VM service')) {
      vmServiceStartFailed = true;
      process.kill(ProcessSignal.sigkill);
    }
  }

  if (forwardOutput) {
    output = null;
    final stdoutBroadcast = process.stdout.asBroadcastStream(
      onCancel: (sub) => sub.cancel(),
    );
    final stderrBroadcast = process.stderr.asBroadcastStream(
      onCancel: (sub) => sub.cancel(),
    );
    subscriptions.addAll([
      stdoutBroadcast.listen(stdout.add),
      stdoutBroadcast.lines().listen(consumeServiceUri),
      stderrBroadcast.listen(stderr.add),
      stderrBroadcast.lines().listen(handleStderrLine),
    ]);
  } else {
    final buffer = StringBuffer();
    output = buffer;
    subscriptions.addAll([
      process.stdout.lines().listen((line) {
        if (consumeServiceUri(line)) return;
        buffer.writeln(line);
      }),
      process.stderr.lines().listen((line) {
        buffer.writeln(line);
        handleStderrLine(line);
      }),
    ]);
  }

  final doneFutures = [
    for (final sub in subscriptions) sub.asFuture<void>().catchError((_) {}),
  ];

  Future<void> drainStreams() => Future.wait(
    doneFutures,
  ).timeout(_streamDrainTimeout, onTimeout: () => const []);

  try {
    final exitCodeFuture = process.exitCode;
    final firstReady = await Future.any<Object?>([
      serviceUriCompleter.future,
      exitCodeFuture,
    ]);

    final ({int exitCode, Map<String, dynamic>? coverage, String? diagnostic})
    outcome;
    if (firstReady is int) {
      await drainStreams();
      outcome = vmServiceStartFailed
          ? (
              exitCode: 1,
              coverage: null,
              diagnostic: 'Could not start the VM service.',
            )
          : firstReady == 0
          ? (exitCode: 1, coverage: null, diagnostic: _earlyExitZeroMessage)
          : (
              exitCode: firstReady,
              coverage: null,
              diagnostic:
                  'Process exited before the VM service was ready '
                  '(exit code $firstReady).',
            );
    } else {
      outcome = await _collectAndAwaitExit(
        serviceUri: firstReady as Uri,
        scopeOutput: scopeOutput,
        process: process,
        exitCodeFuture: exitCodeFuture,
        forwardOutput: forwardOutput,
        branchCoverage: branchCoverage,
        functionCoverage: functionCoverage,
      );
      await drainStreams();
    }

    return VmCoverageRunResult(
      exitCode: outcome.exitCode,
      coverage: outcome.coverage,
      diagnostic: outcome.diagnostic,
      capturedOutput: output?.toString(),
    );
  } finally {
    for (final sub in subscriptions) {
      await sub.cancel();
    }
    if (forwardOutput) {
      await stdout.flush();
      await stderr.flush();
    }
  }
}
