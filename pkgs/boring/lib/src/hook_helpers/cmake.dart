// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:io';
import 'dart:math' show max;

import 'package:code_assets/code_assets.dart';

/// Thrown when configuring, locating tools for, or running BoringSSL's CMake
/// build fails.
final class CmakeBuildException implements Exception {
  final String message;

  const CmakeBuildException(this.message);

  @override
  String toString() => message;
}

/// The oldest macOS version the prebuilt libraries run on.
///
/// Dart supports macOS 12 and Flutter's macOS deployment target defaults to
/// 10.15. Apple silicon Macs start at 11.0. The `precompile` job of
/// `.github/workflows/boring_binaries.yaml` checks the built libraries against
/// these, so keep them in sync with its `min-os` matrix entries.
final macOSDeploymentTargets = <Architecture, String>{
  Architecture.arm64: '11.0',
  Architecture.x64: '10.15',
};

/// The oldest iOS version the prebuilt libraries for [arch] and [sdk] run on.
///
/// The arm64 simulator requires iOS 14.0; other iOS targets default to 12.0,
/// below Flutter's minimum. Keep in sync with the `min-os` matrix entries of
/// the `precompile` job.
String iOSDeploymentTarget(Architecture arch, IOSSdk sdk) =>
    arch == Architecture.arm64 && sdk == IOSSdk.iPhoneSimulator
    ? '14.0'
    : '12.0';

/// The oldest Android API level supported by BoringSSL builds.
///
/// Flutter's minimum is 24, and BoringSSL does not need anything newer than
/// Android 5 (API 21), the oldest level NDK r26+ supports.
const androidMinApi = 21;

const _androidRiscv64MinApi = 35;

final _visualStudioPlatforms = <Architecture, String>{
  Architecture.arm64: 'ARM64',
  Architecture.ia32: 'Win32',
  Architecture.x64: 'x64',
};

final _windowsProcessors = <Architecture, String>{
  Architecture.arm64: 'ARM64',
  Architecture.ia32: 'X86',
  Architecture.x64: 'AMD64',
};

final _appleArchitectures = <Architecture, String>{
  Architecture.arm64: 'arm64',
  Architecture.x64: 'x86_64',
};

final _androidAbis = <Architecture, String>{
  Architecture.arm: 'armeabi-v7a',
  Architecture.arm64: 'arm64-v8a',
  Architecture.ia32: 'x86',
  Architecture.x64: 'x86_64',
  Architecture.riscv64: 'riscv64',
};

final _linuxTargets = <Architecture, ({String processor, String crossPrefix})>{
  Architecture.arm: (processor: 'arm', crossPrefix: 'arm-linux-gnueabihf'),
  Architecture.arm64: (processor: 'aarch64', crossPrefix: 'aarch64-linux-gnu'),
  Architecture.ia32: (processor: 'i686', crossPrefix: 'i686-linux-gnu'),
  Architecture.riscv64: (
    processor: 'riscv64',
    crossPrefix: 'riscv64-linux-gnu',
  ),
  Architecture.x64: (processor: 'x86_64', crossPrefix: 'x86_64-linux-gnu'),
};

const _ndkEnvironmentVariables = <String>[
  'ANDROID_NDK_HOME',
  'ANDROID_NDK_LATEST_HOME',
  'ANDROID_NDK_ROOT',
  'ANDROID_NDK',
];

/// Formats [version] for CMake's `CMAKE_OSX_DEPLOYMENT_TARGET`.
String formatAppleVersion(AppleVersion version) => version.patch == 0
    ? '${version.major}.${version.minor}'
    : '${version.major}.${version.minor}.${version.patch}';

String _androidToolchainFile(Uri ndk, {required bool windows}) => ndk
    .resolve('build/cmake/android.toolchain.cmake')
    .toFilePath(windows: windows);

