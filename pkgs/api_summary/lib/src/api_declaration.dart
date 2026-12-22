// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'package:collection/collection.dart';

import 'api_facet.dart';
import 'api_type.dart';
import 'json_utils.dart';
import 'member_sorting.dart';
import 'text_renderer.dart';
import 'uri_sorting.dart';

/// The exposure status of an API declaration within the summarized package.
enum ApiDeclarationStatus {
  /// The declaration is part of the public API of the package.
  public,

  /// The declaration is from an external package or SDK library referenced
  /// by the public API.
  referenced,

  /// The declaration is internal (non-public) but reachable through public
  /// API signatures.
  nonPublic,
}

/// The specific kind of executable member declaration.
enum ApiExecutableKind { getter, setter, method, constructor, function }

/// Modifiers that define the inheritance, implementation, or instantiation
/// capabilities of a class or mixin.
enum ApiClassModifier {
  isSealed('sealed'),
  isAbstract('abstract'),
  isBase('base'),
  isMixin('mixin'),
  isInterface('interface'),
  isFinal('final');

  final String jsonName;
  const ApiClassModifier(this.jsonName);

  static ApiClassModifier parse(String value) =>
      values.firstWhere((e) => e.jsonName == value);
}

/// A canonical summary of the public API of a package.
///
/// This serves as the root model object containing the [name] of the package
/// and the collection of [libraries] that make up its public API surface.
final class ApiSummary {
  final String name;

  /// The SDK and platform environment constraints of the package, mapping
  /// environment names (such as 'sdk' or 'flutter') to their version
  /// constraints.
  final Map<String, String> environment;

  /// The direct runtime package dependencies of the package whose declarations
  /// or types are referenced in the public API, mapping package names to their
  /// version constraints or dependency descriptors.
  final Map<String, String> dependencies;

  /// The executables exposed by the package, mapping executable names to
  /// their target script paths within `bin/`.
  final Map<String, String?> executables;

  final List<ApiLibrary> libraries;

  ApiSummary({
    required this.name,
    Map<String, String>? environment,
    Map<String, String>? dependencies,
    Map<String, String?>? executables,
    required List<ApiLibrary> libraries,
  }) : environment = _sortedUnmodifiableMap(environment),
       dependencies = _sortedUnmodifiableMap(dependencies),
       executables = _sortedUnmodifiableMap(executables),
       libraries = libraries.isEmpty
           ? const []
           : List.unmodifiable(libraries.sortedByUri(name));

  factory ApiSummary.fromJson(Map<String, dynamic> json) => ApiSummary(
    name: json['name'] as String,
    environment: (json['environment'] as Map<String, dynamic>?)?.map(
      (k, v) => MapEntry(k, v as String),
    ),
    dependencies: (json['dependencies'] as Map<String, dynamic>?)?.map(
      (k, v) => MapEntry(k, v as String),
    ),
    executables: (json['executables'] as Map<String, dynamic>?)?.map(
      (k, v) => MapEntry(k, v as String?),
    ),
    libraries: parseList(json, 'libraries', ApiLibrary.fromJson),
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    if (environment.isNotEmpty) 'environment': environment,
    if (dependencies.isNotEmpty) 'dependencies': dependencies,
    if (executables.isNotEmpty) 'executables': executables,
    'libraries': libraries.map((e) => e.toJson()).toList(),
  };

  @override
  String toString() => renderTextSummary(this);
}

Map<String, V> _sortedUnmodifiableMap<V>(Map<String, V>? source) =>
    source == null || source.isEmpty
    ? const {}
    : Map.unmodifiable(
        Map.fromEntries(
          source.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
        ),
      );

List<T> _sortedDeclarationsByName<T extends ApiDeclaration>(List<T> items) =>
    items.isEmpty ? const [] : List.unmodifiable(items.sortedBy((e) => e.name));

