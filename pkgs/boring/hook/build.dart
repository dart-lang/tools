// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:io';

import 'package:boring/src/hook_helpers/build_options.dart'
    show BuildModeEnum, BuildOptions;
import 'package:boring/src/hook_helpers/cmake.dart'
    show
        CmakeBuildException,
        buildBoringSslWithCmake,
        findAndroidNdk,
        formatAppleVersion;
import 'package:boring/src/hook_helpers/fetch.dart' show fetchPrebuiltLibrary;
import 'package:boring/src/hook_helpers/targets.dart' show libraryFileName;
import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

const _assetName = 'boring.dart';

Future<void> main(List<String> args) async {
  await build(args, (input, output) async {
    if (!input.config.buildCodeAssets) {
      stdout.writeln(
        'boring: skipping native asset build (code assets not requested).',
      );
      return;
    }

    final buildOptions = BuildOptions.fromDefines(input.userDefines);
    stdout.writeln('boring: build options: $buildOptions');

    // When linking is enabled (`dart build`, and Flutter's profile and release
    // builds), hook/link.dart links a dynamic library with only the functions
    // the application uses from the static library.
    final static = input.config.linkingEnabled;

    switch (buildOptions.buildMode) {
      case BuildModeEnum.fetch:
        final library = await fetchPrebuiltLibrary(input, static: static);
        _addLibrary(input, output, library, static: static);
      case BuildModeEnum.checkout:
        await _buildLocalCMake(input, output, static: static);
      case BuildModeEnum.local:
        await _useLocalBinary(input, output, buildOptions.localPath);
    }
    // The hooks runner reruns the hook when any of its Dart sources change,
    // including hashes.dart, so only non-Dart inputs are listed.
    output.dependencies.add(input.packageRoot.resolve('pubspec.yaml'));
  });
}

/// Adds [library] as the `package:boring/boring.dart` code asset.
///
/// A [static] library is sent to hook/link.dart, which links it into the
/// dynamic library that is bundled.
void _addLibrary(
  BuildInput input,
  BuildOutputBuilder output,
  Uri library, {
  required bool static,
}) {
  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: _assetName,
      linkMode: static ? StaticLinking() : DynamicLoadingBundled(),
      file: library,
    ),
    routing: static ? ToLinkHook(input.packageName) : const ToAppBundle(),
  );
}

/// Bundles the dynamic library at [localPath] as is, even when linking is
/// enabled.
Future<void> _useLocalBinary(
  BuildInput input,
  BuildOutputBuilder output,
  Uri? localPath,
) async {
  if (localPath == null) {
    throw BuildError(
      message:
          'buildMode is set to `local`, but `localPath` was not specified '
          'under `hooks.user_defines.boring`.',
    );
  }
  final file = File.fromUri(localPath);
  if (!file.existsSync()) {
    throw BuildError(
      message:
          'Specified local binary does not exist at ${localPath.toFilePath()}',
    );
  }
  final dylibFileName = input.config.code.targetOS.dylibFileName('bssl_dart');
  final destFile = File.fromUri(input.outputDirectory.resolve(dylibFileName));
  await file.copy(destFile.path);

  _addLibrary(input, output, destFile.uri, static: false);
  output.dependencies.add(localPath);
}

Future<void> _buildLocalCMake(
  BuildInput input,
  BuildOutputBuilder output, {
  required bool static,
}) async {
  final packageRoot = input.packageRoot;
  final buildDir = input.outputDirectory.resolve('cmake-build/');
  final installDir = input.outputDirectory.resolve('install/');
  final sourceDir = packageRoot.resolve('src/');
  final code = input.config.code;
  final targetOS = code.targetOS;
  final targetArch = code.targetArchitecture;
  final iosSdk = targetOS == OS.iOS ? code.iOS.targetSdk : null;
  stdout.writeln(
    'boring: building native asset with CMake for $targetOS-$targetArch.',
  );

  // Installs both the dynamic and the static library, see src/CMakeLists.txt.
  try {
    final androidNdk = targetOS == OS.android
        ? findAndroidNdk(compiler: code.cCompiler?.compiler)
        : null;
    await buildBoringSslWithCmake(
      sourceDir: sourceDir,
      buildDir: buildDir,
      installDir: installDir,
      targetOS: targetOS,
      targetArch: targetArch,
      iosSdk: iosSdk,
      macOSDeploymentTarget: targetOS == OS.macOS
          ? formatAppleVersion(code.macOS.deploymentVersion)
          : null,
      iOSDeploymentTargetValue: targetOS == OS.iOS
          ? formatAppleVersion(code.iOS.deploymentVersion)
          : null,
      androidTargetNdkApi: targetOS == OS.android
          ? code.android.targetNdkApi
          : null,
      androidNdk: androidNdk,
    );
  } on CmakeBuildException catch (e) {
    throw BuildError(message: e.message);
  }

  final fileName = libraryFileName(targetOS, static: static);
  final library = installDir.resolve(fileName);
  if (!File.fromUri(library).existsSync()) {
    throw BuildError(
      message:
          'Failed to locate the built $fileName in '
          '${installDir.toFilePath()}',
    );
  }
  _addLibrary(input, output, library, static: static);

  output.dependencies.addAll(_buildDependencies(packageRoot));
}

final _buildDependencyExtensions = {
  '.S',
  '.asm',
  '.c',
  '.cc',
  '.cmake',
  '.cpp',
  '.h',
  '.s',
  'CMakeLists.txt',
};

Iterable<Uri> _buildDependencies(Uri packageRoot) sync* {
  yield* _filesForBuild(Directory.fromUri(packageRoot.resolve('src/')));
  yield* _filesForBuild(
    Directory.fromUri(packageRoot.resolve('third_party/boringssl/')),
  );
}

Iterable<Uri> _filesForBuild(Directory root) sync* {
  if (!root.existsSync()) {
    return;
  }

  for (final entity in root.listSync(recursive: true, followLinks: false)) {
    if (entity is! File) {
      continue;
    }
    if (!_buildDependencyExtensions.any(entity.uri.path.endsWith)) {
      continue;
    }
    yield entity.uri;
  }
}