/// Configures, compiles, and installs `bssl_dart` and `bssl_dart_static` using
/// CMake.
///
/// Throws a [CmakeBuildException] if the target is unsupported, a required tool
/// or Android NDK cannot be located, or CMake fails.
Future<void> buildBoringSslWithCmake({
  required Uri sourceDir,
  required Uri buildDir,
  required Uri installDir,
  required OS targetOS,
  required Architecture targetArch,
  IOSSdk? iosSdk,
  String? macOSDeploymentTarget,
  String? iOSDeploymentTargetValue,
  int? androidTargetNdkApi,
  Uri? androidNdk,
  List<String> extraDefines = const [],
  Map<String, String>? buildEnvironment,
}) async {
  await Directory.fromUri(buildDir).create(recursive: true);
  final hostOS = OS.current;
  final cmakeExecutable = findCmakeExecutable(
    hostOS: hostOS,
    androidNdk: androidNdk,
  );
  final String? ninjaExecutable;
  if (hostOS == OS.windows && targetOS != OS.windows) {
    ninjaExecutable = findNinjaExecutable(
      hostOS: hostOS,
      androidNdk: androidNdk,
      cmakeExecutable: cmakeExecutable,
    );
  } else {
    ninjaExecutable = null;
  }

  final configureArgs = cmakeConfigureArguments(
    sourceDir: sourceDir,
    buildDir: buildDir,
    installDir: installDir,
    targetOS: targetOS,
    targetArch: targetArch,
    hostOS: hostOS,
    hostArch: Architecture.current,
    iosSdk: iosSdk,
    macOSDeploymentTarget: macOSDeploymentTarget,
    iOSDeploymentTargetValue: iOSDeploymentTargetValue,
    androidTargetNdkApi: androidTargetNdkApi,
    androidNdk: androidNdk,
    ninjaExecutable: ninjaExecutable,
    extraDefines: extraDefines,
  );
  await _runCmake(cmakeExecutable, configureArgs);

  final buildArgs = cmakeBuildArguments(buildDir: buildDir, hostOS: hostOS);
  await _runCmake(cmakeExecutable, buildArgs, environment: buildEnvironment);
}

/// Builds the CMake configure arguments for `src/CMakeLists.txt`.
///
/// Throws a [CmakeBuildException] if [targetOS] or [targetArch] is unsupported,
/// or if required target parameters (`iosSdk` for iOS, `androidNdk` for
/// Android) are missing.
List<String> cmakeConfigureArguments({
  required Uri sourceDir,
  required Uri buildDir,
  required Uri installDir,
  required OS targetOS,
  required Architecture targetArch,
  OS? hostOS,
  Architecture? hostArch,
  IOSSdk? iosSdk,
  String? macOSDeploymentTarget,
  String? iOSDeploymentTargetValue,
  int? androidTargetNdkApi,
  Uri? androidNdk,
  String? ninjaExecutable,
  List<String> extraDefines = const [],
}) {
  final effectiveHostOS = hostOS ?? OS.current;
  final effectiveHostArch = hostArch ?? Architecture.current;
  final windowsHost = effectiveHostOS == OS.windows;

  final targetArgs = switch (targetOS) {
    OS.windows => _windowsConfigureArgs(
      targetArch,
      hostOS: effectiveHostOS,
      hostArch: effectiveHostArch,
    ),
    OS.macOS => _macOSConfigureArgs(targetArch, macOSDeploymentTarget),
    OS.iOS => _iOSConfigureArgs(targetArch, iosSdk, iOSDeploymentTargetValue),
    OS.android => _androidConfigureArgs(
      targetArch,
      androidNdk,
      androidTargetNdkApi,
      windowsHost: windowsHost,
    ),
    OS.linux => _linuxConfigureArgs(
      targetArch,
      hostOS: effectiveHostOS,
      hostArch: effectiveHostArch,
    ),
    _ => throw CmakeBuildException(
      'Unsupported target OS for BoringSSL CMake build: $targetOS.',
    ),
  };

  final installPath = _directoryPath(installDir, windows: windowsHost);
  return [
    '-S',
    _directoryPath(sourceDir, windows: windowsHost),
    '-B',
    _directoryPath(buildDir, windows: windowsHost),
    if (ninjaExecutable != null) ...[
      '-G',
      'Ninja',
      '-DCMAKE_MAKE_PROGRAM=$ninjaExecutable',
    ],
    ...targetArgs,
    ...extraDefines,
    '-DCMAKE_BUILD_TYPE=Release',
    '-DCMAKE_INSTALL_PREFIX=$installPath',
  ];
}