List<ApiExecutable> _sortedExecutables(
  List<ApiExecutable> items, {
  bool isInstance = false,
  bool isTopLevel = false,
}) => items.isEmpty
    ? const []
    : List.unmodifiable(
        items.sortedBy(
          (e) => MemberSortKey.fromDeclaration(
            e,
            isInstance: isInstance,
            isTopLevel: isTopLevel,
          ),
        ),
      );

/// A summary of the declarations exposed by a single library within a package.
final class ApiLibrary {
  final String uri;
  final bool isPublicEntryPoint;
  final List<ApiClass> classes;
  final List<ApiClass> enums;
  final List<ApiClass> mixins;
  final List<ApiExtension> extensions;
  final List<ApiExtensionType> extensionTypes;
  final List<ApiExecutable> functions;
  final List<ApiTypeAlias> typeAliases;
  final Set<ApiFacet> facets;

  ApiLibrary({
    required this.uri,
    required this.isPublicEntryPoint,
    required List<ApiClass> classes,
    required List<ApiClass> enums,
    required List<ApiClass> mixins,
    required List<ApiExtension> extensions,
    required List<ApiExtensionType> extensionTypes,
    required List<ApiExecutable> functions,
    required List<ApiTypeAlias> typeAliases,
    Iterable<ApiFacet> facets = const [],
  }) : classes = _sortedDeclarationsByName(classes),
       enums = _sortedDeclarationsByName(enums),
       mixins = _sortedDeclarationsByName(mixins),
       extensions = _sortedDeclarationsByName(extensions),
       extensionTypes = _sortedDeclarationsByName(extensionTypes),
       functions = _sortedExecutables(functions, isTopLevel: true),
       typeAliases = _sortedDeclarationsByName(typeAliases),
       facets = facets.isEmpty ? const {} : Set.unmodifiable(facets.sorted());

  factory ApiLibrary.fromJson(Map<String, dynamic> json) => ApiLibrary(
    uri: json['uri'] as String,
    isPublicEntryPoint: json['isPublicEntryPoint'] as bool,
    classes: parseList(json, 'classes', ApiClass.fromJson),
    enums: parseList(json, 'enums', ApiClass.fromJson),
    mixins: parseList(json, 'mixins', ApiClass.fromJson),
    extensions: parseList(json, 'extensions', ApiExtension.fromJson),
    extensionTypes: parseList(
      json,
      'extensionTypes',
      ApiExtensionType.fromJson,
    ),
    functions: parseList(json, 'functions', ApiExecutable.fromJson),
    typeAliases: parseList(json, 'typeAliases', ApiTypeAlias.fromJson),
    facets: parseList(json, 'facets', ApiFacet.fromJson),
  );

  Map<String, dynamic> toJson() => {
    'uri': uri,
    'isPublicEntryPoint': isPublicEntryPoint,
    if (classes.isNotEmpty) 'classes': classes.map((e) => e.toJson()).toList(),
    if (enums.isNotEmpty) 'enums': enums.map((e) => e.toJson()).toList(),
    if (mixins.isNotEmpty) 'mixins': mixins.map((e) => e.toJson()).toList(),
    if (extensions.isNotEmpty)
      'extensions': extensions.map((e) => e.toJson()).toList(),
    if (extensionTypes.isNotEmpty)
      'extensionTypes': extensionTypes.map((e) => e.toJson()).toList(),
    if (functions.isNotEmpty)
      'functions': functions.map((e) => e.toJson()).toList(),
    if (typeAliases.isNotEmpty)
      'typeAliases': typeAliases.map((e) => e.toJson()).toList(),
    if (facets.isNotEmpty) 'facets': facets.map((e) => e.toJson()).toList(),
  };
}

/// The base class for all API declarations (classes, extensions, methods,
/// aliases) modeled in a package summary.
sealed class ApiDeclaration {
  final String name;
  final String? locationUri;
  final ApiDeclarationStatus status;
  final bool isDeprecated;
  final Set<ApiFacet> facets;

