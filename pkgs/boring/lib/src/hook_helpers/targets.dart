// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'package:code_assets/code_assets.dart';

/// The targets that `.github/workflows/boring_binaries.yaml` builds the
/// prebuilt libraries for.
///
/// Other targets require `buildMode: checkout` to compile BoringSSL from
/// source. Keep in sync with the matrix of the `precompile` job.
const prebuiltTargets = <(OS, Architecture, IOSSdk?)>[
  (OS.android, Architecture.arm, null),
  (OS.android, Architecture.arm64, null),
  (OS.android, Architecture.x64, null),
  (OS.iOS, Architecture.arm64, IOSSdk.iPhoneOS),
  (OS.iOS, Architecture.arm64, IOSSdk.iPhoneSimulator),
  (OS.iOS, Architecture.x64, IOSSdk.iPhoneSimulator),
  (OS.linux, Architecture.arm64, null),
  (OS.linux, Architecture.x64, null),
  (OS.macOS, Architecture.arm64, null),
  (OS.macOS, Architecture.x64, null),
  (OS.windows, Architecture.x64, null),
];

/// The URL of the release asset [assetName] of the GitHub release [tag] of
/// [repository] (`owner/name`).
///
/// hashes.dart has the repository and the tag of the pinned release.
Uri releaseAssetUrl({
  required String repository,
  required String tag,
  required String assetName,
}) {
  final repoSegments = repository.split('/');
  if (repoSegments.length != 2 || repoSegments.any(_isInvalidPathSegment)) {
    throw ArgumentError.value(
      repository,
      'repository',
      'Expected `owner/name`',
    );
  }
  if (_isInvalidPathSegment(tag)) {
    throw ArgumentError.value(tag, 'tag', 'Must be a valid path segment');
  }
  if (_isInvalidPathSegment(assetName)) {
    throw ArgumentError.value(
      assetName,
      'assetName',
      'Must be a valid path segment',
    );
  }
  return Uri(
    scheme: 'https',
    host: 'github.com',
    pathSegments: [
      ...repoSegments,
      'releases',
      'download',
      tag,
      assetName,
    ],
  );
}

bool _isInvalidPathSegment(String segment) =>
    segment.isEmpty || segment == '.' || segment == '..';

/// Formats a canonical target identifier, including [iosSdk] when targeting iOS
/// so device (`iphoneos`) and simulator (`iphonesimulator`) binaries do not
/// collide on `ios-arm64`.
String targetTripleFor(OS os, Architecture arch, {IOSSdk? iosSdk}) {
  if (os == OS.iOS && iosSdk != null) {
    return '${os.name}-${arch.name}-${iosSdk.type}';
  }
  return '${os.name}-${arch.name}';
}

/// The file name of the library built by `src/CMakeLists.txt` for [os].
///
/// The static library is linked into a dynamic library by `hook/link.dart`,
/// and the dynamic library is bundled as is when linking is disabled.
String libraryFileName(OS os, {required bool static}) => static
    ? os.staticlibFileName('bssl_dart_static')
    : os.dylibFileName('bssl_dart');

/// The name of the GitHub release asset with the prebuilt library for [os] and
/// [arch].
String releaseAssetName(
  OS os,
  Architecture arch, {
  IOSSdk? iosSdk,
  required bool static,
}) =>
    'boring-${targetTripleFor(os, arch, iosSdk: iosSdk)}-'
    '${libraryFileName(os, static: static)}';