/// Builds the CMake build-and-install arguments for [buildDir].
List<String> cmakeBuildArguments({
  required Uri buildDir,
  OS? hostOS,
}) {
  final windowsHost = (hostOS ?? OS.current) == OS.windows;
  return [
    '--build',
    _directoryPath(buildDir, windows: windowsHost),
    '--config',
    'Release',
    '--target',
    'install',
    '--parallel',
    '${Platform.numberOfProcessors}',
  ];
}

/// Locates an Android NDK directory containing
/// `build/cmake/android.toolchain.cmake`.
///
/// Checks [explicitPath] (if non-empty), the NDK ancestor of [compiler] (when
/// provided by `CodeConfig.cCompiler`), the `ANDROID_NDK_HOME`,
/// `ANDROID_NDK_LATEST_HOME`, `ANDROID_NDK_ROOT`, and `ANDROID_NDK`
/// environment variables, and finally versioned `ndk/<version>` directories
/// under the Android SDK root (plus legacy `ndk-bundle` on Linux).
///
/// Throws a [CmakeBuildException] if no valid Android NDK is found.
Uri findAndroidNdk({
  String? explicitPath,
  Uri? compiler,
  Map<String, String>? environment,
  OS? hostOS,
}) {
  final env = environment ?? Platform.environment;
  final effectiveHostOS = hostOS ?? OS.current;

  if (explicitPath != null && explicitPath.isNotEmpty) {
    final uri = Directory(explicitPath).absolute.uri.normalizePath();
    if (_hasAndroidToolchain(uri)) return uri;
    throw CmakeBuildException(
      'No Android NDK found at $explicitPath '
      '(missing build/cmake/android.toolchain.cmake).',
    );
  }

  if (compiler != null) {
    // `<ndk>/toolchains/llvm/prebuilt/<host>/bin/clang` -> `<ndk>/`.
    final candidate = compiler.resolve('../../../../../').normalizePath();
    if (_hasAndroidToolchain(candidate)) return candidate;
  }

  final caseInsensitive = effectiveHostOS == OS.windows;
  for (final variable in _ndkEnvironmentVariables) {
    final value = _lookupEnv(env, variable, caseInsensitive: caseInsensitive);
    if (value == null || value.isEmpty) continue;
    final uri = Directory(value).absolute.uri.normalizePath();
    if (_hasAndroidToolchain(uri)) return uri;
  }

  for (final sdkRoot in _androidSdkRoots(env, hostOS: effectiveHostOS)) {
    final ndkParent = Directory.fromUri(sdkRoot.resolve('ndk/'));
    if (ndkParent.existsSync()) {
      final versions = ndkParent.listSync().whereType<Directory>().toList()
        ..sort(
          (a, b) =>
              _compareVersionNames(_lastSegment(b.uri), _lastSegment(a.uri)),
        );
      for (final candidate in versions) {
        final uri = candidate.uri.normalizePath();
        if (_hasAndroidToolchain(uri)) return uri;
      }
    }
    if (effectiveHostOS == OS.linux) {
      final legacy = sdkRoot.resolve('ndk-bundle/');
      if (_hasAndroidToolchain(legacy)) return legacy;
    }
  }

  throw const CmakeBuildException(
    'No Android NDK found. Set ANDROID_NDK_HOME or install an NDK under '
    'ANDROID_HOME/ndk.',
  );
}