  ApiDeclaration({
    required this.name,
    this.locationUri,
    this.status = ApiDeclarationStatus.public,
    this.isDeprecated = false,
    Iterable<ApiFacet> facets = const [],
  }) : facets = facets.isEmpty ? const {} : Set.unmodifiable(facets.sorted());
}

/// A summary of a Dart class, mixin, or enum declaration.
///
/// Models class modifiers, constructors, methods, type parameters, hierarchy
/// relationships, deprecation status, and other element metadata.
final class ApiClass extends ApiDeclaration {
  final Map<String, ApiType?> typeParameters;
  final ApiType? supertype;
  final List<ApiType> interfaces;
  final List<ApiType> mixins;
  final List<ApiType> superclassConstraints;
  final List<ApiClassModifier> modifiers;

  /// The sorted names of public subtypes on the exhaustiveness frontier of a
  /// `sealed` class ([ApiClassModifier.isSealed]), or empty if this
  /// declaration is not `sealed` or exposes no public subtypes.
  ///
  /// Tracking the public subtype frontier allows consumers and golden reviews
  /// to detect when adding, removing, or renaming a variant alters exhaustive
  /// `switch` statements for external callers, without leaking private or
  /// unexported implementation class names:
  ///
  /// ```dart
  /// // Public API: immediateSubtypes is ['Circle', 'Square'],
  /// // hasNonPublicSubtypes is false.
  /// sealed class Shape {}
  /// final class Circle extends Shape {}
  /// final class Square extends Shape {}
  /// ```
  final List<String> immediateSubtypes;

  /// Whether a `sealed` class ([ApiClassModifier.isSealed]) has any non-public
  /// subtypes not already covered by [immediateSubtypes].
  ///
  /// When `true`, external callers cannot exhaustively `switch` over
  /// [immediateSubtypes] alone without a wildcard (`_`) or `default` branch
  /// (aside from exposing a non-public subtype via a public `typedef`, which
  /// remains classified as non-public because [immediateSubtypes] records only
  /// exported interface declarations). Recording this boolean captures that
  /// exhaustiveness constraint in the API summary without exposing private or
  /// unexported subtype identifiers:
  ///
  /// ```dart
  /// // Public API: immediateSubtypes is [], hasNonPublicSubtypes is true.
  /// sealed class Token {}
  /// final class _InternalToken extends Token {}
  /// ```
  final bool hasNonPublicSubtypes;

  final List<ApiExecutable> constructors;
  final List<ApiExecutable> methods;

  ApiClass({
    required super.name,
    super.locationUri,
    super.status,
    required this.typeParameters,
    this.supertype,
    required this.interfaces,
    required this.mixins,
    this.superclassConstraints = const [],
    required this.modifiers,
    List<String> immediateSubtypes = const [],
    this.hasNonPublicSubtypes = false,
    required List<ApiExecutable> constructors,
    required List<ApiExecutable> methods,
    super.isDeprecated,
    super.facets,
  }) : immediateSubtypes = immediateSubtypes.isEmpty
           ? const []
           : List.unmodifiable(immediateSubtypes.sorted()),
       constructors = _sortedExecutables(constructors, isInstance: true),
       methods = _sortedExecutables(methods, isInstance: true);

