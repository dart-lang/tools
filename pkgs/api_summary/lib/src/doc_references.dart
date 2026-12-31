// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

/// @docImport 'api_summary_customizer.dart';
library;

import 'package:analyzer/dart/analysis/analysis_context.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/analysis/session.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/doc_comment.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/dart/element/element.dart';

import 'extensions.dart';

/// A package-owned declaration that the primary barrel's doc comments refer to
/// without the barrel exporting it.
typedef UnexportedDocReference = ({
  /// The name of the referenced top-level declaration.
  String name,

  /// The library that declares [name].
  String libraryUri,

  /// The documented declarations that refer to [name], such as `Client.query`.
  Set<String> referencedFrom,
});

/// Finds references in the doc comments of declarations exported by
/// `package:<packageName>/<packageName>.dart` to public declarations of the
/// same package which that library does not export.
///
/// Doc comments of `@internal` and `@visibleForTesting` declarations and
/// members are skipped, as are references to names that the documented library
/// brings into scope with `@docImport`.
///
/// Implements [ApiSummaryCustomizer.checkDocReferences].
Future<List<UnexportedDocReference>> findUnexportedDocReferences(
  String packageName,
  AnalysisContext context,
) async {
  final session = context.currentSession;
  final barrel = await session.getLibraryByUri(
    'package:$packageName/$packageName.dart',
  );
  if (barrel is! LibraryElementResult) return const [];

  final exported = {
    for (final element in barrel.element.exportNamespace.definedNames2.values)
      _declared(element),
  };
  final declaringLibraries = {
    for (final element in exported)
      if (element.library case final library?
          when library.uri.isIn(packageName))
        library,
  };

  final result = <Element, UnexportedDocReference>{};
  for (final library in declaringLibraries) {
    final resolved = await session.getResolvedLibraryByElement(library);
    if (resolved is! ResolvedLibraryResult) continue;
    final docImported = {
      for (final unit in resolved.units)
        ...await _docImportedElements(session, unit),
    };
    final visitor = _CommentReferenceCollector();
    for (final unit in resolved.units) {
      unit.unit.accept(visitor);
    }
    for (final (:comment, :reference) in visitor.references) {
      final referenced = _namedTopLevelElement(reference.expression);
      if (referenced == null) continue;
      final Element(:name, :library) = referenced;
      if (name == null ||
          library == null ||
          !library.uri.isIn(packageName) ||
          referenced.isPrivate ||
          exported.contains(referenced) ||
          docImported.contains(referenced)) {
        continue;
      }
      for (final documented in _documentedElements(comment.parent)) {
        final documentedName = _publicName(documented, exported);
        if (documentedName == null) continue;
        final entry = result[referenced] ??= (
          name: name,
          libraryUri: '${library.uri}',
          referencedFrom: {},
        );
        entry.referencedFrom.add(documentedName);
      }
    }
  }
  return result.values.toList();
}

/// The elements that the `@docImport`s of [unit] bring into scope.
Future<Set<Element>> _docImportedElements(
  AnalysisSession session,
  ResolvedUnitResult unit,
) async {
  final result = <Element>{};
  for (final directive in unit.unit.directives) {
    for (final docImport
        in directive.documentationComment?.docImports ?? const <DocImport>[]) {
      // Not all supported analyzer versions set `ImportDirective.libraryImport`
      // for `@docImport`s, so look up the library by its URI.
      final ImportDirective(:uri, :combinators) = docImport.import;
      final uriString = uri.stringValue;
      if (uriString == null || uriString.isEmpty) continue;
      final relativeUri = Uri.tryParse(uriString);
      if (relativeUri == null) continue;
      final library = await session.getLibraryByUri(
        '${unit.uri.resolveUri(relativeUri)}',
      );
      if (library is! LibraryElementResult) continue;
      final names = library.element.exportNamespace.definedNames2;
      for (final MapEntry(key: name, value: element) in names.entries) {
        final combinatorName = name.endsWith('=')
            ? name.substring(0, name.length - 1)
            : name;
        if (combinators.every((c) => _allows(c, combinatorName))) {
          result.add(_declared(element));
        }
      }
    }
  }
  return result;
}

