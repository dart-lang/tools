// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'package:analyzer/dart/element/element.dart';
import 'package:collection/collection.dart';

import 'api_declaration.dart';
import 'api_type.dart';

/// An unmodifiable parameter list preserving positional parameter order
/// followed by named parameters sorted alphabetically by [ApiParameter.name].
List<ApiParameter> canonicalizeParameters(List<ApiParameter> parameters) {
  if (parameters.isEmpty) return const [];
  final positional = <ApiParameter>[];
  final named = <ApiParameter>[];
  for (final param in parameters) {
    if (param.isNamed) {
      named.add(param);
    } else {
      positional.add(param);
    }
  }
  if (named.length > 1) {
    named.sortBy((p) => p.name);
  }
  return List.unmodifiable([...positional, ...named]);
}

/// Element categorization used by [MemberSortKey].
enum MemberCategory {
  enumConstant,
  constructor,
  propertyAccessor,
  topLevelFunctionOrMethod,
  interface,
  extension,
  typeAlias,
}

/// Sort key used to sort elements in the output.
final class MemberSortKey implements Comparable<MemberSortKey> {
  final bool isInstanceMember;
  final MemberCategory category;
  final String name;
  final bool isSetter;
  final int? enumIndex;

  MemberSortKey({
    required this.isInstanceMember,
    required this.category,
    required this.name,
    required this.isSetter,
    this.enumIndex,
  });

  /// The canonical [MemberSortKey] for [element].
  factory MemberSortKey.fromDeclaration(
    ApiDeclaration element, {
    bool isInstance = false,
    bool isTopLevel = false,
  }) => switch (element) {
    ApiClass() || ApiExtensionType() => MemberSortKey(
      isInstanceMember: isInstance,
      category: .interface,
      name: element.name,
      isSetter: false,
    ),
    ApiExtension() => MemberSortKey(
      isInstanceMember: isInstance,
      category: .extension,
      name: element.name,
      isSetter: false,
    ),
    ApiExecutable(:final kind, :final isStatic, :final name) => MemberSortKey(
      isInstanceMember: isInstance && !(isTopLevel || isStatic),
      enumIndex: element.enumIndex,
      category: switch (kind) {
        .getter when element.isEnumConstant => .enumConstant,
        .constructor => .constructor,
        .getter || .setter => .propertyAccessor,
        _ => .topLevelFunctionOrMethod,
      },
      name: kind == .setter && name.endsWith('=')
          ? name.substring(0, name.length - 1)
          : name,
      isSetter: kind == .setter,
    ),
    ApiTypeAlias() => MemberSortKey(
      isInstanceMember: isInstance,
      category: .typeAlias,
      name: element.name,
      isSetter: false,
    ),
  };

  @override
  int compareTo(MemberSortKey other) {
    if ((isInstanceMember ? 1 : 0).compareTo(other.isInstanceMember ? 1 : 0)
        case final value when value != 0) {
      return value;
    }
    if (category.index.compareTo(other.category.index) case final value
        when value != 0) {
      return value;
    }
    if (category == MemberCategory.enumConstant) {
      // Legacy summaries lack indices. Keep those constants in name order.
      final order = (enumIndex ?? -1).compareTo(other.enumIndex ?? -1);
      if (order != 0) return order;
    }
    if (category == MemberCategory.constructor &&
        other.category == MemberCategory.constructor) {
      if (name == 'new') {
        return other.name == 'new' ? 0 : -1;
      } else if (other.name == 'new') {
        return 1;
      }
    }
    if (name.compareTo(other.name) case final value when value != 0) {
      return value;
    }
    return (isSetter ? 1 : 0).compareTo(other.isSetter ? 1 : 0);
  }

  static MemberCategory computeCategory(Element element) => switch (element) {
    ConstructorElement() => MemberCategory.constructor,
    PropertyAccessorElement() => MemberCategory.propertyAccessor,
    TopLevelFunctionElement() => MemberCategory.topLevelFunctionOrMethod,
    MethodElement() => MemberCategory.topLevelFunctionOrMethod,
    InterfaceElement() => MemberCategory.interface,
    ExtensionElement() => MemberCategory.extension,
    TypeAliasElement() => MemberCategory.typeAlias,
    dynamic(:final runtimeType) => throw UnimplementedError(
      'Unexpected element: $runtimeType',
    ),
  };

  static bool computeIsInstanceMember(Element element) =>
      element.enclosingElement is InstanceElement &&
      switch (element) {
        ExecutableElement(:final isStatic) => !isStatic,
        dynamic(:final runtimeType) => throw UnimplementedError(
          'Unexpected element: $runtimeType',
        ),
      };
}
