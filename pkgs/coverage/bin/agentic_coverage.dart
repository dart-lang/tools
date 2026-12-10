// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:coverage/src/agentic_report.dart';
import 'package:coverage/src/agentic_runner.dart';
import 'package:coverage/src/util.dart';
import 'package:path/path.dart' as p;

ArgParser _createArgParser() => ArgParser(usageLineLength: 80)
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
Runs tests with line coverage and prints a compact JSON coverage summary with
per-file uncovered line ranges.

Usage: dart run coverage:agentic_coverage [OPTIONS...] [-- <command...>]

Run from the workspace root with `--package <pkg_dir>` (omit `--package` in a
single-package repo). Trailing arguments after `--` are passed to `dart run`
(default: `test --reporter=failures-only`).

Options:
${parser.usage}

Output:
  Prints compact JSON with overall `coverage` (`percent`, `uncovered_lines`,
  `total_lines`; `percent` is `null` when `total_lines` is 0) and `files`
  sorted by `uncovered_lines` descending, each with `uncovered_ranges`
  (100%-covered and ignored files are omitted). On test failure, exits non-zero
  and prints `status: "test_failed"`, `exit_code`, and `test_output`. On
  coverage collection error, exits 1 and prints `status: "error"` and
  `message`. Do not use `lcov`, `format_coverage`, or scratch scripts.

Workflow:
  1. Run `coverage:agentic_coverage` once to get the baseline JSON report. When
     delegating to subagents, pass the baseline JSON directly so they do not
     re-run baseline coverage.
  2. Inspect `lib/` code at `uncovered_ranges` and batch new tests by file or
     feature.
  3. Iterate on test failures, `dart format`, and `dart analyze --fatal-infos`
     using plain `dart test` first, as it is faster.
  4. Re-run `coverage:agentic_coverage` sequentially only after tests pass
     (never in parallel with `dart test`, and skip re-running coverage after
     lint-only or formatting edits to test files). Repeat until `files` is empty
     or the target coverage is met.

Ignoring lines:
  For genuinely unreachable or untestable code, coverage respects:
    // coverage:ignore-line
    // coverage:ignore-start ... // coverage:ignore-end
    // coverage:ignore-file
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

  final packageDir = p.normalize(p.absolute(args.option('package')!));
  if (!FileSystemEntity.isDirectorySync(packageDir)) {
    fail('--package is not a valid directory: $packageDir');
  }

  final pubspecPath = getPubspecPath(packageDir);
  if (!File(pubspecPath).existsSync()) {
    fail(
      "Couldn't find $pubspecPath. Run this command in a package directory "
      'or pass --package.',
    );
  }

  final Set<String> scopeOutput;
  try {
    scopeOutput = resolveScopeOutput(
      args.multiOption('scope-output'),
      packageDir,
    );
  } on FormatException catch (e) {
    fail('Invalid pubspec.yaml: ${e.message}');
  } on FileSystemException catch (e) {
    fail('Failed to read ${e.path}: ${e.message}');
  }

  final command = args.rest.isEmpty
      ? const ['test', '--reporter=failures-only']
      : args.rest;

  return _Flags(
    packageDir: packageDir,
    scopeOutput: scopeOutput,
    command: command,
  );
}

Future<void> main(List<String> arguments) async {
  final flags = _parseArgs(arguments);

  Process? activeProcess;
  watchExitSignals((signal) {
    activeProcess?.kill(signal);
    exit(1);
  });

  Map<String, Object?> report;
  int code;
  try {
    final result = await runAndCollectHitMaps(
      packageDir: flags.packageDir,
      command: flags.command,
      scopeOutput: flags.scopeOutput,
      onProcessStarted: (process) => activeProcess = process,
    );

    switch (result) {
      case AgenticRunFailure(exitCode: final failureCode, :final output):
        report = buildTestFailedReport(
          exitCode: failureCode,
          testOutput: output,
        );
        code = failureCode;

      case AgenticRunSuccess(:final hitMaps):
        report = buildAgenticReport(hitMaps);
        code = 0;
    }
  } on Object catch (error) {
    report = buildErrorReport('$error');
    code = 1;
  }

  stdout.writeln(jsonEncode(report));
  await stdout.flush();
  await stderr.flush();
  exit(code);
}
