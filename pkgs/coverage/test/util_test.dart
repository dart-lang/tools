// Copyright (c) 2015, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

// ignore_for_file: only_throw_errors

import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:coverage/src/util.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'test_util.dart';

const _failCount = 5;
const _delay = Duration(milliseconds: 10);

void main() {
  test('retry', () async {
    var count = 0;
    final stopwatch = Stopwatch()..start();

    Future failCountTimes() async {
      expect(stopwatch.elapsed, greaterThanOrEqualTo(_delay * count));

      while (count < _failCount) {
        count++;
        throw 'not yet!';
      }
      return 42;
    }

    final value = await retry(failCountTimes, _delay) as int;

    expect(value, 42);
    expect(count, _failCount);
    expect(stopwatch.elapsed, greaterThanOrEqualTo(_delay * count));
  });

  group('retry with timeout', () {
    test('if it finishes', () async {
      var count = 0;
      final stopwatch = Stopwatch()..start();

      Future failCountTimes() async {
        expect(stopwatch.elapsed, greaterThanOrEqualTo(_delay * count));

        while (count < _failCount) {
          count++;
          throw 'not yet!';
        }
        return 42;
      }

      final safeTimoutDuration = _delay * _failCount * 10;
      final value =
          await retry(failCountTimes, _delay, timeout: safeTimoutDuration)
              as int;

      expect(value, 42);
      expect(count, _failCount);
      expect(stopwatch.elapsed, greaterThanOrEqualTo(_delay * count));
    });

    test('if it does not finish', () async {
      var count = 0;
      final stopwatch = Stopwatch()..start();

      var caught = false;
      var countAfterError = 0;

      Future failCountTimes() async {
        if (caught) {
          countAfterError++;
        }
        expect(stopwatch.elapsed, greaterThanOrEqualTo(_delay * count));

        count++;
        throw 'never';
      }

      final unsafeTimeoutDuration = _delay * (_failCount / 2);

      try {
        await retry(failCountTimes, _delay, timeout: unsafeTimeoutDuration);
        // ignore: avoid_catching_errors
      } on StateError catch (e) {
        expect(e.message, 'Failed to complete within 25ms');
        caught = true;

        expect(
          countAfterError,
          0,
          reason: 'Execution should stop after a timeout',
        );

        await Future<dynamic>.delayed(_delay * 3);

        expect(countAfterError, 0, reason: 'Even after a delay');
      }

      expect(caught, isTrue);
    });

    test(
      'calls onDiscard if an in-flight attempt resolves after timeout',
      () async {
        final attempt = Completer<int>();
        final discarded = Completer<Object?>();

        await expectLater(
          retry(
            () => attempt.future,
            _delay,
            timeout: _delay,
            onDiscard: discarded.complete,
          ),
          throwsStateError,
        );

        expect(discarded.isCompleted, isFalse);

        attempt.complete(42);
        expect(await discarded.future, 42);
      },
    );
  });

  group('retry with cancel', () {
    Matcher throwsCancelled() => throwsA(
      isA<StateError>().having((e) => e.message, 'message', 'Cancelled'),
    );

    Matcher throwsTimedOut(String duration) => throwsA(
      isA<StateError>().having(
        (e) => e.message,
        'message',
        'Failed to complete within $duration',
      ),
    );

    Future<void> runTracked(
      Future<void> Function(Zone retryZone, List<Timer> timers) body,
    ) async {
      final timers = <Timer>[];
      final retryZone = Zone.current.fork(
        specification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, f) {
            final timer = parent.createTimer(zone, duration, f);
            timers.add(timer);
            return timer;
          },
          createPeriodicTimer: (self, parent, zone, period, f) {
            final timer = parent.createPeriodicTimer(zone, period, f);
            timers.add(timer);
            return timer;
          },
        ),
      );

      try {
        await body(retryZone, timers);
        await pumpEventQueue();
        expect(
          timers.where((t) => t.isActive),
          isEmpty,
          reason: 'Expected no active timers to remain',
        );
      } finally {
        for (final timer in timers) {
          timer.cancel();
        }
      }
    }

    test('stops retrying when cancel completes', () async {
      await runTracked((retryZone, timers) async {
        final cancel = Completer<void>();
        var attempts = 0;

        final future = retryZone.run(
          () => retry(
            () async {
              attempts++;
              if (attempts == 2) {
                cancel.complete();
              }
              throw 'not ready';
            },
            _delay,
            cancel: cancel.future,
          ),
        );

        await expectLater(future, throwsCancelled());
        final attemptsAtCancel = attempts;
        await Future<void>.delayed(_delay * 3);
        expect(attempts, attemptsAtCancel);
      });
    });

    test('cancels immediately while sleeping in retry backoff with no leaked '
        'timers', () async {
      await runTracked((retryZone, timers) async {
        final cancel = Completer<void>();
        final firstAttemptFailed = Completer<void>();
        var attempts = 0;

        final future = retryZone.run(
          () => retry(
            () async {
              attempts++;
              firstAttemptFailed.complete();
              throw 'not ready';
            },
            const Duration(hours: 1),
            cancel: cancel.future,
          ),
        );

        await firstAttemptFailed.future;
        await pumpEventQueue();
        expect(timers.where((t) => t.isActive), hasLength(1));

        cancel.complete();
        await expectLater(future, throwsCancelled());
        expect(attempts, 1);
        expect(timers.where((t) => t.isActive), isEmpty);
      });
    });

    test(
      'already-completed cancel value never invokes f and leaves no timers',
      () async {
        await runTracked((retryZone, timers) async {
          var attempts = 0;

          final future = retryZone.run(
            () => retry(
              () {
                attempts++;
                return Future.value(42);
              },
              const Duration(hours: 1),
              timeout: const Duration(hours: 1),
              cancel: Future<void>.value(),
            ),
          );

          await expectLater(future, throwsCancelled());
          expect(attempts, 0);
          expect(timers.where((t) => t.isActive), isEmpty);
        });
      },
    );

    test(
      'already-completed cancel error never invokes f and leaves no timers',
      () async {
        await runTracked((retryZone, timers) async {
          var attempts = 0;
          final cancel = Completer<void>()..completeError(StateError('boom'));

          final future = retryZone.run(
            () => retry(
              () {
                attempts++;
                return Future.value(42);
              },
              const Duration(hours: 1),
              timeout: const Duration(hours: 1),
              cancel: cancel.future,
            ),
          );

          await expectLater(future, throwsCancelled());
          expect(attempts, 0);
          expect(timers.where((t) => t.isActive), isEmpty);
        });
      },
    );

    test(
      'cancel completing with an error stops retrying immediately',
      () async {
        await runTracked((retryZone, timers) async {
          final cancel = Completer<void>();
          final firstAttemptFailed = Completer<void>();
          var attempts = 0;

          final future = retryZone.run(
            () => retry(
              () async {
                attempts++;
                firstAttemptFailed.complete();
                throw 'not ready';
              },
              const Duration(hours: 1),
              cancel: cancel.future,
            ),
          );

          await firstAttemptFailed.future;
          await pumpEventQueue();
          expect(timers.where((t) => t.isActive), hasLength(1));

          cancel.completeError(Exception('cancel error'));
          await expectLater(future, throwsCancelled());
          expect(attempts, 1);
          expect(timers.where((t) => t.isActive), isEmpty);
        });
      },
    );

    test(
      'calls onDiscard if an in-flight attempt resolves after cancel',
      () async {
        await runTracked((retryZone, timers) async {
          final started = Completer<void>();
          final attempt = Completer<int>();
          final cancel = Completer<void>();
          final discarded = Completer<Object?>();

          final future = retryZone.run(
            () => retry(
              () {
                started.complete();
                return attempt.future;
              },
              const Duration(hours: 1),
              cancel: cancel.future,
              onDiscard: discarded.complete,
            ),
          );

          await started.future;
          cancel.complete();
          await expectLater(future, throwsCancelled());
          expect(discarded.isCompleted, isFalse);

          attempt.complete(99);
          expect(await discarded.future, 99);
        });
      },
    );

    test(
      'handles in-flight attempt resolving after cancel when onDiscard is null',
      () async {
        await runTracked((retryZone, timers) async {
          final started = Completer<void>();
          final attempt = Completer<int>();
          final cancel = Completer<void>();

          final future = retryZone.run(
            () => retry(
              () {
                started.complete();
                return attempt.future;
              },
              const Duration(hours: 1),
              cancel: cancel.future,
            ),
          );

          await started.future;
          cancel.complete();
          await expectLater(future, throwsCancelled());

          attempt.complete(99);
        });
      },
    );

    test(
      'ignores synchronous and asynchronous errors thrown by onDiscard',
      () async {
        await runTracked((retryZone, timers) async {
          final syncStarted = Completer<void>();
          final syncAttempt = Completer<int>();
          final syncCancel = Completer<void>();
          var syncDiscardCalled = false;

          final syncFuture = retryZone.run(
            () => retry(
              () {
                syncStarted.complete();
                return syncAttempt.future;
              },
              const Duration(hours: 1),
              cancel: syncCancel.future,
              onDiscard: (_) {
                syncDiscardCalled = true;
                throw StateError('sync discard error');
              },
            ),
          );

          await syncStarted.future;
          syncCancel.complete();
          await expectLater(syncFuture, throwsCancelled());
          syncAttempt.complete(1);
          await pumpEventQueue();
          expect(syncDiscardCalled, isTrue);

          final asyncStarted = Completer<void>();
          final asyncAttempt = Completer<int>();
          final asyncCancel = Completer<void>();
          var asyncDiscardCalled = false;

          final asyncFuture = retryZone.run(
            () => retry(
              () {
                asyncStarted.complete();
                return asyncAttempt.future;
              },
              const Duration(hours: 1),
              cancel: asyncCancel.future,
              onDiscard: (_) async {
                asyncDiscardCalled = true;
                throw StateError('async discard error');
              },
            ),
          );

          await asyncStarted.future;
          asyncCancel.complete();
          await expectLater(asyncFuture, throwsCancelled());
          asyncAttempt.complete(2);
          await pumpEventQueue();
          expect(asyncDiscardCalled, isTrue);
        });
      },
    );

    test(
      'in-flight attempt throwing after cancel does not discard or retry',
      () async {
        await runTracked((retryZone, timers) async {
          final started = Completer<void>();
          final attempt = Completer<int>();
          final cancel = Completer<void>();
          var attempts = 0;
          var discarded = false;

          final future = retryZone.run(
            () => retry(
              () {
                attempts++;
                started.complete();
                return attempt.future;
              },
              const Duration(hours: 1),
              cancel: cancel.future,
              onDiscard: (_) => discarded = true,
            ),
          );

          await started.future;
          cancel.complete();
          await expectLater(future, throwsCancelled());

          attempt.completeError(Exception('late failure'));
          await pumpEventQueue();
          expect(discarded, isFalse);
          expect(attempts, 1);
          expect(timers, isEmpty);
        });
      },
    );

    test(
      'cancel completing after success does not discard or cause errors',
      () async {
        await runTracked((retryZone, timers) async {
          final cancelValue = Completer<void>();
          var discarded = false;

          final result1 = await retryZone.run(
            () => retry(
              () => Future.value(7),
              const Duration(hours: 1),
              cancel: cancelValue.future,
              onDiscard: (_) => discarded = true,
            ),
          );
          expect(result1, 7);
          cancelValue.complete();

          final cancelError = Completer<void>();
          final result2 = await retryZone.run(
            () => retry(
              () => Future.value(8),
              const Duration(hours: 1),
              cancel: cancelError.future,
              onDiscard: (_) => discarded = true,
            ),
          );
          expect(result2, 8);
          cancelError.completeError(Exception('late cancel error'));
          await pumpEventQueue();
          expect(discarded, isFalse);
        });
      },
    );

    test(
      'cancel before timeout throws Cancelled and cancels timeout timer',
      () async {
        await runTracked((retryZone, timers) async {
          final started = Completer<void>();
          final attempt = Completer<int>();
          final cancel = Completer<void>();

          final future = retryZone.run(
            () => retry(
              () {
                started.complete();
                return attempt.future;
              },
              const Duration(hours: 1),
              timeout: const Duration(hours: 1),
              cancel: cancel.future,
            ),
          );

          await started.future;
          expect(timers.where((t) => t.isActive), hasLength(1));

          cancel.complete();
          await expectLater(future, throwsCancelled());
          expect(timers.where((t) => t.isActive), isEmpty);
        });
      },
    );

    test(
      'timeout before cancel throws timeout error and ignores later cancel',
      () async {
        await runTracked((retryZone, timers) async {
          final attempt = Completer<int>();
          final cancel = Completer<void>();

          final future = retryZone.run(
            () => retry(
              () => attempt.future,
              const Duration(hours: 1),
              timeout: const Duration(milliseconds: 20),
              cancel: cancel.future,
            ),
          );

          await expectLater(future, throwsTimedOut('20ms'));
          cancel.completeError(Exception('late cancel'));
        });
      },
    );

    test(
      'normal success with timeout and cancel cancels timeout timer',
      () async {
        await runTracked((retryZone, timers) async {
          final cancel = Completer<void>();

          final result = await retryZone.run(
            () => retry(
              () => Future.value(123),
              const Duration(hours: 1),
              timeout: const Duration(hours: 1),
              cancel: cancel.future,
            ),
          );

          expect(result, 123);
          expect(timers.where((t) => t.isActive), isEmpty);
        });
      },
    );
  });

  group('extractVMServiceUri', () {
    test('returns null when not found', () {
      expect(extractVMServiceUri('foo bar baz'), isNull);
    });

    test('returns null for an incorrectly formatted URI', () {
      const msg = 'Observatory listening on :://';
      expect(extractVMServiceUri(msg), null);
    });

    test('returns URI at end of string', () {
      const msg = 'Observatory listening on http://foo.bar:9999/';
      expect(extractVMServiceUri(msg), Uri.parse('http://foo.bar:9999/'));
    });

    test('returns URI with auth token at end of string', () {
      const msg = 'Observatory listening on http://foo.bar:9999/cG90YXRv/';
      expect(
        extractVMServiceUri(msg),
        Uri.parse('http://foo.bar:9999/cG90YXRv/'),
      );
    });

    test('return URI embedded within string', () {
      const msg = '1985-10-26 Observatory listening on http://foo.bar:9999/ **';
      expect(extractVMServiceUri(msg), Uri.parse('http://foo.bar:9999/'));
    });

    test('return URI with auth token embedded within string', () {
      const msg =
          '1985-10-26 Observatory listening on http://foo.bar:9999/cG90YXRv/ **';
      expect(
        extractVMServiceUri(msg),
        Uri.parse('http://foo.bar:9999/cG90YXRv/'),
      );
    });

    test('handles new Dart VM service message format', () {
      const msg =
          'The Dart VM service is listening on http://foo.bar:9999/cG90YXRv/';
      expect(
        extractVMServiceUri(msg),
        Uri.parse('http://foo.bar:9999/cG90YXRv/'),
      );
    });
  });

  group('getIgnoredLines', () {
    const invalidSources = [
      '''final str = ''; // coverage:ignore-start
        final str = '';
        final str = ''; // coverage:ignore-start
        ''',
      '''final str = ''; // coverage:ignore-start
        final str = '';
        final str = ''; // coverage:ignore-start
        final str = ''; // coverage:ignore-end
        final str = '';
        final str = ''; // coverage:ignore-end
        ''',
      '''final str = ''; // coverage:ignore-start
        final str = '';
        final str = ''; // coverage:ignore-end
        final str = '';
        final str = ''; // coverage:ignore-end
        ''',
      '''final str = ''; // coverage:ignore-end
        final str = '';
        final str = ''; // coverage:ignore-start
        final str = '';
        final str = ''; // coverage:ignore-end
        ''',
      '''final str = ''; // coverage:ignore-end
        final str = '';
        final str = ''; // coverage:ignore-end
        ''',
      '''final str = ''; // coverage:ignore-end
        final str = '';
        final str = ''; // coverage:ignore-start
        ''',
      '''final str = ''; // coverage:ignore-end
        ''',
      '''final str = ''; // coverage:ignore-start
        ''',
    ];

    test('throws FormatException when the annotations are not balanced', () {
      void runTest(int index, String errMsg) {
        final content = invalidSources[index].split('\n');
        expect(
          () => getIgnoredLines('content-$index.dart', content),
          throwsA(
            allOf(
              isFormatException,
              predicate((FormatException e) => e.message == errMsg),
            ),
          ),
          reason: 'expected FormatException with message "$errMsg"',
        );
      }

      runTest(
        0,
        'coverage:ignore-start found at content-0.dart:'
        '3 before previous coverage:ignore-start ended',
      );
      runTest(
        1,
        'coverage:ignore-start found at content-1.dart:'
        '3 before previous coverage:ignore-start ended',
      );
      runTest(2, 'unmatched coverage:ignore-end found at content-2.dart:5');
      runTest(3, 'unmatched coverage:ignore-end found at content-3.dart:1');
      runTest(4, 'unmatched coverage:ignore-end found at content-4.dart:1');
      runTest(5, 'unmatched coverage:ignore-end found at content-5.dart:1');
      runTest(6, 'unmatched coverage:ignore-end found at content-6.dart:1');
      runTest(
        7,
        'coverage:ignore-start found at content-7.dart:'
        '1 has no matching coverage:ignore-end',
      );
    });

    test('returns null when the annotations are not '
        'balanced but the whole file is ignored', () {
      for (final content in invalidSources) {
        final lines = content.split('\n');
        lines.add(' // coverage:ignore-file');
        expect(getIgnoredLines('', lines), null);
      }
    });

    test('returns null when the whole file is ignored', () {
      final lines =
          '''final str = ''; // coverage:ignore-start
      final str = ''; // coverage:ignore-end
      final str = ''; // coverage:ignore-file
      '''
              .split('\n');

      expect(getIgnoredLines('', lines), null);
    });

    test('return the correct range of lines ignored', () {
      final lines =
          '''
      final str = ''; // coverage:ignore-start
      final str = ''; // coverage:ignore-line
      final str = ''; // coverage:ignore-end
      final str = ''; // coverage:ignore-start
      final str = ''; // coverage:ignore-line
      final str = ''; // coverage:ignore-end
      '''
              .split('\n');

      expect(getIgnoredLines('', lines), [
        [1, 3],
        [4, 6],
      ]);
    });

    test('return the correct list of lines ignored', () {
      final lines =
          '''
      final str = ''; // coverage:ignore-line
      final str = ''; // coverage:ignore-line
      final str = ''; // coverage:ignore-line
      '''
              .split('\n');

      expect(getIgnoredLines('', lines), [
        [1, 1],
        [2, 2],
        [3, 3],
      ]);
    });

    test('ignore comments have no effect inside string literals', () {
      final lines =
          '''
      final str = '// coverage:ignore-file';
      final str = '// coverage:ignore-line';
      final str = ''; // coverage:ignore-line
      final str = '// coverage:ignore-start';
      final str = '// coverage:ignore-end';
      '''
              .split('\n');

      expect(getIgnoredLines('', lines), [
        [3, 3],
      ]);
    });

    test('allow white-space after ignore comments', () {
      // Using multiple strings, rather than splitting a multi-line string,
      // because many code editors remove trailing white-space.
      final lines = [
        "final str = ''; // coverage:ignore-start      ",
        "final str = ''; // coverage:ignore-line\t",
        "final str = ''; // coverage:ignore-end \t   \t   ",
        "final str = ''; // coverage:ignore-line     \t ",
        "final str = ''; // coverage:ignore-start    \t   ",
        "final str = ''; // coverage:ignore-end  \t    \t ",
      ];

      expect(getIgnoredLines('', lines), [
        [1, 3],
        [4, 4],
        [5, 6],
      ]);
    });

    test('allow omitting space after //', () {
      final lines = [
        "final str = ''; //coverage:ignore-start",
        "final str = ''; //coverage:ignore-line",
        "final str = ''; //coverage:ignore-end",
        "final str = ''; //coverage:ignore-line",
        "final str = ''; //coverage:ignore-start",
        "final str = ''; //coverage:ignore-end",
      ];

      expect(getIgnoredLines('', lines), [
        [1, 3],
        [4, 4],
        [5, 6],
      ]);
    });

    test('allow text after ignore comments', () {
      final lines = [
        "final str = ''; // coverage:ignore-start due to XYZ",
        "final str = ''; // coverage:ignore-line",
        "final str = ''; // coverage:ignore-end due to XYZ",
        "final str = ''; // coverage:ignore-line due to 123",
        "final str = ''; // coverage:ignore-start",
        "final str = ''; // coverage:ignore-end it is done",
      ];

      expect(getIgnoredLines('', lines), [
        [1, 3],
        [4, 4],
        [5, 6],
      ]);
    });
  });

  test('getAllWorkspaceNames', () {
    // Uses the workspace_names directory:
    // workspace_names
    // └── pkgs
    //     ├── foo
    //     │   └── foo_example  // Not part of foo's workspace.
    //     └── bar
    //         └── bar_example  // Part of bar's workspace.
    expect(
      getAllWorkspaceNames('test/workspace_names'),
      unorderedEquals(['workspace_names', 'foo', 'bar', 'bar_example']),
    );
  });

  test('getAllWorkspaceNames throws FormatException on invalid pubspec', () {
    for (final (label, content) in const [
      ('empty', ''),
      ('non_map', '- item1\n- item2\n'),
      ('invalid_yaml', 'name: [unclosed'),
      ('missing_name', 'description: no name\n'),
      ('empty_name', 'name: ""\n'),
      ('non_string_name', 'name: 123\n'),
      ('non_list_workspace', 'name: pkg\nworkspace: not_a_list\n'),
      ('non_string_workspace_entry', 'name: pkg\nworkspace:\n  - 42\n'),
      ('empty_workspace_entry', 'name: pkg\nworkspace:\n  - ""\n'),
    ]) {
      final dir = createTempDirWithRetryingTearDown('util_bad_pubspec_$label');
      File(p.join(dir.path, 'pubspec.yaml')).writeAsStringSync(content);
      expect(
        () => getAllWorkspaceNames(dir.path),
        throwsFormatException,
        reason: 'case=$label',
      );
    }
  });

  test('resolveScopeOutput', () {
    expect(
      resolveScopeOutput(const [], 'test/workspace_names'),
      equals({'workspace_names', 'foo', 'bar', 'bar_example'}),
    );
    expect(
      resolveScopeOutput(const ['custom_a', 'custom_b', 'custom_a'], 'unused'),
      equals({'custom_a', 'custom_b'}),
    );
  });

  test(
    'StandardOutExtension.lines replaces malformed UTF-8 and keeps draining',
    () async {
      final stream = Stream<List<int>>.fromIterable([
        [0xff, 0xfe, 0x0a], // invalid UTF-8 bytes followed by '\n'
        'after invalid\nline 2'.codeUnits,
      ]);

      expect(
        await stream.lines().toList(),
        equals(['\uFFFD\uFFFD', 'after invalid', 'line 2']),
      );
    },
  );

  test('IgnoredLinesContains', () {
    (List<List<int>>, int) createRandomRanges(int len) {
      final ranges = <List<int>>[];
      var line = 0;
      final rand = Random();
      while (ranges.length < len) {
        final start = line += 1 + rand.nextInt(5);
        final end = line += rand.nextInt(5);
        ranges.add([start, end]);
      }
      return (ranges, line);
    }

    bool naiveIgnoredContains(List<List<int>> ranges, int line) =>
        ranges.any((range) => range[0] <= line && range[1] >= line);

    for (final len in [0, 1, 2, 3, 10, 100, 1000]) {
      final (ranges, end) = createRandomRanges(len);
      for (var line = 0; line < end + 3; ++line) {
        expect(
          ranges.ignoredContains(line),
          naiveIgnoredContains(ranges, line),
        );
      }
    }
  });
}
