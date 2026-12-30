// Copyright (c) 2013, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:mime/mime.dart';
import 'package:test/test.dart';

void _writeInChunks(
    List<int> data, int chunkSize, StreamController<List<int>> controller) {
  if (chunkSize == -1) chunkSize = data.length;

  for (var pos = 0; pos < data.length; pos += chunkSize) {
    final remaining = data.length - pos;
    final writeLength = min(chunkSize, remaining);
    controller.add(data.sublist(pos, pos + writeLength));
  }
  controller.close();
}

enum TestMode { immediateListen, delayListen, pauseResume }

void _runParseTest(
  String message,
  String boundary,
  TestMode mode, [
  List<Map<String, String>>? expectedHeaders,
  List<String?>? expectedParts,
  bool expectError = false,
  int? headerSizeLimit,
]) {
  Future<void> testWrite(List<int> data, [int chunkSize = -1]) {
    final controller = StreamController<List<int>>(sync: true);

    final stream = controller.stream.transform(
        MimeMultipartTransformer(boundary, headerSizeLimit: headerSizeLimit));
    var i = 0;
    var hadError = false;
    final completer = Completer<void>();
    final futures = <Future<void>>[];
    stream.listen((multipart) {
      final part = i++;
      if (expectedHeaders != null) {
        expect(multipart.headers, equals(expectedHeaders[part]));
      }
      switch (mode) {
        case TestMode.immediateListen:
          futures.add(multipart.fold<List<int>>(
              [], (buffer, data) => buffer..addAll(data)).then((data) {
            if (expectedParts?[part] != null) {
              expect(data, equals(expectedParts?[part]!.codeUnits));
            }
          }));

        case TestMode.delayListen:
          futures.add(
            Future(
              () => multipart.fold<List<int>>(
                [],
                (buffer, data) => buffer..addAll(data),
              ).then(
                (data) {
                  if (expectedParts?[part] != null) {
                    expect(data, equals(expectedParts?[part]!.codeUnits));
                  }
                },
              ),
            ),
          );

        case TestMode.pauseResume:
          final completer = Completer<void>();
          futures.add(completer.future);
          final buffer = <int>[];
          late StreamSubscription<List<int>> subscription;
          subscription = multipart.listen((data) {
            buffer.addAll(data);
            subscription.pause();
            Future(() => subscription.resume());
          }, onDone: () {
            if (expectedParts?[part] != null) {
              expect(buffer, equals(expectedParts?[part]!.codeUnits));
            }
            completer.complete();
          });
          addTearDown(subscription.cancel);
      }
    }, onError: (Object error) {
      // ignore: only_throw_errors
      if (error is! MimeMultipartException || !expectError) throw error;
      hadError = true;
    }, onDone: () {
      if (expectError && !hadError) {
        fail('Expected MimeMultipartException, but none was thrown');
      }
      if (expectedParts != null) {
        expect(i, equals(expectedParts.length));
      }
      futures.wait.then(completer.complete);
    });

    _writeInChunks(data, chunkSize, controller);

    return completer.future;
  }

  Future<void> testFirstPartOnly(List<int> data, [int chunkSize = -1]) {
    final completer = Completer<void>();
    final controller = StreamController<List<int>>(sync: true);

    final stream = controller.stream.transform(
        MimeMultipartTransformer(boundary, headerSizeLimit: headerSizeLimit));

    stream.first.then((multipart) {
      if (expectedHeaders != null) {
        expect(multipart.headers, equals(expectedHeaders[0]));
      }
      return multipart.fold<List<int>>([], (b, d) => b..addAll(d)).then(
        (data) {
          if (expectedParts != null && expectedParts[0] != null) {
            expect(data, equals(expectedParts[0]!.codeUnits));
          }
        },
      );
    }).then((_) {
      completer.complete();
    });

    _writeInChunks(data, chunkSize, controller);

    return completer.future;
  }

  Future<void> testCompletePartAfterCancel(List<int> data, int parts,
      [int chunkSize = -1]) {
    final completer = Completer<void>();
    final controller = StreamController<List<int>>(sync: true);
    final stream = controller.stream.transform(
        MimeMultipartTransformer(boundary, headerSizeLimit: headerSizeLimit));
    late StreamSubscription<void> subscription;
    var i = 0;
    final futures = <Future<void>>[];
    subscription = stream.listen((multipart) {
      final partIndex = i;

      if (partIndex >= parts) {
        throw StateError('Expected no more parts, but got one.');
      }

      if (expectedHeaders != null) {
        expect(multipart.headers, equals(expectedHeaders[partIndex]));
      }
      futures.add(
          multipart.fold<List<int>>([], (b, d) => b..addAll(d)).then((data) {
        if (expectedParts != null && expectedParts[partIndex] != null) {
          expect(data, equals(expectedParts[partIndex]!.codeUnits));
        }
      }));

      if (partIndex == (parts - 1)) {
        subscription.cancel();
        Future.wait(futures).then(completer.complete);
      }
      i++;
    });

    _writeInChunks(data, chunkSize, controller);

    return completer.future;
  }

  // Test parsing the data three times delivering the data in
  // different chunks.
  final data = message.codeUnits;
  test('test', () {
    expect(
        Future.wait([
          testWrite(data),
          testWrite(data, 10),
          testWrite(data, 2),
          testWrite(data, 1),
        ]),
        completes);
  });

  if (expectedParts != null && expectedParts.isNotEmpty) {
    test('test-first-part-only', () {
      expect(
          Future.wait([
            testFirstPartOnly(data),
            testFirstPartOnly(data, 10),
            testFirstPartOnly(data, 2),
            testFirstPartOnly(data, 1),
          ]),
          completes);
    });

    test('test-n-parts-only', () {
      var numPartsExpected = expectedParts.length - 1;
      if (numPartsExpected == 0) numPartsExpected = 1;

      expect(
          Future.wait([
            testCompletePartAfterCancel(data, numPartsExpected),
            testCompletePartAfterCancel(data, numPartsExpected, 10),
            testCompletePartAfterCancel(data, numPartsExpected, 2),
            testCompletePartAfterCancel(data, numPartsExpected, 1),
          ]),
          completes);
    });
  }
}

