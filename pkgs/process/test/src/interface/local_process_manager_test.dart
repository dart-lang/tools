// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:io' as io;

import 'package:path/path.dart' as p;
import 'package:process/process.dart';
import 'package:test/test.dart';

const _tempDirPrefix = 'local_process_manager_test_';
const _nonExecutableName = 'non_executable';
const _missingExecutableName = 'missing_executable';
const _chmodCommand = 'chmod';
const _readWriteMode = '0644';
const _windowsSkipReason =
    'Windows does not check POSIX executable permissions.';

final _invocations =
    <String, Object? Function(LocalProcessManager, String, String)>{
  'start': (manager, executable, workingDirectory) => manager.start(
        <Object>[executable],
        workingDirectory: workingDirectory,
      ),
  'run': (manager, executable, workingDirectory) => manager.run(
        <Object>[executable],
        workingDirectory: workingDirectory,
      ),
  'runSync': (manager, executable, workingDirectory) => manager.runSync(
        <Object>[executable],
        workingDirectory: workingDirectory,
      ),
};

Matcher _throwsExecutableNotFound({
  required Object candidates,
  required String executable,
  required String workingDirectory,
}) =>
    throwsA(
      isA<ProcessPackageExecutableNotFoundException>()
          .having((e) => e.executable, 'executable', executable)
          .having(
              (e) => e.workingDirectory, 'workingDirectory', workingDirectory)
          .having((e) => e.candidates, 'candidates', candidates)
          .having(
              (e) => e.searchPath, 'searchPath', <String>[workingDirectory]),
    );

void main() {
  group('LocalProcessManager', () {
    const processManager = LocalProcessManager();
    late io.Directory tmpDir;

    setUp(() {
      tmpDir = io.Directory.systemTemp.createTempSync(_tempDirPrefix);
    });

    tearDown(() {
      tmpDir.deleteSync(recursive: true);
    });

    for (final MapEntry(key: method, value: invoke) in _invocations.entries) {
      test(
        '$method preserves ProcessPackageExecutableNotFoundException for '
        'non-executable candidate',
        () async {
          final executable = io.File(p.join(tmpDir.path, _nonExecutableName))
            ..createSync();
          final chmod = io.Process.runSync(_chmodCommand, <String>[
            _readWriteMode,
            '--',
            executable.path,
          ]);
          expect(chmod.exitCode, 0);

          await expectLater(
            () => invoke(processManager, executable.path, tmpDir.path),
            _throwsExecutableNotFound(
              candidates: <String>[executable.path],
              executable: executable.path,
              workingDirectory: tmpDir.path,
            ),
          );
        },
        skip: io.Platform.isWindows ? _windowsSkipReason : null,
      );

      test(
        '$method preserves ProcessPackageExecutableNotFoundException for '
        'missing executable',
        () async {
          final executable = p.join(tmpDir.path, _missingExecutableName);

          await expectLater(
            () => invoke(processManager, executable, tmpDir.path),
            _throwsExecutableNotFound(
              candidates: isEmpty,
              executable: executable,
              workingDirectory: tmpDir.path,
            ),
          );
        },
      );
    }
  });
}
