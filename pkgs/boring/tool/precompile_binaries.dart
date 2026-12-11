// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

// coverage:ignore-file

import 'dart:io';

import 'package:args/args.dart';
import 'package:boring/src/hook_helpers/cmake.dart';
import 'package:boring/src/hook_helpers/targets.dart';
import 'package:code_assets/code_assets.dart';

/// Builds the dynamic and the static library for a release.
///
/// hook/build.dart bundles the dynamic library when linking is disabled, and
/// hook/link.dart links the static library into a dynamic library with only
/// the functions an application uses when linking is enabled.
///
/// Builds for the current OS, or cross-compiles for iOS (on macOS, with Xcode)
/// and Android (with the NDK). The `precompile` job of
/// .github/workflows/boring_binaries.yaml builds every target in
/// `prebuiltTargets`.
void main(List<String> args) async {
  final parser = ArgParser()
    ..addOption(
      'target-os',
      abbr: 'o',
      allowed: ['android', 'ios', 'linux', 'macos', 'windows', 'current'],
      defaultsTo: 'current',
      help: 'Target OS to build for.',
    )
    ..addOption(
      'target-arch',
      abbr: 'a',
      allowed: ['x64', 'arm64', 'arm', 'ia32', 'riscv64', 'current'],
      defaultsTo: 'current',
      help: 'Target architecture to build for.',
    )
    ..addOption(
      'ios-sdk',
      abbr: 'i',
      allowed: IOSSdk.values.map((sdk) => sdk.type),
      help: 'The iOS SDK to build against. Required for iOS.',
    )
    ..addOption(
      'android-ndk',
      help:
          'The Android NDK to build with. Defaults to \$ANDROID_NDK_HOME, '
          '\$ANDROID_NDK_LATEST_HOME, \$ANDROID_NDK_ROOT, \$ANDROID_NDK, or '
          'the newest NDK in \$ANDROID_HOME/ndk.',
    )
    ..addOption(
      'out-dir',
      abbr: 'd',
      defaultsTo: 'bin',
      help: 'Output directory for built release binaries.',
    );

  ArgResults results;
  try {
    results = parser.parse(args);
  } catch (e) {
    stderr.writeln('Error parsing arguments: $e\n');
    stderr.writeln(parser.usage);
    exit(1);
  }

  final targetOS = results['target-os'] == 'current'
      ? OS.current
      : OS.values.firstWhere((o) => o.name == results['target-os']);

  final targetArch = results['target-arch'] == 'current'
      ? Architecture.current
      : Architecture.values.firstWhere((a) => a.name == results['target-arch']);

  final iosSdkType = results['ios-sdk'] as String?;
  final iosSdk = iosSdkType == null
      ? null
      : IOSSdk.values.firstWhere((sdk) => sdk.type == iosSdkType);
  if ((targetOS == OS.iOS) != (iosSdk != null)) {
    stderr.writeln(
      targetOS == OS.iOS
          ? '--ios-sdk is required for iOS.'
          : '--ios-sdk only applies to iOS.',
    );
    exit(1);
  }

  final Uri? androidNdk;
  try {
    androidNdk = targetOS == OS.android
        ? findAndroidNdk(explicitPath: results['android-ndk'] as String?)
        : null;
  } on CmakeBuildException catch (e) {
    stderr.writeln(e.message);
    exit(1);
  }
  if (androidNdk != null) {
    stdout.writeln('==> Using the Android NDK at ${androidNdk.toFilePath()}');
  }

  final packageRoot = Platform.script.resolve('../');
  final outDir = Directory.fromUri(
    packageRoot.resolve('${results['out-dir']}/'),
  );
  await outDir.create(recursive: true);

  final targetTriple = targetTripleFor(targetOS, targetArch, iosSdk: iosSdk);
  stdout.writeln('==> Building BoringSSL for $targetTriple...');

  final buildDir = packageRoot.resolve('build/precompile-$targetTriple/');
  final installDir = buildDir.resolve('install/');

  try {
    // Installs both libraries into installDir, see src/CMakeLists.txt.
    await buildBoringSslWithCmake(
      sourceDir: packageRoot.resolve('src/'),
      buildDir: buildDir,
      installDir: installDir,
      targetOS: targetOS,
      targetArch: targetArch,
      iosSdk: iosSdk,
      androidNdk: androidNdk,
      extraDefines: [
        // Without timestamps, like -Brepro does for MSVC in src/CMakeLists.txt.
        // Kept out of src/CMakeLists.txt because NASM added this option in
        // 2.15.05.
        if (targetOS == OS.windows) '-DCMAKE_ASM_NASM_FLAGS=--reproducible',
      ],
      // Makes Apple's ar and ranlib write zero modification times, so that
      // building the same sources gives the same static libraries.
      buildEnvironment: const {'ZERO_AR_DATE': '1'},
    );
  } on CmakeBuildException catch (e) {
    stderr.writeln(e.message);
    exit(1);
  }

  for (final static in [false, true]) {
    final builtLibrary = File.fromUri(
      installDir.resolve(libraryFileName(targetOS, static: static)),
    );
    if (targetOS == OS.android) {
      // The NDK compiles with -g, which makes the libraries several times
      // larger. Keep the symbols of the static library for linking.
      await _run(_androidLlvmStrip(androidNdk!), [
        static ? '--strip-debug' : '--strip-unneeded',
        builtLibrary.path,
      ]);
    }
    final releaseAsset = File.fromUri(
      outDir.uri.resolve(
        releaseAssetName(targetOS, targetArch, iosSdk: iosSdk, static: static),
      ),
    );
    await builtLibrary.copy(releaseAsset.path);
    stdout.writeln('==> Created release binary: ${releaseAsset.path}');
  }
}

/// The `llvm-strip` of the Android NDK at [ndk].
String _androidLlvmStrip(Uri ndk) {
  final hosts = Directory.fromUri(ndk.resolve('toolchains/llvm/prebuilt/'))
      .listSync()
      .whereType<Directory>();
  for (final host in hosts) {
    for (final name in ['llvm-strip', 'llvm-strip.exe']) {
      final strip = File.fromUri(host.uri.resolve('bin/$name'));
      if (strip.existsSync()) return strip.path;
    }
  }
  stderr.writeln('No llvm-strip in ${ndk.toFilePath()}.');
  exit(1);
}

Future<void> _run(String executable, List<String> arguments) async {
  stdout.writeln('==> $executable ${arguments.join(' ')}');
  final process = await Process.start(
    executable,
    arguments,
    mode: ProcessStartMode.inheritStdio,
  );
  final exitCode = await process.exitCode;
  if (exitCode != 0) {
    stderr.writeln('$executable failed with exit code $exitCode');
    exit(exitCode);
  }
}