/// Locates the `cmake` executable on `PATH` or inside an Android SDK's
/// `cmake/<version>/bin` directory.
///
/// Throws a [CmakeBuildException] if `cmake` cannot be found.
String findCmakeExecutable({
  OS? hostOS,
  Map<String, String>? environment,
  Uri? androidNdk,
}) {
  final effectiveHostOS = hostOS ?? OS.current;
  final env = environment ?? Platform.environment;
  final executable = _findTool(
    'cmake',
    hostOS: effectiveHostOS,
    environment: env,
    androidNdk: androidNdk,
  );
  if (executable == null) {
    throw const CmakeBuildException(
      'Could not find CMake. Install CMake and make sure it is on PATH.',
    );
  }
  return executable;
}

/// Locates the `ninja` executable beside [cmakeExecutable], on `PATH`, or
/// inside an Android SDK's `cmake/<version>/bin` directory.
///
/// Throws a [CmakeBuildException] if `ninja` cannot be found.
String findNinjaExecutable({
  OS? hostOS,
  Map<String, String>? environment,
  Uri? androidNdk,
  String? cmakeExecutable,
}) {
  final effectiveHostOS = hostOS ?? OS.current;
  final env = environment ?? Platform.environment;
  final fileName = effectiveHostOS.executableFileName('ninja');
  if (cmakeExecutable != null) {
    final sibling = File.fromUri(File(cmakeExecutable).uri.resolve(fileName));
    if (sibling.existsSync()) return sibling.path;
  }
  final executable = _findTool(
    'ninja',
    hostOS: effectiveHostOS,
    environment: env,
    androidNdk: androidNdk,
  );
  if (executable == null) {
    throw const CmakeBuildException(
      'Could not find Ninja, which is required when cross-compiling '
      'BoringSSL from Windows. Install Ninja and make sure it is on PATH.',
    );
  }
  return executable;
}

List<String> _windowsConfigureArgs(
  Architecture targetArch, {
  required OS hostOS,
  required Architecture hostArch,
}) {
  final platform = _visualStudioPlatforms[targetArch];
  final processor = _windowsProcessors[targetArch];
  if (platform == null || processor == null) {
    throw CmakeBuildException(
      'Unsupported Windows architecture for BoringSSL CMake build: '
      '$targetArch.',
    );
  }
  // Visual Studio's default generator finds MSVC without a Developer Command
  // Prompt. Only set CMAKE_SYSTEM_* when cross-compiling so native builds stay
  // out of CMake's cross-compilation mode.
  return [
    if (hostOS != OS.windows || hostArch != targetArch) ...[
      '-DCMAKE_SYSTEM_NAME=Windows',
      '-DCMAKE_SYSTEM_PROCESSOR=$processor',
    ],
    if (hostOS == OS.windows) ...[
      '-A',
      platform,
    ],
  ];
}

List<String> _macOSConfigureArgs(
  Architecture targetArch,
  String? deploymentTarget,
) {
  final appleArch = _appleArchitectures[targetArch];
  final defaultTarget = macOSDeploymentTargets[targetArch];
  if (appleArch == null || defaultTarget == null) {
    throw CmakeBuildException(
      'Unsupported macOS architecture for BoringSSL CMake build: '
      '$targetArch.',
    );
  }
  return [
    '-DCMAKE_OSX_ARCHITECTURES=$appleArch',
    '-DCMAKE_OSX_DEPLOYMENT_TARGET=${deploymentTarget ?? defaultTarget}',
  ];
}

List<String> _iOSConfigureArgs(
  Architecture targetArch,
  IOSSdk? iosSdk,
  String? deploymentTarget,
) {
  if (iosSdk == null) {
    throw const CmakeBuildException(
      'An iOS SDK target is required for BoringSSL iOS builds.',
    );
  }
  final appleArch = _appleArchitectures[targetArch];
  if (appleArch == null) {
    throw CmakeBuildException(
      'Unsupported iOS architecture for BoringSSL CMake build: '
      '$targetArch.',
    );
  }
  final effectiveTarget =
      deploymentTarget ?? iOSDeploymentTarget(targetArch, iosSdk);
  return [
    '-DCMAKE_SYSTEM_NAME=iOS',
    '-DCMAKE_OSX_SYSROOT=${iosSdk.type}',
    '-DCMAKE_OSX_ARCHITECTURES=$appleArch',
    '-DCMAKE_OSX_DEPLOYMENT_TARGET=$effectiveTarget',
    // CMake's compiler checks build an executable, which iOS can't link
    // without an app bundle. The libraries themselves link fine.
    '-DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY',
  ];
}

