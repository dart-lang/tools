// Copyright (c) 2013, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

@TestOn('linux')
library;

import 'package:test/test.dart';
import 'package:watcher/src/directory_watcher/linux/linux_directory_watcher.dart';
import 'package:watcher/watcher.dart';

import '../utils.dart';
import 'end_to_end_tests.dart';
import 'file_tests.dart';
import 'link_tests.dart';

/// Tests here expect exact events, which holds only if no isolate in the test
/// VM forks while they run: a forked child briefly holds copies of open file
/// descriptors, so inotify's `IN_CLOSE_WRITE` for a written file can arrive
/// late and cause an extra `modify` event. Don't run processes from tests in
/// this package; see https://github.com/dart-lang/tools/issues/2952.
void main() {
  watcherFactory = LinuxDirectoryWatcher.new;

  fileTests(isNative: true);
  linkTests(isNative: true);
  endToEndTests();

  test('DirectoryWatcher creates a LinuxDirectoryWatcher on Linux', () {
    expect(DirectoryWatcher('.'), const TypeMatcher<LinuxDirectoryWatcher>());
  });
}