void _testParse(String message, String boundary,
    [List<Map<String, String>>? expectedHeaders,
    List<String?>? expectedParts,
    bool expectError = false,
    int? headerSizeLimit]) {
  _runParseTest(message, boundary, TestMode.immediateListen, expectedHeaders,
      expectedParts, expectError, headerSizeLimit);
  _runParseTest(message, boundary, TestMode.delayListen, expectedHeaders,
      expectedParts, expectError, headerSizeLimit);
  _runParseTest(message, boundary, TestMode.pauseResume, expectedHeaders,
      expectedParts, expectError, headerSizeLimit);
}

void _testParseValid() {
  // Empty message from Chrome form post.
  var message = '------WebKitFormBoundaryU3FBruSkJKG0Yor1--\r\n';
  _testParse(message, '----WebKitFormBoundaryU3FBruSkJKG0Yor1', [], []);

  // Sample from Wikipedia.
  message = '''
This is a message with multiple parts in MIME format.\r
--frontier\r
Content-Type: text/plain\r
\r
This is the body of the message.\r
--frontier\r
Content-Type: application/octet-stream\r
Content-Transfer-Encoding: base64\r
\r
PGh0bWw+CiAgPGhlYWQ+CiAgPC9oZWFkPgogIDxib2R5PgogICAgPHA+VGhpcyBpcyB0aGUg
Ym9keSBvZiB0aGUgbWVzc2FnZS48L3A+CiAgPC9ib2R5Pgo8L2h0bWw+Cg=\r
--frontier--\r\n''';
  var headers1 = <String, String>{'content-type': 'text/plain'};
  var headers2 = <String, String>{
    'content-type': 'application/octet-stream',
    'content-transfer-encoding': 'base64'
  };
  var body1 = 'This is the body of the message.';
  var body2 = '''
PGh0bWw+CiAgPGhlYWQ+CiAgPC9oZWFkPgogIDxib2R5PgogICAgPHA+VGhpcyBpcyB0aGUg
Ym9keSBvZiB0aGUgbWVzc2FnZS48L3A+CiAgPC9ib2R5Pgo8L2h0bWw+Cg=''';
  _testParse(message, 'frontier', [headers1, headers2], [body1, body2]);

  // Sample from HTML 4.01 Specification.
  message = '''
\r\n--AaB03x\r
Content-Disposition: form-data; name="submit-name"\r
\r
Larry\r
--AaB03x\r
Content-Disposition: form-data; name="files"; filename="file1.txt"\r
Content-Type: text/plain\r
\r
... contents of file1.txt ...\r
--AaB03x--\r\n''';
  headers1 = <String, String>{
    'content-disposition': 'form-data; name="submit-name"'
  };
  headers2 = <String, String>{
    'content-type': 'text/plain',
    'content-disposition': 'form-data; name="files"; filename="file1.txt"'
  };
  body1 = 'Larry';
  body2 = '... contents of file1.txt ...';
  _testParse(message, 'AaB03x', [headers1, headers2], [body1, body2]);

  // Longer form from submitting the following from Chrome.
  //
  // <html>
  // <body>
  // <FORM action="http://127.0.0.1:1234/"
  //     enctype="multipart/form-data"
  //     method='post'>
  //  <P>
  //  Text: <INPUT type='text' name='text_input'>
  //  Password: <INPUT type='password' name='password_input'>
  //  Checkbox: <INPUT type='checkbox' name='checkbox_input'>
  //  Radio: <INPUT type='radio' name='radio_input'>
  //  Send <INPUT type='submit'>
  //  </P>
  // </FORM>
  // </body>
  // </html>

  message = '''
\r\n------WebKitFormBoundaryQ3cgYAmGRF8yOeYB\r
Content-Disposition: form-data; name="text_input"\r
\r
text\r
------WebKitFormBoundaryQ3cgYAmGRF8yOeYB\r
Content-Disposition: form-data; name="password_input"\r
\r
password\r
------WebKitFormBoundaryQ3cgYAmGRF8yOeYB\r
Content-Disposition: form-data; name="checkbox_input"\r
\r
on\r
------WebKitFormBoundaryQ3cgYAmGRF8yOeYB\r
Content-Disposition: form-data; name="radio_input"\r
\r
on\r
------WebKitFormBoundaryQ3cgYAmGRF8yOeYB--\r\n''';
  headers1 = <String, String>{
    'content-disposition': 'form-data; name="text_input"'
  };
  headers2 = <String, String>{
    'content-disposition': 'form-data; name="password_input"'
  };
  final headers3 = <String, String>{
    'content-disposition': 'form-data; name="checkbox_input"'
  };
  final headers4 = <String, String>{
    'content-disposition': 'form-data; name="radio_input"'
  };
  body1 = 'text';
  body2 = 'password';
  const body3 = 'on';
  const body4 = 'on';
  _testParse(message, '----WebKitFormBoundaryQ3cgYAmGRF8yOeYB',
      [headers1, headers2, headers3, headers4], [body1, body2, body3, body4]);

  // Same form from Firefox.
  message = '''
\r\n-----------------------------52284550912143824192005403738\r
Content-Disposition: form-data; name="text_input"\r
\r
text\r
-----------------------------52284550912143824192005403738\r
Content-Disposition: form-data; name="password_input"\r
\r
password\r
-----------------------------52284550912143824192005403738\r
Content-Disposition: form-data; name="checkbox_input"\r
\r
on\r
-----------------------------52284550912143824192005403738\r
Content-Disposition: form-data; name="radio_input"\r
\r
on\r
-----------------------------52284550912143824192005403738--\r\n''';
  _testParse(
      message,
      '---------------------------52284550912143824192005403738',
      [headers1, headers2, headers3, headers4],
      [body1, body2, body3, body4]);

  // And Internet Explorer
  message = '''
\r\n-----------------------------7dc8f38c60326\r
Content-Disposition: form-data; name="text_input"\r
\r
text\r
-----------------------------7dc8f38c60326\r
Content-Disposition: form-data; name="password_input"\r
\r
password\r
-----------------------------7dc8f38c60326\r
Content-Disposition: form-data; name="checkbox_input"\r
\r
on\r
-----------------------------7dc8f38c60326\r
Content-Disposition: form-data; name="radio_input"\r
\r
on\r
-----------------------------7dc8f38c60326--\r\n''';
  _testParse(message, '---------------------------7dc8f38c60326',
      [headers1, headers2, headers3, headers4], [body1, body2, body3, body4]);

  // Test boundary prefix inside prefix and content.
  message = '''
-\r
--\r
--b\r
--bo\r
--bou\r
--boun\r
--bound\r
--bounda\r
--boundar\r
--boundary\r
Content-Type: text/plain\r
\r
-\r
--\r
--b\r
--bo\r
--bou\r
--boun\r
--bound\r\r
--bounda\r\r\r
--boundar\r\r\r\r
--boundary\r
Content-Type: text/plain\r
\r
--boundar\r
--bounda\r
--bound\r
--boun\r
--bou\r
--bo\r
--b\r\r\r\r
--\r\r\r
-\r\r
--boundary--\r\n''';
  final headers = <String, String>{'content-type': 'text/plain'};
  body1 = '''
-\r
--\r
--b\r
--bo\r
--bou\r
--boun\r
--bound\r\r
--bounda\r\r\r
--boundar\r\r\r''';
  body2 = '''
--boundar\r
--bounda\r
--bound\r
--boun\r
--bou\r
--bo\r
--b\r\r\r\r
--\r\r\r
-\r''';
  _testParse(message, 'boundary', [headers, headers], [body1, body2]);

  // Without initial CRLF.
  message = '''
--xxx\r
\r
\r
Body 1\r
--xxx\r
\r
\r
Body2\r
--xxx--\r\n''';
  _testParse(message, 'xxx', null, ['\r\nBody 1', '\r\nBody2']);

  // With trailing epilogue bytes after the close-delimiter.
  message = '''
--xxx\r
Content-Type: text/plain\r
\r
Body 1\r
--xxx--\r
Trailing epilogue line 1\r
Trailing epilogue line 2\r\n''';
  _testParse(
    message,
    'xxx',
    [
      {'content-type': 'text/plain'},
    ],
    ['Body 1'],
  );

  // Empty multipart message with trailing epilogue bytes.
  message = '--xxx--\r\nTrailing epilogue\r\n';
  _testParse(message, 'xxx', [], []);

  // No CRLF after the close-delimiter. The CRLF and epilogue after it are
  // optional, so the message can end right there.
  message = '--xxx\r\n\r\nBody 1\r\n--xxx--';
  _testParse(message, 'xxx', null, ['Body 1']);

  // Transport padding after the close-delimiter, then end of input.
  message = '--xxx\r\n\r\nBody 1\r\n--xxx-- \t';
  _testParse(message, 'xxx', null, ['Body 1']);

  // Empty multipart message ending at the close-delimiter.
  message = '--xxx--';
  _testParse(message, 'xxx', [], []);
}