List<String> _androidConfigureArgs(
  Architecture targetArch,
  Uri? androidNdk,
  int? targetNdkApi, {
  required bool windowsHost,
}) {
  if (androidNdk == null) {
    throw const CmakeBuildException(
      'An Android NDK path is required for BoringSSL Android builds.',
    );
  }
  final abi = _androidAbis[targetArch];
  if (abi == null) {
    throw CmakeBuildException(
      'Unsupported Android architecture for BoringSSL CMake build: '
      '$targetArch.',
    );
  }
  final minApi = targetArch == Architecture.riscv64
      ? _androidRiscv64MinApi
      : androidMinApi;
  final apiLevel = max(targetNdkApi ?? androidMinApi, minApi);
  return [
    '-DCMAKE_TOOLCHAIN_FILE='
        '${_androidToolchainFile(androidNdk, windows: windowsHost)}',
    '-DANDROID_ABI=$abi',
    '-DANDROID_PLATFORM=android-$apiLevel',
    // 16 KB page alignment, required for native libraries on Android 15+.
    // Default since NDK r28; ignored by older NDKs.
    '-DANDROID_SUPPORT_FLEXIBLE_PAGE_SIZES=ON',
  ];
}

List<String> _linuxConfigureArgs(
  Architecture targetArch, {
  required OS hostOS,
  required Architecture hostArch,
}) {
  if (hostOS == OS.linux && hostArch == targetArch) {
    return const [];
  }
  final target = _linuxTargets[targetArch];
  if (target == null) {
    throw CmakeBuildException(
      'Unsupported Linux architecture for BoringSSL CMake build: '
      '$targetArch.',
    );
  }
  return [
    '-DCMAKE_SYSTEM_NAME=Linux',
    '-DCMAKE_SYSTEM_PROCESSOR=${target.processor}',
    '-DCMAKE_C_COMPILER=${target.crossPrefix}-gcc',
    '-DCMAKE_CXX_COMPILER=${target.crossPrefix}-g++',
    '-DCMAKE_FIND_ROOT_PATH_MODE_PROGRAM=NEVER',
    '-DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=ONLY',
    '-DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=ONLY',
  ];
}

bool _hasAndroidToolchain(Uri ndk) =>
    File.fromUri(ndk.resolve('build/cmake/android.toolchain.cmake'))
        .existsSync();

List<Uri> _androidSdkRoots(
  Map<String, String> environment, {
  required OS hostOS,
  Uri? androidNdk,
}) {
  final roots = <Uri>[];
  final seen = <String>{};
  void add(Uri uri) {
    final normalized = uri.normalizePath();
    if (seen.add(normalized.toString()) &&
        Directory.fromUri(normalized).existsSync()) {
      roots.add(normalized);
    }
  }

  if (androidNdk != null) {
    // `<sdk>/ndk/<version>/` -> `<sdk>/`, `<sdk>/ndk-bundle/` -> `<sdk>/`.
    final segments = [
      for (final segment in androidNdk.pathSegments)
        if (segment.isNotEmpty) segment,
    ];
    if (segments.length >= 2 && segments[segments.length - 2] == 'ndk') {
      add(androidNdk.resolve('../../'));
    } else if (segments.isNotEmpty && segments.last == 'ndk-bundle') {
      add(androidNdk.resolve('../'));
    }
  }
  final caseInsensitive = hostOS == OS.windows;
  for (final key in const ['ANDROID_HOME', 'ANDROID_SDK_ROOT']) {
    final value = _lookupEnv(
      environment,
      key,
      caseInsensitive: caseInsensitive,
    );
    if (value != null && value.isNotEmpty) {
      add(Directory(value).absolute.uri);
    }
  }
  final home =
      _lookupEnv(environment, 'HOME', caseInsensitive: caseInsensitive) ??
      _lookupEnv(environment, 'USERPROFILE', caseInsensitive: caseInsensitive);
  if (home != null && home.isNotEmpty) {
    final defaultPath = switch (hostOS) {
      OS.linux => '$home/Android/Sdk',
      OS.macOS => '$home/Library/Android/sdk',
      OS.windows => '$home/AppData/Local/Android/Sdk',
      _ => null,
    };
    if (defaultPath != null) {
      add(Directory(defaultPath).absolute.uri);
    }
  }
  return roots;
}

