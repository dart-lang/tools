// Copyright (c) 2017, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:math';

import 'package:io/ansi.dart';

/// Prints a sample of all of the `AnsiCode` values.
void main(List<String> args) {
  final forScript = args.contains('--for-script');

  if (!ansiOutputEnabled) {
    print('`ansiOutputEnabled` is `false`.');
    print("Don't expect pretty output.");
  }
  _preview('Foreground', foregroundColors, forScript);
  _preview('Background', backgroundColors, forScript);
  _preview('Styles', styles, forScript);
  _preview(
    'RGB',
    [
      AnsiCode.rgb(255, 0, 0),
      AnsiCode.rgb(0, 255, 0),
      AnsiCode.rgb(0, 0, 255),
    ],
    forScript,
  );
  _gradient('** Gradient Text Sample **', forScript);
}

void _gradient(String text, bool forScript) {
  final length = text.length;
  if (length == 0) return;
  print('');
  final buffer = StringBuffer();
  for (var i = 0; i < length; i++) {
    final ratio = length > 1 ? i / (length - 1) : 0.0;
    int r, g, b;
    if (ratio < .5) {
      r = ((1 - (ratio * 2)) * 255).round();
      g = (ratio * 2 * 255).round();
      b = 0;
    } else {
      r = 0;
      g = ((1 - ((ratio - .5) * 2)) * 255).round();
      b = (((ratio - .5) * 2) * 255).round();
    }
    buffer.write(AnsiCode.rgb(r, g, b).wrap(text[i], forScript: forScript));
  }
  print(buffer.toString());
}

void _preview(String name, List<AnsiCode> values, bool forScript) {
  print('');
  final longest = values.map((ac) => ac.name.length).reduce(max);

  print(wrapWith('** $name **', [styleBold, styleUnderlined]));
  for (var code in values) {
    final codeStr = code.code >= 0 ? code.code.toString().padLeft(3) : '   ';
    final header = '${code.name.padRight(longest)} $codeStr';

    print("$header: ${code.wrap('Sample', forScript: forScript)}");
  }
}
