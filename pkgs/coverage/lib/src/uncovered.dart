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
/// The VM never saw these files, so it's not known which of their lines can be
/// executed. Every line is reported as uncovered, so that the whole file counts
/// against the coverage percentage. A `coverage:ignore-file` comment leaves a
/// file out when [checkIgnoredLines] is true.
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
      final ignored = checkIgnoredLines
          ? getIgnoredLines(path, lines)
          : <List<int>>[];
      // Null means that the whole file is ignored.
      if (ignored == null) continue;

      final lineHits = {
        for (var line = 1; line <= lines.length; line++)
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

/// Whether [path] belongs to one of [packages], going by the name in the
/// closest `pubspec.yaml` above it.
bool isInPackages(String path, Set<String> packages) {
  var directory = p.dirname(p.absolute(path));
  while (true) {
    final name = _packageNames.putIfAbsent(directory, () {
      final pubspec = File(getPubspecPath(directory));
      if (!pubspec.existsSync()) return null;
      return _packageName.firstMatch(pubspec.readAsStringSync())?[1] ?? '';
    });
    if (name != null) return packages.contains(name);
    final parent = p.dirname(directory);
    if (parent == directory) return false;
    directory = parent;
  }
}

final _packageNames = <String, String?>{};
final _packageName = RegExp(r'^name:\s*(\w+)', multiLine: true);
