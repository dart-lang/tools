#!/usr/bin/env bash
# Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
# for details. All rights reserved. Use of this source code is governed by a
# BSD-style license that can be found in the LICENSE file.

# Checks that the prebuilt libraries pinned in lib/src/hook_helpers/hashes.dart
# were built from the current native sources (rust/,
# lib/src/hook_helpers/builder.dart, and tool/precompile_binaries.dart).
#
# Warns if the package version in pubspec.yaml is a -wip version, and fails
# otherwise, so a release of package:sigstore can't ship stale prebuilt
# libraries.
#
# With `--exit-code`, prints a plain status line without GitHub Actions
# annotations and exits 1 if the pinned libraries are stale (even for `-wip`).

set -euo pipefail

exit_code_mode=false
if [ "${1:-}" = "--exit-code" ]; then
  exit_code_mode=true
elif [ "$#" -gt 0 ]; then
  echo "Usage: $0 [--exit-code]" >&2
  exit 64
fi

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$DIR"

source_commit="$(sed -n "s/^const sourceCommit = '\([0-9a-f]*\)';$/\1/p" lib/src/hook_helpers/hashes.dart)"
stale=false
if [ -z "$source_commit" ]; then
  stale=true
  message="The prebuilt libraries pinned in lib/src/hook_helpers/hashes.dart weren't built from this repository."
else
  if ! git cat-file -e "$source_commit^{commit}" 2>/dev/null; then
    git fetch --quiet --depth=1 origin "$source_commit"
  fi
  if ! git diff --quiet "$source_commit" -- rust lib/src/hook_helpers/builder.dart tool/precompile_binaries.dart; then
    stale=true
    message="rust/, lib/src/hook_helpers/builder.dart, or tool/precompile_binaries.dart changed since the prebuilt libraries pinned in lib/src/hook_helpers/hashes.dart were built at $source_commit."
  fi
fi

if [ "$exit_code_mode" = false ] && [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "stale=$stale" >> "$GITHUB_OUTPUT"
fi

if [ "$stale" = true ]; then
  if [ "$exit_code_mode" = true ]; then
    echo "$message"
    exit 1
  fi
  message="$message The 'package:sigstore binaries' workflow builds and pins new ones when such a change lands on main; merge its pull request before releasing."
  if grep -Eq '^version: .*-wip$' pubspec.yaml; then
    echo "::warning::$message"
  else
    echo "::error::$message"
    exit 1
  fi
else
  echo "The prebuilt libraries were built from the current native sources ($source_commit)."
fi
