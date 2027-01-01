// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:io';

import 'package:glob/glob.dart';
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
/// not in the package config, such as example apps. Files that match one of
/// [ignoreGlobs] are left out, and if [scopeOutput] is not empty, so are files
/// from packages it doesn't name.
///
/// The VM never saw these files, so it's not known which of their lines can be
/// executed. Every line is reported as uncovered, so that the whole file counts
/// against the coverage percentage. A `coverage:ignore-file` comment leaves a
/// file out when [checkIgnoredLines] is true.
///
/// The result is always empty for a [BazelResolver].
Map<String, HitMap> findUncoveredFiles(
  Map<String, HitMap> hitmap,
  Resolver resolver, {
  required bool Function(String path) include,
  List<String>? reportOn,
  Set<Glob>? ignoreGlobs,
  Set<String> scopeOutput = const {},
  bool checkIgnoredLines = false,
}) {
  if (!resolver.supportsUncoveredFiles) return {};

  final loaded = {
    for (final key in hitmap.keys)
      if (resolver.resolve(key) case final source?) p.canonicalize(source),
  };
  final packageNames = resolver.packageNamesByRoot();
  final loader = Loader();

  final result = <String, HitMap>{};
  for (final root in reportOn ?? [resolver.packagePath ?? '.']) {
    // Loaded files have their symlinks resolved, so the search root needs the
    // same treatment for the two to be comparable.
    final realRoot = resolver.realPath(root);
    final files = _dartFiles(
      realRoot,
      _enclosingPackage(realRoot, packageNames),
      packageNames,
      scopeOutput,
    );
    for (final path in files) {
      if (loaded.contains(p.canonicalize(path)) ||
          !include(path) ||
          (ignoreGlobs?.any((g) => g.matches(path)) ?? false)) {
        continue;
      }

      final lines = loader.loadSync(path);
      if (lines == null) continue;
      final ignored = checkIgnoredLines
          ? getIgnoredLines(path, lines)
          : const <List<int>>[];
      // Null means that the whole file is ignored.
      if (ignored == null) continue;

      final lineHits = {
        for (var line = 1; line <= lines.length; line++)
          if (!ignored.ignoredContains(line)) line: 0,
      };
      if (lineHits.isNotEmpty) result[path] = HitMap(lineHits);
    }
  }
  return result;
}

/// The Dart files at or under [path], which belongs to [package].
Iterable<String> _dartFiles(
  String path,
  String? package,
  Map<String, String> packageNames,
  Set<String> scopeOutput,
) sync* {
  final inScope = scopeOutput.isEmpty || scopeOutput.contains(package);
  if (FileSystemEntity.isFileSync(path)) {
    if (inScope && path.endsWith('.dart')) yield path;
    return;
  }
  final directory = Directory(path);
  if (!directory.existsSync()) return;

  final children = directory.listSync(followLinks: false)
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final child in children) {
    if (p.basename(child.path).startsWith('.')) continue;
    if (child is File) {
      if (inScope && child.path.endsWith('.dart')) yield child.path;
    } else if (child is Directory) {
      var childPackage = package;
      if (_isPackageRoot(child.path)) {
        childPackage = packageNames[child.path];
        if (childPackage == null) continue;
      }
      yield* _dartFiles(child.path, childPackage, packageNames, scopeOutput);
    }
  }
}

/// The name of the package that [path] is in, or null if it's not known.
String? _enclosingPackage(String path, Map<String, String> packageNames) {
  var directory = path;
  while (!_isPackageRoot(directory)) {
    final parent = p.dirname(directory);
    if (parent == directory) return null;
    directory = parent;
  }
  return packageNames[directory];
}

bool _isPackageRoot(String directory) =>
    File(getPubspecPath(directory)).existsSync();
