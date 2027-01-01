// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'package:hooks/hooks.dart' show BuildError, HookInputUserDefines;

/// How `hook/build.dart` obtains the BoringSSL library, see the README.
enum BuildModeEnum {
  /// Downloads the prebuilt library of the pinned release.
  fetch,

  /// Compiles BoringSSL from the vendored source with CMake.
  checkout,

  /// Bundles the dynamic library at `localPath` as is.
  local,
}

/// The options under `hooks.user_defines.boring` in the pubspec.yaml of the
/// root package.
class BuildOptions {
  final BuildModeEnum buildMode;
  final Uri? localPath;

  BuildOptions({required this.buildMode, this.localPath});

  /// Throws a [BuildError] if `buildMode` is not one of [BuildModeEnum], so a
  /// typo doesn't silently download prebuilt binaries instead of building from
  /// source, or if `localPath` is not a valid local file path.
  factory BuildOptions.fromDefines(HookInputUserDefines defines) =>
      BuildOptions(
        buildMode: parseBuildMode(defines['buildMode']),
        localPath: parseLocalPath(defines),
      );

  /// Parses the `localPath` user-define, returning `null` if it is omitted.
  ///
  /// Throws a [BuildError] if `localPath` is not a non-empty string or does not
  /// resolve to a local `file:` URI.
  static Uri? parseLocalPath(HookInputUserDefines defines) {
    final raw = defines['localPath'];
    if (raw == null) return null;
    if (raw is! String || raw.trim().isEmpty) {
      throw BuildError(
        message:
            'Invalid boring `localPath` ${_describe(raw)} under '
            '`hooks.user_defines.boring` in pubspec.yaml. '
            'Expected a non-empty file path string.',
      );
    }
    final Uri? resolved;
    try {
      resolved = defines.path('localPath');
    } on FormatException catch (e) {
      throw BuildError(
        message:
            'Invalid boring `localPath` ${_describe(raw)} under '
            '`hooks.user_defines.boring` in pubspec.yaml: $e',
      );
    }
    if (resolved == null || resolved.scheme != 'file') {
      throw BuildError(
        message:
            'Invalid boring `localPath` ${_describe(raw)} under '
            '`hooks.user_defines.boring` in pubspec.yaml. '
            'Expected a local file path, not a `${resolved?.scheme}` URI.',
      );
    }
    return resolved;
  }

  /// Parses the `buildMode` user-define [value], defaulting to
  /// [BuildModeEnum.fetch] if it is `null`.
  static BuildModeEnum parseBuildMode(Object? value) {
    if (value == null) return BuildModeEnum.fetch;
    final mode = value is String
        ? BuildModeEnum.values.where((mode) => mode.name == value).firstOrNull
        : null;
    if (mode == null) {
      final valid = BuildModeEnum.values.map((mode) => '`${mode.name}`');
      throw BuildError(
        message:
            'Unknown boring `buildMode` ${_describe(value)} under '
            '`hooks.user_defines.boring` in pubspec.yaml. '
            'Expected one of ${valid.join(', ')}.',
      );
    }
    return mode;
  }

  static String _describe(Object value) =>
      value is String ? "'$value'" : '$value (${value.runtimeType})';

  @override
  String toString() =>
      'BuildOptions(buildMode: ${buildMode.name}, localPath: $localPath)';
}