bool _allows(Combinator combinator, String name) => switch (combinator) {
  ShowCombinator(:final shownNames) => shownNames.any((n) => n.name == name),
  HideCombinator(:final hiddenNames) => !hiddenNames.any((n) => n.name == name),
};

/// Maps the getter and setter of a variable to the variable itself, so that
/// they compare equal.
Element _declared(Element element) => switch (element) {
  PropertyAccessorElement(:final variable) => variable,
  _ => element,
};

/// The top-level element that a reader has to find to follow a doc reference,
/// such as `Foo` for `[Foo]`, `[Foo.bar]`, `[Foo.new]` and `[prefix.Foo]`.
///
/// Returns `null` for names that are looked up in the documented declaration,
/// such as its parameters and (inherited) members.
Element? _namedTopLevelElement(CommentReferableExpression expression) {
  final element = switch (expression) {
    SimpleIdentifier(:final element) => switch (element) {
      // `[new Foo]`, which only older analyzer versions resolve.
      ConstructorElement(:final enclosingElement) => enclosingElement,
      _ => element,
    },
    PrefixedIdentifier(
      prefix: SimpleIdentifier(element: PrefixElement()),
      :final identifier,
    ) =>
      identifier.element,
    PrefixedIdentifier(:final prefix) => prefix.element,
    PropertyAccess(target: PrefixedIdentifier(:final identifier)) =>
      identifier.element,
    _ => null,
  };
  if (element == null || element is PrefixElement) return null;
  if (element.enclosingElement is! LibraryElement) return null;
  return _declared(element);
}

/// The elements declared by [node], which has a doc comment.
Iterable<Element> _documentedElements(AstNode? node) => switch (node) {
  TopLevelVariableDeclaration(:final variables) ||
  FieldDeclaration(fields: final variables) => [
    for (final variable in variables.variables)
      ?variable.declaredFragment?.element,
  ],
  // The representation field of an extension type.
  FormalParameter(
    parent: FormalParameterList(parent: PrimaryConstructorDeclaration()),
    :final declaredFragment?,
  ) =>
    switch (declaredFragment.element) {
      FieldFormalParameterElement(:final field?) => [field],
      _ => const [],
    },
  Declaration(:final declaredFragment?) => [declaredFragment.element],
  _ => const [],
};

/// The name to report for [element], or `null` if it is not a declaration in
/// [exported] or a public member of one.
String? _publicName(Element element, Set<Element> exported) {
  if (!_isUnrestricted(element)) return null;
  final enclosing = element.enclosingElement;
  if (enclosing is InstanceElement) {
    return exported.contains(enclosing) && _isUnrestricted(enclosing)
        ? '${enclosing.name}.${element.name}'
        : null;
  }
  return exported.contains(_declared(element)) ? element.name : null;
}

bool _isUnrestricted(Element element) =>
    !element.isPrivate &&
    !element.metadata.hasInternal &&
    !element.metadata.hasVisibleForTesting;

final class _CommentReferenceCollector extends RecursiveAstVisitor<void> {
  final references = <({Comment comment, CommentReference reference})>[];

  @override
  void visitComment(Comment node) {
    for (final reference in node.references) {
      _collect(node, reference);
    }
  }

  void _collect(Comment comment, AstNode node) {
    if (node is CommentReference) {
      references.add((comment: comment, reference: node));
    }
    if (node.beginToken == node.endToken) return;

    // Only the V2 AST includes references inside type arguments.
    // Older analyzers don't have childEntities2.
    final Iterable<Object> children;
    try {
      children = (node as dynamic).childEntities2 as Iterable<Object>;
      // ignore: avoid_catching_errors
    } on NoSuchMethodError {
      return;
    }
    for (final child in children.whereType<AstNode>()) {
      _collect(comment, child);
    }
  }
}
