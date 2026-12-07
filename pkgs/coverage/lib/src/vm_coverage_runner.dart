// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:io';

import 'collect.dart';
import 'util.dart';

const _earlyExitCollectTimeout = Duration(seconds: 3);
const _nonZeroExitCollectGrace = Duration(seconds: 1);
const _exitAfterCollectTimeout = Duration(seconds: 3);
const _sigkillGraceTimeout = Duration(seconds: 2);
const _streamDrainTimeout = Duration(seconds: 3);

const _earlyExitZeroMessage =
    'Process exited with code 0 before coverage could be collected.';

typedef _CollectionOutcome = ({
  int exitCode,
  Map<String, dynamic>? coverage,
  String? diagnostic,
});

const _CollectionOutcome _vmServiceStartFailedOutcome = (
  exitCode: 1,
  coverage: null,
  diagnostic: 'Could not start the VM service.',
);

_CollectionOutcome _earlyExitOutcome(int code, {required bool serviceReady}) {
  if (code == 0) {
    return (exitCode: 1, coverage: null, diagnostic: _earlyExitZeroMessage);
  } else if (serviceReady) {
    return (
      exitCode: code,
      coverage: null,
      diagnostic:
          'Process exited with code $code before coverage collection finished.',
    );
  } else {
    return (
      exitCode: code,
      coverage: null,
      diagnostic:
          'Process exited before the VM service was ready (exit code $code).',
    );
  }
}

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

Future<void> _terminateProcess(
  Process process,
  Future<int> exitCodeFuture,
) async {
  process.kill();
  var exited = true;
  await exitCodeFuture.timeout(
    _sigkillGraceTimeout,
    onTimeout: () {
      exited = false;
      return -1;
    },
  );
  if (!exited) {
    process.kill(ProcessSignal.sigkill);
    await exitCodeFuture.timeout(_sigkillGraceTimeout, onTimeout: () => -1);
  }
}

Future<_CollectionOutcome> _collectAndAwaitExit({
  required Uri serviceUri,
  required Set<String> scopeOutput,
  required Process process,
  required Future<int> exitCodeFuture,
  required bool forwardOutput,
  required bool branchCoverage,
  required bool functionCoverage,
  required Future<void> cancel,
}) async {
  final cancelCompleter = Completer<void>();
  void cancelCollection() {
    if (!cancelCompleter.isCompleted) {
      cancelCompleter.complete();
    }
  }

  unawaited(cancel.whenComplete(cancelCollection));

  Future<Map<String, dynamic>> startCollect() => collectWithCancel(
    serviceUri,
    true,
    true,
    false,
    scopeOutput,
    functionCoverage: functionCoverage,
    branchCoverage: branchCoverage,
    cancel: cancelCompleter.future,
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
    onError: AsyncError.new,
  );

  final raced = await Future.any<Object?>([safeCollection, exitCodeFuture]);
  if (raced is int) {
    final lateCollection = await safeCollection.timeout(
      raced == 0 ? _earlyExitCollectTimeout : _nonZeroExitCollectGrace,
      onTimeout: () {
        cancelCollection();
        return null;
      },
    );
    if (lateCollection is Map<String, dynamic>) {
      return (exitCode: raced, coverage: lateCollection, diagnostic: null);
    }
    cancelCollection();
    return _earlyExitOutcome(raced, serviceReady: true);
  }

  final collected = raced;
  if (collected is AsyncError) {
    var timedOutWaitingForExit = false;
    final exitCode = await exitCodeFuture.timeout(
      _exitAfterCollectTimeout,
      onTimeout: () async {
        timedOutWaitingForExit = true;
        await _terminateProcess(process, exitCodeFuture);
        return 1;
      },
    );
    if (timedOutWaitingForExit && !cancelCompleter.isCompleted) {
      Error.throwWithStackTrace(collected.error, collected.stackTrace);
    }
    return _earlyExitOutcome(exitCode, serviceReady: true);
  }

  final exitCode = await exitCodeFuture.timeout(
    _exitAfterCollectTimeout,
    onTimeout: () async {
      await _terminateProcess(process, exitCodeFuture);
      return 0;
    },
  );
  return (
    exitCode: exitCode,
    coverage: collected as Map<String, dynamic>,
    diagnostic: null,
  );
}

/// Runs `dart [branch-coverage] run ... [command]` in [workingDirectory] and
/// collects coverage over the VM service.
Future<VmCoverageRunResult> runDartAndCollectCoverage({
  required List<String> command,
  required Set<String> scopeOutput,
  required String workingDirectory,
  required bool forwardOutput,
  required String port,
  required bool branchCoverage,
  required bool functionCoverage,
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

  final serviceUriCompleter = Completer<Uri>();
  final vmServiceFailedCompleter = Completer<void>();
  final subscriptions = <StreamSubscription<dynamic>>[];
  final StringBuffer? output;
  var vmServiceStartFailed = false;

  bool consumeServiceUri(String line) {
    if (serviceUriCompleter.isCompleted || vmServiceStartFailed) return false;
    final uri = extractVMServiceUri(line);
    if (uri == null) return false;
    serviceUriCompleter.complete(uri);
    return true;
  }

  void handleStderrLine(String line) {
    if (!vmServiceStartFailed &&
        line.contains('Could not start the VM service')) {
      vmServiceStartFailed = true;
      if (!vmServiceFailedCompleter.isCompleted) {
        vmServiceFailedCompleter.complete();
      }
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

  var processExited = false;
  final exitCodeFuture = process.exitCode.whenComplete(() {
    processExited = true;
  });

  try {
    onProcessStarted?.call(process);
    final firstReady = await Future.any<Object?>([
      serviceUriCompleter.future,
      exitCodeFuture,
    ]);

    final _CollectionOutcome outcome;
    if (firstReady is int) {
      await drainStreams();
      outcome = vmServiceStartFailed
          ? _vmServiceStartFailedOutcome
          : _earlyExitOutcome(firstReady, serviceReady: false);
    } else {
      final collected = await _collectAndAwaitExit(
        serviceUri: firstReady as Uri,
        scopeOutput: scopeOutput,
        process: process,
        exitCodeFuture: exitCodeFuture,
        forwardOutput: forwardOutput,
        branchCoverage: branchCoverage,
        functionCoverage: functionCoverage,
        cancel: vmServiceFailedCompleter.future,
      );
      await drainStreams();
      outcome = vmServiceStartFailed ? _vmServiceStartFailedOutcome : collected;
    }

    return VmCoverageRunResult(
      exitCode: outcome.exitCode,
      coverage: outcome.coverage,
      diagnostic: outcome.diagnostic,
      capturedOutput: output?.toString(),
    );
  } finally {
    if (!processExited) {
      await _terminateProcess(process, exitCodeFuture);
    }
    for (final sub in subscriptions) {
      await sub.cancel();
    }
    if (forwardOutput) {
      await stdout.flush();
      await stderr.flush();
    }
  }
}
