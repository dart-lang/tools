// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:coverage/src/agentic.dart';
import 'package:coverage/src/agentic_runner.dart';
import 'package:coverage/src/util.dart';
import 'package:path/path.dart' as p;

const _jsonEncoder = JsonEncoder.withIndent('  ');

ArgParser _createArgParser() => ArgParser()
  ..addOption(
    'package',
    defaultsTo: '.',
    help: 'Root directory of the package.',
  )
  ..addMultiOption(
    'scope-output',
    help:
        'Package names to scope coverage to. Defaults to the package and any '
        'workspace subpackages.',
  )
  ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this help.');

class _Flags {
  const _Flags({
    required this.packageDir,
    required this.scopeOutput,
    required this.command,
  });

  final String packageDir;
  final Set<String> scopeOutput;
  final List<String> command;
}

String _usageText(ArgParser parser) =>
    '''
Runs tests with line coverage and prints a structured JSON coverage summary and
per-file uncovered line ranges.

Usage: dart run coverage:agentic [OPTIONS...] [-- <command...>]

Trailing arguments after `--` are passed to `dart run` (default: `test`).

Tip: After writing new tests, run `dart test` on them first to verify they pass
before re-running `coverage:agentic`, as plain `dart test` is faster.

${parser.usage}
''';

_Flags _parseArgs(List<String> arguments) {
  final parser = _createArgParser();

  Never fail(String message) {
    stderr.writeln('Error: $message\n');
    stderr.write(_usageText(parser));
    exit(1);
  }

  final ArgResults args;
  try {
    args = parser.parse(arguments);
  } on ArgParserException catch (e) {
    fail(e.message);
  }

  if (args.flag('help')) {
    stdout.write(_usageText(parser));
    exit(0);
  }

  final rawPackageDir = p.normalize(p.absolute(args.option('package')!));
  if (!FileSystemEntity.isDirectorySync(rawPackageDir)) {
    fail('--package is not a valid directory: $rawPackageDir');
  }
  final packageDir = Directory(rawPackageDir).resolveSymbolicLinksSync();

  final pubspecPath = getPubspecPath(packageDir);
  if (!File(pubspecPath).existsSync()) {
    fail(
      "Couldn't find $pubspecPath. Run this command in a package directory "
      'or pass --package.',
    );
  }

  final rawScopes = args.multiOption('scope-output');
  final scopeOutput =
      (rawScopes.isEmpty ? getAllWorkspaceNames(packageDir) : rawScopes)
          .toSet();

  final command = args.rest.isEmpty ? const ['test'] : args.rest;

  return _Flags(
    packageDir: packageDir,
    scopeOutput: scopeOutput,
    command: command,
  );
}

List<StreamSubscription<ProcessSignal>> _registerSignalHandlers(
  void Function(ProcessSignal) onSignal,
) {
  final signals = [
    ProcessSignal.sighup,
    ProcessSignal.sigint,
    if (!Platform.isWindows) ProcessSignal.sigterm,
  ];
  return [for (final signal in signals) signal.watch().listen(onSignal)];
}

Future<void> main(List<String> arguments) async {
  final flags = _parseArgs(arguments);

  Process? activeProcess;
  final signalSubs = _registerSignalHandlers((signal) {
    activeProcess?.kill(signal);
    exit(1);
  });

  var code = 1;
  try {
    final result = await runAndCollectHitMap(
      packageDir: flags.packageDir,
      command: flags.command,
      scopeOutput: flags.scopeOutput,
      onProcessStarted: (process) => activeProcess = process,
    );

    switch (result) {
      case AgenticRunFailure(exitCode: final failureCode, :final output):
        final report = buildTestFailedReport(
          exitCode: failureCode,
          testOutput: output,
        );
        stdout.writeln(_jsonEncoder.convert(report));
        code = failureCode;

      case AgenticRunSuccess(:final hitMaps):
        final report = buildAgenticReport(hitMaps);
        stdout.writeln(_jsonEncoder.convert(report));
        code = 0;
    }
  } finally {
    for (final sub in signalSubs) {
      await sub.cancel();
    }
  }

  await stdout.flush();
  await stderr.flush();
  exit(code);
}