  factory ApiClass.fromJson(Map<String, dynamic> json) => ApiClass(
    name: json['name'] as String,
    locationUri: json['locationUri'] as String?,
    status: _parseStatus(json),
    typeParameters: parseTypeParameters(json, 'typeParameters'),
    supertype: json['supertype'] != null
        ? ApiType.fromJson(json['supertype'] as Map<String, dynamic>)
        : null,
    interfaces: parseList(json, 'interfaces', ApiType.fromJson),
    mixins: parseList(json, 'mixins', ApiType.fromJson),
    superclassConstraints: parseList(
      json,
      'superclassConstraints',
      ApiType.fromJson,
    ),
    modifiers: parseStringList(
      json,
      'modifiers',
    ).map(ApiClassModifier.parse).toList(),
    immediateSubtypes: parseStringList(json, 'immediateSubtypes'),
    hasNonPublicSubtypes: json['hasNonPublicSubtypes'] as bool? ?? false,
    constructors: parseList(json, 'constructors', ApiExecutable.fromJson),
    methods: parseList(json, 'methods', ApiExecutable.fromJson),
    isDeprecated: json['isDeprecated'] as bool? ?? false,
    facets: parseList(json, 'facets', ApiFacet.fromJson),
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    if (locationUri != null) 'locationUri': locationUri,
    if (status != ApiDeclarationStatus.public) 'status': status.name,
    if (typeParameters.isNotEmpty)
      'typeParameters': typeParameters.map(
        (key, value) => MapEntry(key, value?.toJson()),
      ),
    if (supertype != null) 'supertype': supertype!.toJson(),
    if (interfaces.isNotEmpty)
      'interfaces': interfaces.map((e) => e.toJson()).toList(),
    if (mixins.isNotEmpty) 'mixins': mixins.map((e) => e.toJson()).toList(),
    if (superclassConstraints.isNotEmpty)
      'superclassConstraints': superclassConstraints
          .map((e) => e.toJson())
          .toList(),
    if (modifiers.isNotEmpty)
      'modifiers': modifiers.map((e) => e.jsonName).toList(),
    if (immediateSubtypes.isNotEmpty) 'immediateSubtypes': immediateSubtypes,
    if (hasNonPublicSubtypes) 'hasNonPublicSubtypes': true,
    if (constructors.isNotEmpty)
      'constructors': constructors.map((e) => e.toJson()).toList(),
    if (methods.isNotEmpty) 'methods': methods.map((e) => e.toJson()).toList(),
    if (isDeprecated) 'isDeprecated': isDeprecated,
    if (facets.isNotEmpty) 'facets': facets.map((e) => e.toJson()).toList(),
  };
}

/// A summary of a Dart extension declaration.
///
/// Models type parameters, the extended type, and extension methods.
final class ApiExtension extends ApiDeclaration {
  final Map<String, ApiType?> typeParameters;
  final ApiType extendedType;
  final List<ApiExecutable> methods;

  ApiExtension({
    required super.name,
    super.locationUri,
    super.status,
    required this.typeParameters,
    required this.extendedType,
    required List<ApiExecutable> methods,
    super.isDeprecated,
    super.facets,
  }) : methods = _sortedExecutables(methods, isInstance: true);

  factory ApiExtension.fromJson(Map<String, dynamic> json) => ApiExtension(
    name: json['name'] as String,
    locationUri: json['locationUri'] as String?,
    status: _parseStatus(json),
    typeParameters: parseTypeParameters(json, 'typeParameters'),
    extendedType: ApiType.fromJson(
      json['extendedType'] as Map<String, dynamic>,
    ),
    methods: parseList(json, 'methods', ApiExecutable.fromJson),
    isDeprecated: json['isDeprecated'] as bool? ?? false,
    facets: parseList(json, 'facets', ApiFacet.fromJson),
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    if (locationUri != null) 'locationUri': locationUri,
    if (status != ApiDeclarationStatus.public) 'status': status.name,
    if (typeParameters.isNotEmpty)
      'typeParameters': {
        for (final entry in typeParameters.entries)
          entry.key: entry.value?.toJson(),
      },
    'extendedType': extendedType.toJson(),
    if (methods.isNotEmpty) 'methods': methods.map((e) => e.toJson()).toList(),
    if (isDeprecated) 'isDeprecated': isDeprecated,
    if (facets.isNotEmpty) 'facets': facets.map((e) => e.toJson()).toList(),
  };
}

