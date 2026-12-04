# Sigstore Dart Client (`package:sigstore`)

A Dart client library for [Sigstore](https://www.sigstore.dev/) focused on **cryptographic bundle inspection and artifact verification**. It wraps the official [`sigstore-rust`](https://github.com/sigstore/sigstore-rust) verification crates (`sigstore-verify`, `sigstore-trust-root`, `sigstore-tuf`, `sigstore-types`, `sigstore-crypto`) using **[Diplomat](https://github.com/rust-diplomat/diplomat)** for FFI code generation, Dart **Native Assets** (`hook/build.dart`), and **[`package:boring`](https://pub.dev/packages/boring)** for all underlying BoringSSL cryptography.

> [!NOTE]
> **Scope**: This package is **verification-only**. It verifies artifacts and software supply chain signatures against Sigstore bundles (including Fulcio X.509 certificates, Rekor transparency logs, RFC 3161 timestamps, and custom/production/staging trusted roots). Keyless signing (which requires interactive OIDC authorization and CA submission) is not part of this package.

## Features

- **100% Upstream Verification Conformance**: Passes all 140 applicable bundle verification test suites from [`sigstore-conformance`](https://github.com/sigstore/sigstore-conformance).
- **Powered by `package:boring` (Zero AWS-LC)**: Implements `sigstore-rust`'s `sigstore_crypto::CryptoProvider` on top of `package:boring` (`libbssl_dart`), so all cryptographic operations (SHA-256/384/512, ECDSA P-256/P-384, Ed25519, RSA PKCS#1 v1.5 & PSS) run in BoringSSL. This eliminates `aws-lc-sys` and shrinks the native library by ~60% (3.99 MB → 1.51 MB for Linux x64). ML-DSA (post-quantum) signatures are not supported by this backend yet.
- **TUF Trusted Root Refresh via Dart HTTP**: Uses `sigstore-tuf`'s TUF verification state machine driven by Dart's `HttpClient` (`await client.refreshTrustedRoot(...)`) with zero embedded Rust HTTP/TLS stack (`tokio`/`reqwest`/`hyper`/`rustls`).
- **Flexible Trusted Roots**: Supports verification with the Sigstore Public Good Instance (Production), Sigstore Staging, live TUF-refreshed roots, or custom `trusted_root.json` files.
- **Identity & Issuer Policy Verification**: Validates signer Subject Alternative Name (SAN) identities and OIDC issuers.
- **Pre-computed Digest & Raw Byte Verification**: Verifies both raw artifact files and SHA-256 pre-computed digests (`sha256:...`).
- **Flexible Native Asset Modes** (following `package:icu4x` conventions):
  - `fetch` (default for package consumers): Automatically downloads precompiled native binaries from GitHub releases and verifies their SHA-256 hashes against `lib/src/hook_helpers/hashes.dart`. Precompiled binaries exist for Linux x64/arm64, macOS x64/arm64, and Windows x64 (the platforms `package:boring` ships prebuilt BoringSSL for); other targets must use `checkout`.
  - `checkout`: Builds fresh native binaries directly from the embedded Rust crate using `cargo`.
  - `local`: Links against an existing binary specified via `localPath`.

## Usage

```dart
import 'dart:io';
import 'package:sigstore/sigstore.dart';

void main() async {
  // 1. Create client instance
  final client = SigstoreClient.create();

  // 2. (Optional) Refresh trusted_root.json from Sigstore's TUF repository
  final trustedRootJson = await client.refreshTrustedRoot(
    'https://tuf-repo-cdn.sigstore.dev',
    '${Directory.systemTemp.path}/sigstore_tuf_cache',
  );

  // 3. Load bundle and artifact
  final bundleJson = await File('bundle.sigstore.json').readAsString();
  final artifactBytes = await File('artifact.tar.gz').readAsBytes();
  final bundle = SigstoreBundle.fromJson(bundleJson);

  // 4. Define verification policy
  final policy = SigstoreVerificationPolicy.create(
    'https://github.com/owner/repo/.github/workflows/release.yml@refs/heads/main', // expected identity
    'https://token.actions.githubusercontent.com',                                  // expected issuer
    true,            // offline verification
    false,           // isStaging (false = production root)
    trustedRootJson, // optional custom/TUF-refreshed trusted_root.json (or '' for embedded root)
    '',              // optional standalone public key PEM
  );

  // 5. Verify artifact
  final result = client.verify(artifactBytes, false, bundle, policy);

  if (result.isValid()) {
    print('Verified signer identity: ${result.verifiedIdentity()}');
    print('Verified OIDC issuer: ${result.verifiedIssuer()}');
  }
}
```

## Development & Tooling

### Generating Dart Bindings
Regenerates Diplomat C-ABI and Dart FFI wrappers from `rust/src/lib.rs`:
```bash
dart run tool/generate_bindings.dart
```

### Running Unit Tests
```bash
dart test
```

### Running Upstream Sigstore Conformance Tests
Compiles the standalone conformance CLI executable and runs the upstream `sigstore-conformance` pytest suite:
```bash
./tool/run_conformance_tests.sh
```

### Precompiling Release Binaries & Hashes
```bash
dart tool/precompile_binaries.dart --out-dir=build/binaries
dart tool/regenerate_hashes.dart --repository dart-lang/tools <github-release-tag>
```

## Releasing & Updating the Library

Because this package ships precompiled native binaries for multiple platforms in `fetch` mode, changes to the Rust FFI layer must have matching binaries built and pinned before publishing to `pub.dev`.

> [!IMPORTANT]
> The `analyze` job in `.github/workflows/sigstore.yaml` runs `tool/check_prebuilt_binaries.sh` to verify that `lib/src/hook_helpers/hashes.dart` was built from the current native sources. It warns on `-wip` versions and fails on release versions so a release cannot ship stale binaries.

### 1. Update Code & Regenerate Bindings (if Rust changed)
If modifying Rust code in `rust/src/`:
```bash
dart run tool/generate_bindings.dart
dart test
./tool/run_conformance_tests.sh
```

### 2. Merge to `main` & Merge the Auto-Generated Pin PR
1. Merge your changes into `main`.
2. When changes under `pkgs/sigstore/rust/`, `pkgs/sigstore/lib/src/hook_helpers/builder.dart`, or `pkgs/sigstore/tool/precompile_binaries.dart` land on `main` (or when triggered manually via **Actions &rarr; package:sigstore binaries &rarr; Run workflow**), `.github/workflows/sigstore_binaries.yaml` builds all targets in `lib/src/hook_helpers/builder.dart`, attests them with `actions/attest-build-provenance`, publishes a `sigstore-binaries-<date>-<commit>` pre-release on `dart-lang/tools`, and opens a pull request updating `lib/src/hook_helpers/hashes.dart`.
3. Wait for CI (including `fetch-mode` across Linux, macOS, and Windows) to pass on the pin PR and merge it.

### 3. Prepare & Publish to pub.dev
1. Update `version` in `pubspec.yaml` (and `rust/Cargo.toml` if Rust changed) and finalize `CHANGELOG.md`, then open a PR and merge it once CI and the `health / publish` check are green.
2. Tag the release commit with `sigstore-v<version>` (or use the publish link in the `health` PR comment) to publish via the `dart-lang/tools` publishing workflow.
