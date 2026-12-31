[![Build Status](https://github.com/dart-lang/tools/actions/workflows/api_summary.yaml/badge.svg)](https://github.com/dart-lang/tools/actions/workflows/api_summary.yaml)
[![pub package](https://img.shields.io/pub/v/api_summary.svg)](https://pub.dev/packages/api_summary)
[![package publisher](https://img.shields.io/pub/publisher/api_summary.svg)](https://pub.dev/packages/api_summary/publisher)

A library and command-line tool to create a human-readable text summary of the
public API of a Dart package. This is highly suitable for tracking the public
API footprints and ensuring that API modifications are visible during code
reviews (e.g. using `diff` tests).

> [!NOTE]
> For robust breaking change tracking, you should use
> [dart_apitool](https://pub.dev/packages/dart_apitool).

## What Is Summarized

In addition to exported `lib/` libraries and declarations, `api_summary` tracks
the `pubspec.yaml` sections that define a package's external contract with
downstream consumers (`dev_dependencies` are ignored):

* `environment`: SDK (`sdk`, `flutter`) version constraints required to resolve
  and run the package (caret-equivalent ranges normalize to `^x.y.z`).
* `dependencies`: Runtime dependency version constraints for external packages
  whose declarations or types are referenced or re-exported in the public API,
  including transitive re-exports and external typedefs (rendered inline on
  referenced `package:...` library headers in `api.txt`, under `dependencies:`
  when no inline header exists, and under `dependencies` in `api.json` and
  `api.yaml`). Internal-only runtime dependencies that do not appear in the
  public API are omitted.
* `executables`: Public command-line executables exposed via `dart run` or
  `dart install`.

## Command Line Usage

You can use the command-line tool to generate an API summary for any package
containing a `pubspec.yaml` file.

### Installing Globally

Install the executable using `dart install`:

```bash
dart install api_summary
```

Then run the tool:

```bash
api_summary --package-path /path/to/your/package
```

Or, to run against the package in the current working directory, just run:

```bash
api_summary
```

### Running via `dart run`

Alternatively, you can run the executable from within a package directory if
`api_summary` is a dependency:

```bash
dart run api_summary
```

### Options

* `-p, --package-path`: The path to the package directory to summarize
  (defaults to the current working directory).
* `-f, --format`: The output format for the summary (`text`, `json`, or
  `yaml`). Defaults to `text`.
* `-o, --output`: Write the summary to a file path instead of `stdout`
  (relative paths resolve relative to `--package-path`).
* `-w, --write`: Write the summary to the default golden file (`api.txt`,
  `api.json`, or `api.yaml`, based on `--format`) in the package directory.
* `-c, --check`: Verify that the golden file (`api.txt`, `api.json`, or
  `api.yaml`) matches the current public API and exposes no non-public or
  unexported primary-barrel types, exiting with code `1` on failure.
* `--allow-non-public-types`: Allow non-public or unexported primary-barrel
  types when running `--check` (opt-out for legacy packages).
* `--check-doc-references`: Also fail `--check` if doc comments of declarations
  exported by the primary barrel refer to package-owned declarations that it
  does not export.
* `--omit-constant-values`: Omit the values of public constants.
* `--omit-dependency-constraints`: Omit the `pubspec.yaml` constraints of
  dependencies referenced in the public API.
* `-h, --help`: Prints usage instructions.

Note: `--output`, `--write`, and `--check` are mutually exclusive.

## Programmatic Usage

You can also use this package programmatically inside your Dart projects, such
as in automated testing or continuous integration scripts.

Add `api_summary` to your `pubspec.yaml`:

```yaml
dev_dependencies:
  api_summary: ^1.3.0
```

### Basic Example

Call the `apiSummary` function to generate a package's public API
representation:

```dart
import 'package:api_summary/api_summary.dart';

void main() async {
  final summary = await apiSummary('/path/to/package');
  print(summary);
}
```

An executable programmatic example is also available in the
[example/example.dart](example/example.dart) file.

### Customizing the Summary

Pass `ApiSummaryCustomizer` with optional flags, or extend it to customize what
is displayed in the API summary. For example, to include member details for
implicitly exposed non-public types or referenced external types:

```dart
import 'package:api_summary/api_summary.dart';

void main() async {
  final summary = await apiSummary(
    '/path/to/package',
    customizer: const ApiSummaryCustomizer(
      includeImplicitNonPublicMembers: true,
      includeReferencedTypes: true,
    ),
  );
  print(summary);
}
```

Or extend `ApiSummaryCustomizer` for custom element filtering:

```dart
import 'package:api_summary/api_summary.dart';
import 'package:analyzer/dart/element/element.dart';

base class MyCustomizer extends ApiSummaryCustomizer {
  @override
  bool shouldShowDetails(Element element, ApiSummaryContext context) {
    // Exclude elements named 'InternalHelper' from details printout
    if (element.name == 'InternalHelper') {
      return false;
    }
    return super.shouldShowDetails(element, context);
  }
}

void main() async {
  final summary = await apiSummary(
    '/path/to/package',
    customizer: MyCustomizer(),
  );
  print(summary);
}
```

## Golden File / Diff Testing (`expectApiSummaryClean`)

A recommended practice is to verify in a unit test that your package's public
API matches a checked-in `api.txt` golden file.

First, generate `api.txt` in your package root:

```bash
dart run api_summary --write
```

Then wire up `expectApiSummaryClean` as a one-liner in `test/api_test.dart`:

```dart
import 'package:api_summary/api_summary.dart';
import 'package:test/scaffolding.dart';

void main() {
  test('api_summary', expectApiSummaryClean);
}
```

If a developer introduces a breaking change or adds a new public API element,
`expectApiSummaryClean` fails the test with a compact line diff and instructs
them to run `dart run api_summary --write` to update `api.txt`. By default,
`expectApiSummaryClean` also fails if public API signatures reference
non-public `lib/src/` types or package-owned types not exported by the primary
`package:<pkg>/<pkg>.dart` barrel; pass
`ApiSummaryCustomizer(allowNonPublicTypes: true)` to opt out on legacy packages.
Types named only by `@internal` or `@visibleForTesting` declarations and
members are not flagged, and `@experimental` declarations and members of the
primary barrel may name types exported by another public library.

### Doc comment references

Pass `ApiSummaryCustomizer(checkDocReferences: true)` (or
`--check --check-doc-references`) to also fail if the doc comments of
declarations exported by the primary barrel refer to package-owned declarations
that the barrel does not export. This catches, for example, a documented
`Throws [FooException]` where callers can't name `FooException` because the
barrel is missing an `export`.

References to private names are ignored. If a reference to another library of
the package is intentional, bring the name into scope with `@docImport`:

```dart
/// @docImport 'package:my_pkg/my_pkg_io.dart';
library;

/// Handles a request. See [serve] in `my_pkg_io.dart`.
typedef Handler = void Function(Request request);
```

With `analyzer` 14.8.0 or later, the check also covers nested type arguments
such as `FooException` in `[List<FooException>]`. Earlier versions do not
expose these arguments to the check.

This is only a check. Doc comments never affect the golden file.

### Publishing the golden file

`dart pub publish` includes `api.txt` in the published archive by default. Each
published version then carries a record of its public API, so anyone can compare
the API of two versions without checking out the source.

For a package with a large API, the golden file can add noticeably to the size
of the archive. To leave it out, list it in a `.pubignore` file in the package
root:

```
/api.txt
```

If the package root also has a `.gitignore`, copy its rules to `.pubignore`,
because pub [ignores the `.gitignore`][pubignore] in a directory that has a
`.pubignore`. Keep `api.txt` checked in to source control either way.

[pubignore]: https://dart.dev/tools/pub/publishing#what-files-are-published

### Values that change without an API change

By default, `api.txt` records public constant values and the constraints of
dependencies referenced in the public API. If release tooling changes these
routinely (for example a `const version = '1.2.3'` kept in sync with
`pubspec.yaml`, or sibling package constraints in a monorepo), omit them
so releases don't require regenerating the golden file:

```dart
void main() {
  test(
    'api_summary',
    () => expectApiSummaryClean(
      customizer: const ApiSummaryCustomizer(
        omitConstantValues: true,
        omitDependencyConstraints: true,
      ),
    ),
  );
}
```

Pass the matching flags when writing the golden file:

```bash
dart run api_summary --write --omit-constant-values --omit-dependency-constraints
```

On a mismatch, `expectApiSummaryClean` includes these flags in the command it
suggests.