/// A summary of a Dart extension type declaration.
///
/// Models the representation type, implemented interfaces, and defined constructors/methods.
final class ApiExtensionType extends ApiDeclaration {
  final Map<String, ApiType?> typeParameters;
  final ApiType representationType;
  final List<ApiType> interfaces;
  final List<ApiExecutable> constructors;
  final List<ApiExecutable> methods;

  ApiExtensionType({
    required super.name,
    super.locationUri,
    super.status,
    required this.typeParameters,
    required this.representationType,
    required this.interfaces,
    required List<ApiExecutable> constructors,
    required List<ApiExecutable> methods,
    super.isDeprecated,
    super.facets,
  }) : constructors = _sortedExecutables(constructors, isInstance: true),
       methods = _sortedExecutables(methods, isInstance: true);

  factory ApiExtensionType.fromJson(Map<String, dynamic> json) =>
      ApiExtensionType(
        name: json['name'] as String,
        locationUri: json['locationUri'] as String?,
        status: _parseStatus(json),
        typeParameters: parseTypeParameters(json, 'typeParameters'),
        representationType: ApiType.fromJson(
          json['representationType'] as Map<String, dynamic>,
        ),
        interfaces: parseList(json, 'interfaces', ApiType.fromJson),
        constructors: parseList(json, 'constructors', ApiExecutable.fromJson),
        methods: parseList(json, 'methods', ApiExecutable.fromJson),
        isDeprecated: json['isDeprecated'] as bool? ?? false,
        facets: parseList(json, 'facets', ApiFacet.fromJson),
      );

  Map<String, dynamic> toJson() => {
    'name': name,
    if (locationUri != null) 'locationUri': locationUri,
    if (status != ApiDeclarationStatus.public) 'status': status.name,
    if (typeParameters.isNotEmpty)
      'typeParameters': {
        for (final entry in typeParameters.entries)
          entry.key: entry.value?.toJson(),
      },
    'representationType': representationType.toJson(),
    if (interfaces.isNotEmpty)
      'interfaces': interfaces.map((e) => e.toJson()).toList(),
    if (constructors.isNotEmpty)
      'constructors': constructors.map((e) => e.toJson()).toList(),
    if (methods.isNotEmpty) 'methods': methods.map((e) => e.toJson()).toList(),
    if (isDeprecated) 'isDeprecated': isDeprecated,
    if (facets.isNotEmpty) 'facets': facets.map((e) => e.toJson()).toList(),
  };
}

/// A summary of an executable member (function, method, constructor, getter,
/// or setter).
///
/// Models signature details such as parameters, return type, type parameters,
/// and modifiers.
final class ApiExecutable extends ApiDeclaration {
  final ApiExecutableKind kind;
  final Map<String, ApiType?> typeParameters;
  final ApiType returnType;
  final List<ApiParameter> parameters;

  /// Whether this executable is a const constructor, field, or top-level
  /// variable.
  final bool isConst;

  /// Whether this executable represents an enum constant.
  final bool isEnumConstant;

  /// The position of the enum constant in the enum declaration (its `index`),
  /// if this executable represents an enum constant.
  ///
  /// Enum constants are sorted by name in the summary, so this is the only
  /// way to detect a reordering of enum values.
  final int? enumIndex;

  /// Whether this executable is an abstract instance method, getter, or
  /// setter (including the accessors of `abstract` fields).
  final bool isAbstract;

  /// Whether this executable is a `factory` constructor.
  final bool isFactory;

  final bool isStatic;

  /// The canonical string representation of the constant value of a `const`
  /// getter, if representable in the public API.
  final String? constantValue;

  ApiExecutable({
    required super.name,
    super.locationUri,
    super.status,
    required this.kind,
    required this.typeParameters,
    required this.returnType,
    required List<ApiParameter> parameters,
    required this.isStatic,
    this.isConst = false,
    this.isEnumConstant = false,
    this.enumIndex,
    this.isAbstract = false,
    this.isFactory = false,
    this.constantValue,
    super.isDeprecated,
    super.facets,
  }) : parameters = canonicalizeParameters(parameters);