String? _findTool(
  String name, {
  required OS hostOS,
  required Map<String, String> environment,
  Uri? androidNdk,
}) {
  final fileName = hostOS.executableFileName(name);
  final pathValue = _lookupEnv(
    environment,
    'PATH',
    caseInsensitive: hostOS == OS.windows,
  );
  final separator = hostOS == OS.windows ? ';' : ':';
  if (pathValue != null) {
    for (final entry in pathValue.split(separator)) {
      if (entry.isEmpty) continue;
      final candidate = File.fromUri(Directory(entry).uri.resolve(fileName));
      if (candidate.existsSync()) return candidate.path;
    }
  }
  for (final sdkRoot in _androidSdkRoots(
    environment,
    hostOS: hostOS,
    androidNdk: androidNdk,
  )) {
    final cmakeParent = Directory.fromUri(sdkRoot.resolve('cmake/'));
    if (!cmakeParent.existsSync()) continue;
    final versions = cmakeParent.listSync().whereType<Directory>().toList()
      ..sort(
        (a, b) =>
            _compareVersionNames(_lastSegment(b.uri), _lastSegment(a.uri)),
      );
    for (final versionDir in versions) {
      final candidate = File.fromUri(versionDir.uri.resolve('bin/$fileName'));
      if (candidate.existsSync()) return candidate.path;
    }
  }
  return null;
}

String? _lookupEnv(
  Map<String, String> environment,
  String key, {
  required bool caseInsensitive,
}) {
  if (!caseInsensitive) return environment[key];
  final lower = key.toLowerCase();
  for (final entry in environment.entries) {
    if (entry.key.toLowerCase() == lower) return entry.value;
  }
  return null;
}

String _lastSegment(Uri uri) => uri.pathSegments.lastWhere(
  (segment) => segment.isNotEmpty,
  orElse: () => '',
);

int _compareVersionNames(String a, String b) {
  final partsA = a.split(RegExp(r'[.\-]'));
  final partsB = b.split(RegExp(r'[.\-]'));
  final length = max(partsA.length, partsB.length);
  for (var i = 0; i < length; i++) {
    final partA = i < partsA.length ? partsA[i] : '0';
    final partB = i < partsB.length ? partsB[i] : '0';
    final intA = int.tryParse(partA);
    final intB = int.tryParse(partB);
    final comparison = intA != null && intB != null
        ? intA.compareTo(intB)
        : partA.compareTo(partB);
    if (comparison != 0) return comparison;
  }
  return 0;
}

String _directoryPath(Uri uri, {required bool windows}) {
  final path = uri.toFilePath(windows: windows);
  final separator = windows ? r'\' : '/';
  if (path.length <= 1 || !path.endsWith(separator)) return path;
  if (windows && path.length == 3 && path[1] == ':') return path;
  return path.substring(0, path.length - 1);
}

Future<void> _runCmake(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
}) async {
  stdout.writeln('==> $executable ${arguments.join(' ')}');
  final Process process;
  try {
    process = await Process.start(
      executable,
      arguments,
      environment: environment,
      mode: ProcessStartMode.inheritStdio,
    );
  } on ProcessException catch (e) {
    throw CmakeBuildException('Failed to start $executable: $e');
  }
  final exitCode = await process.exitCode;
  if (exitCode != 0) {
    throw CmakeBuildException('$executable failed with exit code $exitCode.');
  }
}
