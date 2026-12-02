// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

// BoringSSL is compiled without the C++ runtime, and the libraries are linked
// with the C compiler driver, which doesn't link the C++ standard library (see
// CMakeLists.txt).
//
// Even with -fno-exceptions, libstdc++'s headers call throw helpers that are
// defined in libstdc++.so, for example std::string_view::substr in
// crypto/x509/by_dir.cc calls std::__throw_out_of_range_fmt. Without a
// definition, the libraries have an undefined reference to libstdc++ without
// depending on it, which fails to load with eager binding (LD_BIND_NOW=1) and
// crashes if the code runs. Abort directly instead, like
// _LIBCPP_VERBOSE_ABORT in CMakeLists.txt does for libc++.
//
// The definitions are hidden, so the libraries don't export them, and other
// code in the process keeps using libstdc++'s own definitions.

#include <cstdlib>

#if defined(__GLIBCXX__)

namespace std {

[[noreturn]] __attribute__((visibility("hidden"))) void
__throw_out_of_range_fmt(const char *, ...) {
  abort();
}

}  // namespace std

#endif  // defined(__GLIBCXX__)
