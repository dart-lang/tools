// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:io';

import 'package:path/path.dart' as p;

import 'hitmap.dart';
import 'resolver.dart';
import 'util.dart';

/// The default glob for the `--include-uncovered` command line options.
const defaultIncludeUncovered = '**/lib/src/**';

/// Returns a [HitMap] with zero hits for every Dart file that [include]
/// accepts but that has no entry in [hitmap], keyed by absolute path.
///
/// The files are searched for in [reportOn], or else in the resolver's package
/// directory. Hidden directories are skipped, as are nested packages that are
/// not part of a workspace, such as example apps.
///
/// The VM never saw these files, so their executable lines are approximated as
/// every line that isn't blank, a comment, a directive or only punctuation.
///
/// Files with nothing to execute, such as interfaces, constants and exports,
/// are left out. The VM has no coverage data for them, even once loaded.
Map<String, HitMap> findUncoveredFiles(
  Map<String, HitMap> hitmap,
  Resolver resolver, {
  required bool Function(String path) include,
  List<String>? reportOn,
  bool checkIgnoredLines = false,
}) {
  final loaded = {
    for (final key in hitmap.keys)
      if (resolver.resolve(key) case final source?) p.canonicalize(source),
  };

  final result = <String, HitMap>{};
  final roots = reportOn ?? [resolver.packagePath ?? '.'];
  for (final root in roots) {
    for (final path in _dartFiles(_realPath(resolver, root))) {
      if (loaded.contains(p.canonicalize(path)) || !include(path)) continue;

      final lines = File(path).readAsLinesSync();
      final code = _stripStringsAndComments(lines);
      if (!_executableCode.hasMatch(code)) continue;
      final ignored = checkIgnoredLines
          ? getIgnoredLines(path, lines)
          : <List<int>>[];
      // Null means that the whole file is ignored.
      if (ignored == null) continue;

      final lineHits = {
        for (final line in _codeLines(code))
          if (!ignored.any((r) => line >= r.first && line <= r.last)) line: 0,
      };
      if (lineHits.isNotEmpty) result[path] = HitMap(lineHits);
    }
  }
  return result;
}

/// Loaded files have their symlinks resolved, so the search root needs the same
/// treatment for the two to be comparable.
String _realPath(Resolver resolver, String path) {
  final absolute = p.normalize(p.absolute(path));
  return resolver.resolveSymbolicLinks(absolute) ?? absolute;
}

Iterable<String> _dartFiles(String root) sync* {
  if (FileSystemEntity.isFileSync(root)) {
    if (root.endsWith('.dart')) yield root;
    return;
  }
  final directory = Directory(root);
  if (!directory.existsSync()) return;

  final children = directory.listSync(followLinks: false)
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final child in children) {
    if (p.basename(child.path).startsWith('.')) continue;
    if (child is Directory && _isSeparatePackage(child.path)) continue;
    if (child is Directory || (child is File && child.path.endsWith('.dart'))) {
      yield* _dartFiles(child.path);
    }
  }
}

final _workspaceMember = RegExp(r'^resolution:\s*workspace\b', multiLine: true);

bool _isSeparatePackage(String directory) {
  final pubspec = File(getPubspecPath(directory));
  return pubspec.existsSync() &&
      !_workspaceMember.hasMatch(pubspec.readAsStringSync());
}

/// Strings and comments, matched together so that a `//` or `/*` inside a
/// string is not taken for the start of a comment.
final _stringsAndComments = RegExp(
  [
    r'//[^\n]*',
    r'/\*[\s\S]*?\*/',
    r"r'{3}[\s\S]*?'{3}",
    r'r"{3}[\s\S]*?"{3}',
    r"'{3}(?:\\[\s\S]|[\s\S])*?'{3}",
    r'"{3}(?:\\[\s\S]|[\s\S])*?"{3}',
    r"r'[^'\n]*'",
    r'r"[^"\n]*"',
    r"'(?:\\.|[^'\\\n])*'",
    r'"(?:\\.|[^"\\\n])*"',
  ].join('|'),
);

/// A function body, or a constructor that isn't const.
final _executableCode = RegExp(
  r'=>'
  r'|\)\s*(?:async\*?|sync\*)?\s*\{'
  r'|\bget\s+\w+\s*(?:async\*?|sync\*)?\s*\{'
  r'|^\s*(?:factory\s+)?_?[A-Z]\w*(?:\.\w+)?\([^;]*?\)\s*[;:{]',
  multiLine: true,
);

/// The source in [lines] without comments or string contents. Line numbers are
/// kept.
String _stripStringsAndComments(List<String> lines) =>
    lines.join('\n').replaceAllMapped(_stringsAndComments, (match) {
      final text = match[0]!;
      final replacement = text.startsWith('/') ? ' ' : "''";
      return replacement + '\n' * '\n'.allMatches(text).length;
    });

final _directive = RegExp(
  r"^(?:(?:import|export|part)\s*'"
  r'|part\s+of\b'
  r'|library(?:\s+[\w.]+)?\s*;'
  r'|(?:import|export|library|part)$)',
);
final _punctuation = RegExp(r'^[\[\](){};,]*$');

/// The 1-based numbers of the lines in [code] that look like they run.
Iterable<int> _codeLines(String code) sync* {
  final lines = code.split('\n');
  var inDirective = false;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (inDirective || _directive.hasMatch(line)) {
      inDirective = !line.contains(';');
    } else if (!_punctuation.hasMatch(line)) {
      yield i + 1;
    }
  }
}
