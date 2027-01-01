// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

// coverage:ignore-file

import 'dart:ffi' as ffi;

/// C's `time_t` type across supported Dart ABIs.
///
/// `ffigen` runs on 64-bit Linux (LP64), where `time_t` is `long` (64-bit),
/// which would map to 32-bit `ffi.Long` on Windows x64 (LLP64) even though
/// MSVC's `time_t` is 64-bit (`__time64_t`).
///
/// Note: on 32-bit Linux (`linuxArm` / `linuxIA32`), `time_t` is mapped to
/// 32-bit (`Int32`) to match traditional glibc, though distributions built with
/// `_TIME_BITS=64` (such as Debian 13 / Ubuntu 24.04 `armhf`) or musl 1.2+ use
/// 64-bit `time_t`. `dart:ffi`'s [ffi.Abi] does not distinguish those; neither
/// target has prebuilt libraries.
@ffi.AbiSpecificIntegerMapping({
  ffi.Abi.androidArm: ffi.Int32(),
  ffi.Abi.androidArm64: ffi.Int64(),
  ffi.Abi.androidIA32: ffi.Int32(),
  ffi.Abi.androidX64: ffi.Int64(),
  ffi.Abi.androidRiscv64: ffi.Int64(),
  ffi.Abi.fuchsiaArm64: ffi.Int64(),
  ffi.Abi.fuchsiaX64: ffi.Int64(),
  ffi.Abi.fuchsiaRiscv64: ffi.Int64(),
  ffi.Abi.iosArm: ffi.Int32(),
  ffi.Abi.iosArm64: ffi.Int64(),
  ffi.Abi.iosArm64e: ffi.Int64(),
  ffi.Abi.iosX64: ffi.Int64(),
  ffi.Abi.linuxArm: ffi.Int32(),
  ffi.Abi.linuxArm64: ffi.Int64(),
  ffi.Abi.linuxIA32: ffi.Int32(),
  ffi.Abi.linuxX64: ffi.Int64(),
  ffi.Abi.linuxRiscv32: ffi.Int64(),
  ffi.Abi.linuxRiscv64: ffi.Int64(),
  ffi.Abi.macosArm64: ffi.Int64(),
  ffi.Abi.macosArm64e: ffi.Int64(),
  ffi.Abi.macosX64: ffi.Int64(),
  ffi.Abi.windowsArm64: ffi.Int64(),
  ffi.Abi.windowsIA32: ffi.Int64(),
  ffi.Abi.windowsX64: ffi.Int64(),
})
// ignore: camel_case_types
final class time_t extends ffi.AbiSpecificInteger {
  const time_t();
}