  factory ApiExecutable.fromJson(Map<String, dynamic> json) => ApiExecutable(
    name: json['name'] as String,
    locationUri: json['locationUri'] as String?,
    status: _parseStatus(json),
    kind: ApiExecutableKind.values.byName(
      json['kind'] as String? ?? 'function',
    ),
    typeParameters: parseTypeParameters(json, 'typeParameters'),
    returnType: ApiType.fromJson(json['returnType'] as Map<String, dynamic>),
    parameters: parseList(json, 'parameters', ApiParameter.fromJson),
    isStatic: json['isStatic'] as bool? ?? false,
    isConst: json['isConst'] as bool? ?? false,
    isDeprecated: json['isDeprecated'] as bool? ?? false,
    isEnumConstant: json['isEnumConstant'] as bool? ?? false,
    enumIndex: json['enumIndex'] as int?,
    isAbstract: json['isAbstract'] as bool? ?? false,
    isFactory: json['isFactory'] as bool? ?? false,
    constantValue: json['constantValue'] as String?,
    facets: parseList(json, 'facets', ApiFacet.fromJson),
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    if (locationUri != null) 'locationUri': locationUri,
    if (status != ApiDeclarationStatus.public) 'status': status.name,
    'kind': kind.name,
    if (typeParameters.isNotEmpty)
      'typeParameters': {
        for (final entry in typeParameters.entries)
          entry.key: entry.value?.toJson(),
      },
    'returnType': returnType.toJson(),
    if (parameters.isNotEmpty)
      'parameters': parameters.map((e) => e.toJson()).toList(),
    if (isConst) 'isConst': isConst,
    if (constantValue != null) 'constantValue': constantValue,
    if (isDeprecated) 'isDeprecated': isDeprecated,
    if (isEnumConstant) 'isEnumConstant': isEnumConstant,
    if (enumIndex != null) 'enumIndex': enumIndex,
    if (isAbstract) 'isAbstract': isAbstract,
    if (isFactory) 'isFactory': isFactory,
    if (isStatic) 'isStatic': isStatic,
    if (facets.isNotEmpty) 'facets': facets.map((e) => e.toJson()).toList(),
  };
}

/// A summary of a Dart typedef type alias declaration.
///
/// Models type parameters and the aliased target type.
final class ApiTypeAlias extends ApiDeclaration {
  final Map<String, ApiType?> typeParameters;
  final ApiType aliasedType;

  ApiTypeAlias({
    required super.name,
    super.locationUri,
    super.status,
    required this.typeParameters,
    required this.aliasedType,
    super.isDeprecated,
    super.facets,
  });

  factory ApiTypeAlias.fromJson(Map<String, dynamic> json) => ApiTypeAlias(
    name: json['name'] as String,
    locationUri: json['locationUri'] as String?,
    status: _parseStatus(json),
    typeParameters: parseTypeParameters(json, 'typeParameters'),
    aliasedType: ApiType.fromJson(json['aliasedType'] as Map<String, dynamic>),
    isDeprecated: json['isDeprecated'] as bool? ?? false,
    facets: parseList(json, 'facets', ApiFacet.fromJson),
  );

  Map<String, dynamic> toJson() => {
    'name': name,
    if (locationUri != null) 'locationUri': locationUri,
    if (status != ApiDeclarationStatus.public) 'status': status.name,
    if (typeParameters.isNotEmpty)
      'typeParameters': {
        for (final entry in typeParameters.entries)
          entry.key: entry.value?.toJson(),
      },
    'aliasedType': aliasedType.toJson(),
    if (isDeprecated) 'isDeprecated': isDeprecated,
    if (facets.isNotEmpty) 'facets': facets.map((e) => e.toJson()).toList(),
  };
}

ApiDeclarationStatus _parseStatus(Map<String, dynamic> json) =>
    ApiDeclarationStatus.values.byName(json['status'] as String? ?? 'public');
