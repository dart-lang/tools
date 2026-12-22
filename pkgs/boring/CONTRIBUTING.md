# Developing `package:boring`

## Prebuilt Libraries and Release Workflow

In the `fetch` and `checkout` build modes, `hook/build.dart` provides:

- A **dynamic library** with all of BoringSSL when linking is disabled (`dart
  run`, `dart test`, and Flutter debug builds).
- A **static library** when linking is enabled (`dart build`, and Flutter
  profile and release builds), which `hook/link.dart` links into a tree-shaken
  dynamic library containing only the functions recorded via `@RecordUse()`.

Every GitHub Release contains both the dynamic and the static library for each
prebuilt target in [`lib/src/hook_helpers/targets.dart`](lib/src/hook_helpers/targets.dart).

The [`package:boring binaries`](../../.github/workflows/boring_binaries.yaml)
workflow builds the prebuilt libraries (`tool/precompile_binaries.dart`) from
the vendored BoringSSL whenever a change to the native sources (`src/`,
`third_party/boringssl/`, or `tool/REVISION`) lands on `main`, attaches them to
a `boring-binaries-<date>-<commit>` pre-release with a provenance attestation,
and opens a pull request (`tool/regenerate_hashes.dart`) that pins their
SHA-256 hashes in
[`lib/src/hook_helpers/hashes.dart`](lib/src/hook_helpers/hashes.dart).

To verify that this workflow built a library on `main` from `<commit>`, the
commit that its release is tagged at:

```sh
gh attestation verify <file> --repo dart-lang/tools \
  --signer-workflow dart-lang/tools/.github/workflows/boring_binaries.yaml \
  --source-ref refs/heads/main --source-digest <commit> \
  --deny-self-hosted-runners
```

The release also has the attestation bundle in `provenance.intoto.jsonl`, so
copies of the libraries can be verified without the GitHub API by adding
`--bundle provenance.intoto.jsonl`. To verify fully offline, also add
`--custom-trusted-root` with the output of `gh attestation trusted-root`.

`tool/regenerate_hashes.dart` only pins libraries that pass this check, which
it runs with the [GitHub CLI](https://cli.github.com) (`gh`). Pass
`--no-verify-attestations` to skip the check if you don't have `gh`, or to pin
a release that this workflow didn't build. The `generated` job of
[`boring.yaml`](../../.github/workflows/boring.yaml) repeats the check for the
pinned release.

CI (`tool/check_prebuilt_binaries.sh`) checks that a release of this package
pins libraries built from the sources it vendors, so `fetch` and `checkout`
produce the same BoringSSL.

## Updating BoringSSL and Regenerating Bindings

Run `./tool/bump-boringssl-revision.sh [revision]` to update the vendored
BoringSSL under `third_party/boringssl/`, record the commit in `tool/REVISION`,
and regenerate the FFI bindings (`tool/ffigen.dart`). `tool/REVISION` is left
unchanged when neither the vendored sources nor the bindings change, so no-op
upstream commits do not open a refresh pull request or trigger a binary rebuild.
The `generated` job in [`boring.yaml`](../../.github/workflows/boring.yaml) runs
on `ubuntu-24.04` and verifies that all generated files and
[`hashes.dart`](lib/src/hook_helpers/hashes.dart) are up to date.

The `refresh` job in the same workflow runs the script weekly against the
latest BoringSSL revision and opens a pull request with the result.

### X.509 conformance

[`test/conformance/x509_limbo_test.dart`](test/conformance/x509_limbo_test.dart)
runs the [x509-limbo](https://x509-limbo.com) path validation suite against the
vendored BoringSSL, and
[`x509_limbo_expected_failures.txt`](test/conformance/x509_limbo_expected_failures.txt)
records the testcases BoringSSL is known to disagree with. The `x509-limbo` job
fails on a divergence that the list does not record, and on a listed testcase
that started agreeing, so the list cannot go stale.

BoringSSL's X.509 behavior changes between revisions. After updating it, run

```sh
X509_LIMBO_REGENERATE=1 ./tool/run_x509_limbo_tests.sh
```

to regenerate the list, and read the diff to see the change in behavior. The
`refresh` job does this for its pull requests, so a change to the list there is
part of what to review.