void _testParseInvalid() {
  // Missing end boundary.
  const message = '''
\r
--xxx\r
\r
\r
Body 1\r
--xxx\r
\r
\r
Body2\r
--xxx\r\n''';
  _testParse(message, 'xxx', null, [null, null], true);

  group('mid-stream parse errors and invalid UTF-8 headers', () {
    test('invalid header field routes MimeMultipartException to stream',
        () async {
      await expectStreamMultipartError(
        ascii.encode('--bnd\r\ninvalid header\r\n\r\n\r\n--bnd--\r\n'),
      );
      for (final invalidHeader in [
        ':: value',
        '@: value',
        ' : value',
        '\x02Fold: value',
        '\x7f: value',
        'x\x7f: value',
        'x-ok: 1\r\n:foo: empty-second',
        'x-ok: 1\r\n\x00bad: 2',
      ]) {
        final message = '--bnd\r\n$invalidHeader\r\n\r\n\r\n--bnd--\r\n';
        await expectStreamMultipartError(ascii.encode(message));
      }
      await expectStreamMultipartError([
        ...ascii.encode('--bnd\r\n'),
        0xFF,
        ...ascii.encode(': value\r\n\r\nbody\r\n--bnd--\r\n'),
      ]);
    });

    test('malformed boundary and CRLF route MimeMultipartException to stream',
        () async {
      // The X marks the spot of the error.
      for (final input in [
        '--bndX\r\n', // Only whitespace, `-`, or `\r` may follow `--bnd`.
        '--bnd\rX', // Must have `\n` after boundary `\r`.
        '--bnd\r\nheader: value\rX\r\n\r\n', // Must have `\n` after header `\r`.
        '--bnd\r\nheader: value\r\n\rX', // Must have `\n` after header-ending `\r`.
        '--bnd-X\r\n', // First `-` after `--bnd` must be followed by `-`.
        '--bnd--X\r\n', // Only whitespace or `\r` may follow `--bnd--`.
        '--bnd--\rX', // Must have `\n` after closing boundary `\r`.
      ]) {
        await expectStreamMultipartError(ascii.encode(input));
      }
    });

    test('non-UTF-8 bytes in header value route MimeMultipartException',
        () async {
      await expectStreamMultipartError([
        ...ascii.encode('--bnd\r\ncontent-disposition: '),
        0xFF,
        ...ascii.encode('\r\n\r\nbody\r\n--bnd--\r\n'),
      ]);
      await expectStreamMultipartError([
        ...ascii.encode('--bnd\r\ncontent-disposition: ok\r\n '),
        0xFF,
        ...ascii.encode('\r\n\r\nbody\r\n--bnd--\r\n'),
      ]);
    });

    test(
        'mid-part EOF propagates MimeMultipartException to part and outer '
        'streams', () async {
      final truncated = ascii.encode('--bnd\r\na: 1\r\n\r\nhel');
      await expectStreamMultipartError(truncated);

      for (final chunks in [
        [truncated],
        [
          for (final b in truncated) [b]
        ],
      ]) {
        Object? zoneError;
        await runZonedGuarded(() async {
          late Future<void> partExpectation;
          final stream = Stream<List<int>>.fromIterable(chunks)
              .transform(MimeMultipartTransformer('bnd'));

          await expectLater(
            stream,
            emitsInOrder([
              predicate<MimeMultipart>((part) {
                expect(part.headers, {'a': '1'});
                partExpectation = expectLater(
                  part.transform(ascii.decoder),
                  emitsInOrder([
                    if (chunks.length == 1) 'hel' else ...['', 'h', 'e', 'l'],
                    emitsError(isA<MimeMultipartException>()),
                    emitsDone,
                  ]),
                );
                return true;
              }),
              emitsError(isA<MimeMultipartException>()),
              emitsDone,
            ]),
          );
          await partExpectation;
        }, (error, _) {
          zoneError = error;
        });
        expect(zoneError, isNull);
      }
    });

    test(
        'mid-part source error propagates to active part and outer streams '
        'without Bad multipart ending', () async {
      // Injects a synthetic `StateError('upstream error')` into the input byte
      // stream to verify that non-parser upstream errors are forwarded as-is to
      // both the active `MimeMultipart` stream and the outer stream.
      for (final closeSource in [false, true]) {
        Object? zoneError;
        await runZonedGuarded(() async {
          final source = StreamController<List<int>>();
          addTearDown(source.close);
          late Future<void> partExpectation;

          final outerExpectation = expectLater(
            source.stream.transform(MimeMultipartTransformer('bnd')),
            emitsInOrder([
              predicate<MimeMultipart>((part) {
                expect(part.headers, {'a': '1'});
                partExpectation = expectLater(
                  part.transform(ascii.decoder),
                  emitsInOrder([
                    'hel',
                    emitsError(
                      isA<StateError>().having(
                        (e) => e.message,
                        'message',
                        'upstream error',
                      ),
                    ),
                    emitsDone,
                  ]),
                );
                return true;
              }),
              emitsError(
                isA<StateError>().having(
                  (e) => e.message,
                  'message',
                  'upstream error',
                ),
              ),
              emitsDone,
            ]),
          );

          source.add(ascii.encode('--bnd\r\na: 1\r\n\r\nhel'));
          // Wait for microtasks so `outerExpectation`'s `StreamQueue` receives
          // the `MimeMultipart` event, subscribes to `part`, and consumes
          // `'hel'` before the mid-part source error is injected.
          await Future<void>.delayed(Duration.zero);
          source.addError(StateError('upstream error'));
          if (closeSource) {
            await source.close();
          }

          await outerExpectation;
          await partExpectation;
        }, (error, _) {
          zoneError = error;
        });
        expect(zoneError, isNull);
      }
    });
  });

  group('overlong headers', () {
    const defaultLimit = 64 * 1024;

    String message(String headers,
        {int earlierParts = 0,
        String earlierHeaders = '',
        bool valid = false,
        int limit = defaultLimit}) {
      final size = utf8.encode(headers).length;
      if ((size <= limit) != valid) {
        throw TestFailure(
            'Inconsistent header, size: $size, limit: $limit, valid: $valid');
      }
      final buffer = StringBuffer();
      while (earlierParts-- > 0) {
        buffer.write('--bnd\r\n');
        buffer.write(earlierHeaders);
        buffer.write('\r\n');
        buffer.write('earlier\r\n');
      }
      buffer.write('--bnd\r\n');
      buffer.write(headers);
      buffer.write('\r\n');
      buffer.write('content\r\n');
      buffer.write('--bnd--\r\n');
      return buffer.toString();
    }

    final xs = 'x' * 52;

    final headerLines = <String>[];
    // Creates a header of `lines` entries, each 64 characters long.
    String makeHeader(int lines) {
      assert(lines < 100000);
      for (var i = headerLines.length; i < lines; i++) {
        headerLines.add('key${"$i".padLeft(5, '0')}: $xs\r\n');
      }
      return headerLines.getRange(0, lines).join();
    }

    group('total size', () {
      // Header with total size > 64 * 1024.
      //
      // Each line is 64 bytes. ('key' + 5 digits + ': ' + 52 xs + '\r\n').
      // long header.
      group('valid', () {
        final validHeader = makeHeader(1024);
        _testParse(message(validHeader, valid: true), 'bnd');
      });
      group('invalid', () {
        final longHeader = makeHeader(1025);
        _testParse(message(longHeader), 'bnd', null, null, true);
      });
    });
    group('single large key', () {
      group('valid', () {
        _testParse(message('${'x' * 65531}: 0\r\n', valid: true), 'bnd');
      });
      group('invalid', () {
        _testParse(message('${'x' * 65537}: 0\r\n'), 'bnd', null, null, true);
      });
    });

    group('single large value', () {
      group('valid', () {
        _testParse(message('x: ${'x' * 65531}\r\n', valid: true), 'bnd');
      });
      group('invalid', () {
        _testParse(message('x: ${'x' * 65537}\r\n'), 'bnd', null, null, true);
      });
    });
    group('header whitespace after colon', () {
      group('valid', () {
        _testParse(message('x:${' ' * 65531}0\r\n', valid: true), 'bnd');
      });
      group('invalid', () {
        _testParse(message('x:${' ' * 65537}0\r\n'), 'bnd', null, null, true);
      });
    });
    group('with newline and whitespace colon value', () {
      group('valid', () {
        _testParse(
            message('x:${'  \r\n' * 16382} 012\r\n', valid: true), 'bnd');
      });
      group('invalid', () {
        _testParse(
            message('x:${'  \r\n' * 16384} 0\r\n'), 'bnd', null, null, true);
      });
    });
    group('header whitespace after value', () {
      group('valid', () {
        _testParse(message('x:0${' ' * 65531}\r\n', valid: true), 'bnd');
      });
      group('invalid', () {
        _testParse(message('x:0${' ' * 65537}\r\n'), 'bnd', null, null, true);
      });
    });
    group('with low limit', () {
      const lowLimit = 64 * 64;
      group('valid', () {
        final validHeader = makeHeader(64);
        _testParse(message(validHeader, valid: true, limit: lowLimit), 'bnd',
            null, null, false, 64 * 64);
      });
      group('invalid', () {
        final longHeader = makeHeader(65);
        _testParse(message(longHeader, limit: lowLimit), 'bnd', null, null,
            true, 64 * 64);
      });
    });
    group('multiple parts', () {
      const lowLimit = 64 * 64;
      final maxHeader = [
        for (var i = 0; i < 64; i++) 'key${"$i".padLeft(5, '0')}: $xs\r\n'
      ].join();
      group('valid', () {
        // Combined headers across parts exceed the per-part limit.
        _testParse(
          message(maxHeader,
              earlierParts: 2,
              earlierHeaders: maxHeader,
              valid: true,
              limit: lowLimit),
          'bnd',
          null,
          null,
          false,
          lowLimit,
        );
      });
      group('invalid', () {
        // First part is within the limit, second part exceeds it.
        final longHeader = makeHeader(65);
        _testParse(
          message(longHeader,
              earlierParts: 1, earlierHeaders: maxHeader, limit: lowLimit),
          'bnd',
          null,
          null,
          true,
          lowLimit,
        );
      });
    });
    group('with high limit', () {
      // Checks that raising the limit _above_ the default also works.
      // (Other tests reduce the limit for ease of testing.)
      const highLimit = defaultLimit + 1024;
      group('valid', () {
        final validHeader = makeHeader(1040);
        _testParse(message(validHeader, valid: true, limit: highLimit), 'bnd',
            null, null, false, highLimit);
      });
      group('invalid', () {
        final longHeader = makeHeader(1041);
        _testParse(message(longHeader, limit: highLimit), 'bnd', null, null,
            true, highLimit);
      });
    });
    group('with zero limit', () {
      group('valid', () {
        _testParse(
            message('', valid: true, limit: 0), 'bnd', null, null, false, 0);
      });
      group('invalid', () {
        _testParse(message('a: 1\r\n', limit: 0), 'bnd', null, null, true, 0);
      });
    });
    test('negative limit throws RangeError', () {
      expect(
        () => MimeMultipartTransformer('bnd', headerSizeLimit: -1),
        throwsRangeError,
      );
    });
  });
}

Future<void> expectStreamMultipartError(List<int> bytes,
    {int? headerSizeLimit}) async {
  for (final chunks in [
    [bytes],
    [
      for (final b in bytes) [b]
    ],
  ]) {
    Object? zoneError;
    await runZonedGuarded(() async {
      final out = Stream<List<int>>.fromIterable(chunks).transform(
        MimeMultipartTransformer('bnd', headerSizeLimit: headerSizeLimit),
      );
      await expectLater(
        out.toList(),
        throwsA(isA<MimeMultipartException>()),
      );
    }, (error, _) {
      zoneError = error;
    });
    await Future<void>.delayed(Duration.zero);
    expect(zoneError, isNull);
  }
}

void main() {
  _testParseValid();
  _testParseInvalid();
}
