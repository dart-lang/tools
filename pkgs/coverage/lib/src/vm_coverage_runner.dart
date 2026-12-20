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
const _sigkillGraceTimeout = Duration(seconds: 2);
const _streamDrainTimeout = Duration(seconds: 3);

const _earlyExitZeroMessage =
    'Process exited with code 0 before coverage could be collected.';

final _exitAfterCollectTimeoutMessage =
    'Process did not exit within ${_exitAfterCollectTimeout.inSeconds}s after '
    'coverage was collected, so it was killed. This usually means the tests '
    'left something running, such as an isolate, a timer, an open socket or '
    'an unclosed stream.';

final _devToolsBannerRegExp = RegExp(
  r'^The Dart DevTools debugger and profiler\b.* is available at: ',
);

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

_CollectionOutcome _earlyExitOutcome(
  int code, {
  required bool serviceReady,
  Object? error,
}) {
  final baseMessage = switch ((code, serviceReady)) {
    (0, _) => _earlyExitZeroMessage,
    (_, true) =>
      'Process exited with code $code before coverage collection finished.',
    (_, false) =>
      'Process exited before the VM service was ready (exit code $code).',
  };
  final diagnostic = error == null
      ? baseMessage
      : '$baseMessage Collection error: $error';
  return (
    exitCode: code == 0 ? 1 : code,
    coverage: null,
    diagnostic: diagnostic,
  );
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
}) async {
  final cancelCompleter = Completer<void>();

  Future<Map<String, dynamic>> startCollect() => collectWithCancel(
    serviceUri,
    true,
    true,
    false,
    scopeOutput,
    timeout: _connectTimeout,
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
        cancelCompleter.complete();
        return null;
      },
    );
    if (lateCollection is Map<String, dynamic>) {
      return (exitCode: raced, coverage: lateCollection, diagnostic: null);
    }
    return _earlyExitOutcome(
      raced,
      serviceReady: true,
      error: lateCollection is AsyncError ? lateCollection.error : null,
    );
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
    if (timedOutWaitingForExit) {
      Error.throwWithStackTrace(collected.error, collected.stackTrace);
    }
    return _earlyExitOutcome(
      exitCode,
      serviceReady: true,
      error: collected.error,
    );
  }

  var timedOutWaitingForExit = false;
  final exitCode = await exitCodeFuture.timeout(
    _exitAfterCollectTimeout,
    onTimeout: () async {
      timedOutWaitingForExit = true;
      await _terminateProcess(process, exitCodeFuture);
      return 1;
    },
  );
  return (
    exitCode: exitCode,
    coverage: collected as Map<String, dynamic>,
    diagnostic: timedOutWaitingForExit ? _exitAfterCollectTimeoutMessage : null,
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
    if (!serviceUriCompleter.isCompleted &&
        !vmServiceStartFailed &&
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
    var devToolsBannerStripped = false;
    subscriptions.addAll([
      process.stdout.lines().listen((line) {
        if (consumeServiceUri(line)) return;
        if (serviceUriCompleter.isCompleted &&
            !devToolsBannerStripped &&
            _devToolsBannerRegExp.hasMatch(line)) {
          devToolsBannerStripped = true;
          return;
        }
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
      );
      await drainStreams();
      outcome = collected;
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
