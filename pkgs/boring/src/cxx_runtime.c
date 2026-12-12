// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

// BoringSSL is compiled without the C++ runtime, and the libraries are linked
// with the C compiler driver, which doesn't link the C++ standard library (see
// CMakeLists.txt).
//
// Even with -fno-exceptions, libstdc++'s headers call helpers that are defined
// in libstdc++.so:
//
//  * std::__throw_out_of_range_fmt, for example from std::string_view::substr
//    in crypto/x509/by_dir.cc.
//  * std::__glibcxx_assert_fail, from the precondition checks that
//    _GLIBCXX_ASSERTIONS enables (libstdc++ 13 and later), which distributions
//    often add to the compiler flags, and CMake picks up from CXXFLAGS.
//
// Without definitions, the libraries have undefined references to libstdc++
// without depending on it, which fail to load with eager binding
// (LD_BIND_NOW=1) and crash if the code runs. Abort directly instead, like
// _LIBCPP_VERBOSE_ABORT in CMakeLists.txt does for libc++.
//
// These are defined in C by their mangled names, because libstdc++'s headers
// already declare some of them with default visibility, which a C++
// redeclaration can't change. They're hidden, so the libraries don't export
// them, and other code in the process keeps using libstdc++'s own
// definitions.

#include <stdlib.h>

#if defined(__linux__) && !defined(__ANDROID__)

// std::__throw_out_of_range_fmt(const char*, ...)
__attribute__((noreturn, visibility("hidden"))) void
_ZSt24__throw_out_of_range_fmtPKcz(const char *fmt, ...) {
  (void)fmt;
  abort();
}

// std::__glibcxx_assert_fail(const char*, int, const char*, const char*)
__attribute__((noreturn, visibility("hidden"))) void
_ZSt21__glibcxx_assert_failPKciS0_S0_(const char *file, int line,
                                       const char *function,
                                       const char *condition) {
  (void)file;
  (void)line;
  (void)function;
  (void)condition;
  abort();
}

#endif  // defined(__linux__) && !defined(__ANDROID__)
