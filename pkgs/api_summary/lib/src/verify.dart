// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:path/path.dart' as p;
import 'package:yaml_edit/yaml_edit.dart';

import '../api_summary.dart';
import 'doc_references.dart';
import 'extensions.dart';
import 'package_summary.dart';

/// Supported serialization formats for [ApiSummary].
enum ApiSummaryFormat {
  /// Human-readable text summary (`api.txt`).
  text('api.txt'),

  /// Pretty-printed JSON summary (`api.json`).
  json('api.json'),

  /// YAML summary (`api.yaml`).
  yaml('api.yaml');

  const ApiSummaryFormat(this.defaultFileName);

  /// The default golden file name for this format in a package root.
  final String defaultFileName;

  /// Formats [summary] according to this format.
  String format(ApiSummary summary) => switch (this) {
    .text => summary.toString(),
    .json =>
      '${const JsonEncoder.withIndent('  ').convert(summary.toJson())}\n',
    .yaml => () {
      final editor = YamlEditor('');
      editor.update([], summary.toJson());
      return '$editor\n';
    }(),
  };
}

/// Exception thrown by [expectApiSummaryClean] when a package's golden API
/// summary file is missing or out of sync with the package's public API.
final class ApiSummaryVerificationException implements Exception {
  /// A human-readable description of the verification failure, including a
  /// line diff and remediation command.
  final String message;

  /// The path to the golden file that was checked.
  final String goldenFilePath;

  /// The expected content read from [goldenFilePath], or `null` if the file
  /// did not exist.
  final String? expected;

  /// The actual summary generated from the package's current source code.
  final String actual;

  ApiSummaryVerificationException({
    required this.message,
    required this.goldenFilePath,
    required this.actual,
    this.expected,
  });

  @override
  String toString() => 'ApiSummaryVerificationException: $message';
}

/// Verifies that the package's generated [ApiSummary] matches the golden file
/// at [goldenFilePath] (defaults to [ApiSummaryFormat.defaultFileName] inside
/// [packagePath]).
///
/// If [packagePath] is omitted, defaults to [Directory.current].
///
/// Throws an [ApiSummaryVerificationException] if the golden file does not
/// exist, if its contents differ from the generated summary, or (unless
/// [ApiSummaryCustomizer.allowNonPublicTypes] is `true`) if public API
/// signatures expose [ApiDeclarationStatus.nonPublic] types or package-owned
/// types referenced by the primary `package:<pkg>/<pkg>.dart` barrel without
/// being exported by it.
///
/// If [ApiSummaryCustomizer.checkDocReferences] is `true`, also throws if doc
/// comments of declarations exported by that barrel refer to package-owned
/// declarations it does not export.
///
/// Types named only by `@internal` or `@visibleForTesting` declarations and
/// members are not treated as exposed. Types named only by `@experimental`
/// declarations and members of the primary barrel may be exported by another
/// public library instead.
///
/// Because all parameters are optional and named, [expectApiSummaryClean] can
/// be passed directly as a tear-off to `test()`:
/// ```dart
/// import 'package:api_summary/api_summary.dart';
/// import 'package:test/scaffolding.dart';
///
/// void main() {
///   test('api_summary', expectApiSummaryClean);
/// }
/// ```
Future<void> expectApiSummaryClean({
  String? goldenFilePath,
  String? packagePath,
  String? packageName,
  ApiSummaryCustomizer? customizer,
  ApiSummaryFormat format = ApiSummaryFormat.text,
}) async {
  final resolvedPackagePath = p.normalize(
    p.absolute(packagePath ?? Directory.current.path),
  );

  final effectiveGoldenPath = goldenFilePath == null
      ? p.join(resolvedPackagePath, format.defaultFileName)
      : (p.isAbsolute(goldenFilePath)
            ? p.normalize(goldenFilePath)
            : p.normalize(p.join(resolvedPackagePath, goldenFilePath)));

  final (:summary, :analysisContext) = await summarizePackage(
    resolvedPackagePath,
    packageName: packageName,
    customizer: customizer,
  );

  final actualOutput = format.format(summary);
  final errorMessages = [
    if (!(customizer?.allowNonPublicTypes ?? false))
      ?_findUnexposedTypesError(summary),
    if (customizer?.checkDocReferences ?? false)
      ?_docReferencesError(
        summary.name,
        await findUnexportedDocReferences(summary.name, analysisContext),
      ),
  ];
  if (errorMessages.isNotEmpty) {
    throw ApiSummaryVerificationException(
      message: errorMessages.join('\n\n'),
      goldenFilePath: effectiveGoldenPath,
      actual: actualOutput,
    );
  }

  final goldenFile = File(effectiveGoldenPath);

  final displayGoldenPath = p.isWithin(resolvedPackagePath, effectiveGoldenPath)
      ? p.relative(effectiveGoldenPath, from: resolvedPackagePath)
      : effectiveGoldenPath;
  final remediationCommand = _buildRemediationCommand(
    format: format,
    displayGoldenPath: displayGoldenPath,
    customizer: customizer,
  );

  if (!goldenFile.existsSync()) {
    throw ApiSummaryVerificationException(
      message:
          'Golden file "$displayGoldenPath" does not exist at '
          '"$effectiveGoldenPath".\n'
          'To generate it, run:\n'
          '  $remediationCommand',
      goldenFilePath: effectiveGoldenPath,
      actual: actualOutput,
    );
  }

  final expectedRaw = goldenFile.readAsStringSync();
  final expectedLines = LineSplitter.split(expectedRaw).toList();
  final actualLines = LineSplitter.split(actualOutput).toList();

  if (!_linesEqual(expectedLines, actualLines)) {
    final diff = _buildLineDiff(expectedLines, actualLines);
    throw ApiSummaryVerificationException(
      message:
          '"$displayGoldenPath" does not match the current public API of '
          'package "${summary.name}".\n\n'
          '$diff\n\n'
          'To update the golden file, run:\n'
          '  $remediationCommand',
      goldenFilePath: effectiveGoldenPath,
      expected: expectedRaw,
      actual: actualOutput,
    );
  }
}

