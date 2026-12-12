// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'package:csslib/parser.dart';
import 'package:test/test.dart';

const _tooDeep = 'Nesting exceeded maximum depth of 256';

void main() {
  test('blocks and terms count towards the maximum depth', () {
    // 255 blocks and the term of the declaration are 256 levels.
    final errors = <Message>[];
    parse('${'a{' * 255}b:c${'}' * 255}', errors: errors);
    expect(errors, isEmpty);

    parse('${'a{' * 256}b:c${'}' * 256}', errors: errors);
    expect(errors.map((e) => e.message), contains(_tooDeep));
  });

  test('deeply nested input is reported as an error', () {
    for (final css in [
      '${'a{' * 100000}${'}' * 100000}',
      '${'@media x{' * 100000}${'}' * 100000}',
      'a{b:${'f(' * 100000}1${')' * 100000}}',
      'a{b:${'(' * 100000}',
      '${':not(' * 100000}a${')' * 100000}{}',
    ]) {
      final errors = <Message>[];
      compile(css, errors: errors);
      expect(errors.map((e) => e.message), contains(_tooDeep));
    }

    final nestedNot = '${':not(' * 100000}a${')' * 100000}';
    final errors = <Message>[];
    expect(parseSelectorGroup(nestedNot, errors: errors), isNull);
    expect(errors.map((e) => e.message), contains(_tooDeep));

    errors.clear();
    selector(nestedNot, errors: errors);
    expect(errors.map((e) => e.message), contains(_tooDeep));
  });
}