/// Builds the CLI command shown in failure messages to regenerate or update
/// the golden file at [displayGoldenPath].
///
/// Uses `--write` when [displayGoldenPath] matches [format]'s
/// [ApiSummaryFormat.defaultFileName], and `--output=<path>` otherwise.
///
/// Includes the flags matching [customizer]'s output options so the command
/// regenerates a golden file that passes verification.
String _buildRemediationCommand({
  required ApiSummaryFormat format,
  required String displayGoldenPath,
  ApiSummaryCustomizer? customizer,
}) => [
  'dart run api_summary',
  if (customizer?.omitConstantValues ?? false) '--omit-constant-values',
  if (customizer?.omitDependencyConstraints ?? false)
    '--omit-dependency-constraints',
  if (displayGoldenPath == format.defaultFileName) ...[
    '--write',
    if (format != .text) '--format=${format.name}',
  ] else ...[
    if (format != .text) '--format=${format.name}',
    '--output=$displayGoldenPath',
  ],
].join(' ');

/// Whether [a] and [b] contain identical lines in the same order.
bool _linesEqual(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Formats a compact unified-style diff of the first differing span between
/// [expected] and [actual].
///
/// Strips matching leading and trailing lines, emits a 1-based
/// `@@ line <N> @@` header at the start of the divergence, and lists up to
/// 20 removed (`-`) and 20 added (`+`) lines before summarizing any
/// remaining lines.
String _buildLineDiff(List<String> expected, List<String> actual) {
  var prefix = 0;
  final minLen = expected.length < actual.length
      ? expected.length
      : actual.length;
  while (prefix < minLen && expected[prefix] == actual[prefix]) {
    prefix++;
  }

  var expectedSuffix = expected.length;
  var actualSuffix = actual.length;
  while (expectedSuffix > prefix &&
      actualSuffix > prefix &&
      expected[expectedSuffix - 1] == actual[actualSuffix - 1]) {
    expectedSuffix--;
    actualSuffix--;
  }

  final buffer = StringBuffer();
  buffer.writeln('@@ line ${prefix + 1} @@');

  const maxLinesShown = 20;
  final removedCount = expectedSuffix - prefix;
  for (var i = 0; i < removedCount && i < maxLinesShown; i++) {
    buffer.writeln('- ${expected[prefix + i]}');
  }
  if (removedCount > maxLinesShown) {
    buffer.writeln('... (${removedCount - maxLinesShown} more removed lines)');
  }

  final addedCount = actualSuffix - prefix;
  for (var i = 0; i < addedCount && i < maxLinesShown; i++) {
    buffer.writeln('+ ${actual[prefix + i]}');
  }
  if (addedCount > maxLinesShown) {
    buffer.writeln('... (${addedCount - maxLinesShown} more added lines)');
  }

  return buffer.toString().trimRight();
}

String? _docReferencesError(
  String packageName,
  List<UnexportedDocReference> references,
) {
  if (references.isEmpty) return null;
  final barrelUri = 'package:$packageName/$packageName.dart';
  final lines = [
    for (final (:name, :libraryUri, :referencedFrom) in references)
      _formatDocReference(name, libraryUri, referencedFrom.sorted()),
  ]..sort();
  return 'Doc comments of declarations exported by "$barrelUri" refer to '
      'package-owned declarations that it does not export. Callers importing '
      'only "$barrelUri" cannot name these declarations:\n'
      '${lines.join('\n')}\n'
      'Export these declarations from "$barrelUri", or bring them into scope '
      'with "@docImport" if the reference to another library is intentional.';
}

String _formatDocReference(
  String name,
  String libraryUri,
  List<String> referencedFrom,
) =>
    '  - $name ($libraryUri, referenced from '
    '${referencedFrom.join(', ')})';

String? _findUnexposedTypesError(ApiSummary summary) {
  final allNonPublics = summary.libraries
      .expand(_libraryDeclarations)
      .where((d) => d.status == .nonPublic)
      .toList();
  final nonPublicKeys = allNonPublics.map(_declarationKey).toSet();

  // A non-public type that is only reachable through `@internal` or
  // `@visibleForTesting` signatures is not exposed to callers. A type that no
  // modeled signature reaches is still reported.
  final reachable = _reachableTypeKeys(summary);
  final exposed = _reachableTypeKeys(summary, include: _isUnrestricted);
  final nonPublics = [
    for (final d in allNonPublics)
      if (exposed.contains(_declarationKey(d)) ||
          !reachable.contains(_declarationKey(d)))
        d,
  ];

  final sections = <String>[];
  if (nonPublics.isNotEmpty) {
    final lines = [
      for (final d in nonPublics) '  - ${d.name} (${d.locationUri})',
    ]..sort();
    sections.add(
      'The package exposes the following non-public types in its API '
      'signatures. These types are either from "lib/src/" or unexported '
      'libraries, making them unusable by callers:\n'
      '${lines.join('\n')}\n'
      'Ensure all types used in public signatures are exported by the '
      'package (or opt out via '
      'ApiSummaryCustomizer(allowNonPublicTypes: true) or '
      '--allow-non-public-types).',
    );
  }

  final primaryLib = summary.libraries.firstWhereOrNull(
    (l) => Uri.parse(l.uri).isPrimaryPublicLibOf(summary.name),
  );
  if (primaryLib != null) {
    final unexportedLines = _findUnexportedPrimaryBarrelLines(
      summary,
      primaryLib,
      nonPublicKeys,
    );
    if (unexportedLines.isNotEmpty) {
      sections.add(
        'The primary barrel "${primaryLib.uri}" exposes package-owned types '
        'in its public API signatures that it does not export. Callers '
        'importing only "${primaryLib.uri}" cannot name these types:\n'
        '${unexportedLines.join('\n')}\n'
        'Export these types from "${primaryLib.uri}" (or opt out via '
        'ApiSummaryCustomizer(allowNonPublicTypes: true) or '
        '--allow-non-public-types).',
      );
    }
  }

  return sections.isEmpty ? null : sections.join('\n\n');
}

List<String> _findUnexportedPrimaryBarrelLines(
  ApiSummary summary,
  ApiLibrary primaryLib,
  Set<String> excludedKeys,
) {
  final declarations = _libraryDeclarations(primaryLib).toList();
  final primaryExportedKeys = declarations.map(_declarationKey).toSet();
  final exportingLibraries = _siblingExportingLibraries(
    summary.libraries,
    primaryLib.uri,
  );

  // A type named only by `@experimental` signatures may be exported by a
  // sibling entry point instead, so that a stable barrel is not forced to
  // export experimental types.
  final stableKeys = {
    for (final type in _signatureTypes(declarations, _isStable))
      '${type.libraryUri}#${type.name}',
  };

  final seenKeys = <String>{};
  final lines = <String>[];
  for (final type in _signatureTypes(declarations, _isUnrestricted)) {
    final libraryUri = type.libraryUri;
    if (libraryUri == null) continue;
    final key = '$libraryUri#${type.name}';
    if (!seenKeys.add(key) ||
        primaryExportedKeys.contains(key) ||
        excludedKeys.contains(key) ||
        !Uri.parse(libraryUri).isIn(summary.name)) {
      continue;
    }
    if (!stableKeys.contains(key) && exportingLibraries.containsKey(key)) {
      continue;
    }
    lines.add(
      _formatUnexportedBarrelType(
        type.name,
        libraryUri,
        exportingLibraries[key],
      ),
    );
  }
  return lines..sort();
}

Map<String, List<String>> _siblingExportingLibraries(
  List<ApiLibrary> libraries,
  String primaryUri,
) {
  final result = <String, List<String>>{};
  for (final lib in libraries) {
    if (!lib.isPublicEntryPoint || lib.uri == primaryUri) continue;
    for (final decl in _libraryDeclarations(lib)) {
      (result[_declarationKey(decl)] ??= []).add(lib.uri);
    }
  }
  return result;
}

String _formatUnexportedBarrelType(
  String name,
  String libraryUri,
  List<String>? siblings,
) {
  final otherExports = siblings?.where((s) => s != libraryUri).toList();
  if (otherExports != null && otherExports.isNotEmpty) {
    return '  - $name ($libraryUri, exported by ${otherExports.join(', ')})';
  }
  return '  - $name ($libraryUri)';
}

String _declarationKey(ApiDeclaration declaration) =>
    '${declaration.locationUri}#${declaration.name}';

Iterable<ApiDeclaration> _libraryDeclarations(ApiLibrary library) sync* {
  yield* library.classes;
  yield* library.enums;
  yield* library.mixins;
  yield* library.extensions;
  yield* library.extensionTypes;
  yield* library.functions;
  yield* library.typeAliases;
}

/// Decides from its facets whether a signature takes part in a check.
typedef _FacetFilter = bool Function(Set<ApiFacet> facets);

bool _includeAll(Set<ApiFacet> _) => true;

bool _hasAnyContract(Set<ApiFacet> facets, Set<MetaContract> contracts) =>
    facets.whereType<MetaContractFacet>().any(
      (f) => f.contracts.any(contracts.contains),
    );

/// Whether [facets] carry neither `@internal` nor `@visibleForTesting`.
bool _isUnrestricted(Set<ApiFacet> facets) =>
    !_hasAnyContract(facets, const {.internal, .visibleForTesting});

/// Whether [facets] are unrestricted and not `@experimental`.
bool _isStable(Set<ApiFacet> facets) =>
    _isUnrestricted(facets) && !_hasAnyContract(facets, const {.experimental});

/// The interface types named by the signatures of [declarations], skipping
/// declarations and members rejected by [include].
Iterable<ApiInterfaceType> _signatureTypes(
  Iterable<ApiDeclaration> declarations,
  _FacetFilter include,
) => declarations
    .where((d) => include(d.facets))
    .expand((d) => _referencedInterfaceTypes(d, include: include));

/// The `libraryUri#name` keys of every type reachable from the signatures of
/// public declarations accepted by [include], following the signatures of
/// non-public declarations transitively.
Set<String> _reachableTypeKeys(
  ApiSummary summary, {
  _FacetFilter include = _includeAll,
}) {
  final declarations = summary.libraries.expand(_libraryDeclarations).toList();
  final nonPublicByKey = {
    for (final d in declarations)
      if (d.status == .nonPublic) _declarationKey(d): d,
  };
  final reached = <String>{};
  final pending = [
    for (final d in declarations)
      if (d.status == .public && include(d.facets)) d,
  ];
  while (pending.isNotEmpty) {
    final declaration = pending.removeLast();
    for (final type in _referencedInterfaceTypes(
      declaration,
      include: include,
    )) {
      final key = '${type.libraryUri}#${type.name}';
      if (!reached.add(key)) continue;
      if (nonPublicByKey[key] case final next?) pending.add(next);
    }
  }
  return reached;
}

Iterable<ApiInterfaceType> _referencedInterfaceTypes(
  ApiDeclaration declaration, {
  _FacetFilter include = _includeAll,
}) sync* {
  yield* _declarationTypes(
    declaration,
    include: include,
  ).expand(_nestedInterfaceTypes);
  if (declaration case ApiClass(
    :final locationUri?,
    :final immediateSubtypes,
  )) {
    for (final sub in immediateSubtypes) {
      yield ApiInterfaceType(
        name: sub,
        libraryUri: locationUri,
        typeArguments: const [],
        isNullable: false,
      );
    }
  }
}

/// The types named directly by the signature of [declaration], skipping
/// members rejected by [include].
Iterable<ApiType> _declarationTypes(
  ApiDeclaration declaration, {
  _FacetFilter include = _includeAll,
}) sync* {
  switch (declaration) {
    case ApiClass():
      yield* declaration.typeParameters.values.nonNulls;
      if (declaration.supertype case final supertype?) yield supertype;
      yield* declaration.interfaces;
      yield* declaration.mixins;
      yield* declaration.superclassConstraints;
      for (final member in [
        ...declaration.constructors,
        ...declaration.methods,
      ].where((m) => include(m.facets))) {
        yield* _declarationTypes(member);
      }
    case ApiExtension():
      yield* declaration.typeParameters.values.nonNulls;
      yield declaration.extendedType;
      for (final method in declaration.methods.where(
        (m) => include(m.facets),
      )) {
        yield* _declarationTypes(method);
      }
    case ApiExtensionType():
      yield* declaration.typeParameters.values.nonNulls;
      yield* declaration.interfaces;
      for (final member in [
        ...declaration.constructors,
        ...declaration.methods,
      ].where((m) => include(m.facets))) {
        yield* _declarationTypes(member);
      }
    case ApiExecutable():
      yield* declaration.typeParameters.values.nonNulls;
      yield declaration.returnType;
      for (final parameter in declaration.parameters) {
        yield parameter.type;
      }
    case ApiTypeAlias():
      yield* declaration.typeParameters.values.nonNulls;
      yield declaration.aliasedType;
  }
}

Iterable<ApiInterfaceType> _nestedInterfaceTypes(ApiType type) sync* {
  switch (type) {
    case ApiDynamicType() || ApiVoidType() || ApiTypeParameterType():
      return;
    case ApiInterfaceType():
      yield type;
      for (final arg in type.typeArguments) {
        yield* _nestedInterfaceTypes(arg);
      }
    case ApiRecordType():
      for (final field in type.positionalFields) {
        yield* _nestedInterfaceTypes(field);
      }
      for (final field in type.namedFields) {
        yield* _nestedInterfaceTypes(field.type);
      }
    case ApiFunctionType():
      yield* _nestedInterfaceTypes(type.returnType);
      for (final bound in type.typeParameters.values.nonNulls) {
        yield* _nestedInterfaceTypes(bound);
      }
      for (final parameter in type.parameters) {
        yield* _nestedInterfaceTypes(parameter.type);
      }
  }
}
