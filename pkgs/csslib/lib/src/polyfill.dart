// Copyright (c) 2013, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

part of '../parser.dart';

/// CSS polyfill emits CSS to be understood by older parsers that which do not
/// understand (var, calc, etc.).
class PolyFill {
  final Messages _messages;
  Map<String, VarDefinition> _allVarDefinitions = <String, VarDefinition>{};

  Set<StyleSheet> allStyleSheets = <StyleSheet>{};

  /// [_pseudoElements] list of known pseudo attributes found in HTML, any
  /// CSS pseudo-elements 'name::custom-element' is mapped to the manged name
  /// associated with the pseudo-element key.
  PolyFill(this._messages);

  /// Run the analyzer on every file that is a style sheet or any component that
  /// has a style tag.
  void process(StyleSheet styleSheet, {List<StyleSheet>? includes}) {
    if (includes != null) {
      processVarDefinitions(includes);
    }
    processVars(styleSheet);

    // Remove all var definitions for this style sheet.
    _RemoveVarDefinitions().visitTree(styleSheet);
  }

  /// Process all includes looking for var definitions.
  void processVarDefinitions(List<StyleSheet> includes) {
    for (var include in includes) {
      _allVarDefinitions = (_VarDefinitionsIncludes(_allVarDefinitions)
            ..visitTree(include))
          .varDefs;
    }
  }

  void processVars(StyleSheet styleSheet) {
    _VarDefAndUsage(_messages, _allVarDefinitions).visitTree(styleSheet);
  }
}

/// Build list of all var definitions in all includes.
class _VarDefinitionsIncludes extends Visitor {
  final Map<String, VarDefinition> varDefs;

  _VarDefinitionsIncludes(this.varDefs);

  @override
  void visitTree(StyleSheet tree) {
    visitStyleSheet(tree);
  }

  @override
  void visitVarDefinition(VarDefinition node) {
    // Replace with latest variable definition.
    varDefs[node.definedName] = node;
    super.visitVarDefinition(node);
  }

  @override
  void visitVarDefinitionDirective(VarDefinitionDirective node) {
    visitVarDefinition(node.def);
  }
}

/// Find var- definitions in a style sheet.
/// [found] list of known definitions.
class _VarDefAndUsage extends Visitor {
  final Messages _messages;
  final Map<String, VarDefinition> _knownVarDefs;

  VarDefinition? currVarDefinition;

  /// Names of the variables whose values are being substituted.
  final _resolving = <String>{};

  /// Nesting of [_resolve] calls.
  int _depth = 0;

  /// Number of substituted expressions in the outermost [Expressions].
  int _expansions = 0;

  _VarDefAndUsage(this._messages, this._knownVarDefs);

  @override
  void visitTree(StyleSheet tree) {
    visitStyleSheet(tree);
  }

  @override
  void visitVarDefinition(VarDefinition node) {
    // Replace with latest variable definition.
    currVarDefinition = node;

    _knownVarDefs[node.definedName] = node;

    super.visitVarDefinition(node);

    currVarDefinition = null;
  }

  @override
  void visitVarDefinitionDirective(VarDefinitionDirective node) {
    visitVarDefinition(node.def);
  }

  @override
  void visitExpressions(Expressions node) {
    if (_depth == 0) _expansions = 0;
    final resolved = _resolve(node.expressions);
    node.expressions
      ..clear()
      ..addAll(resolved);
  }

  /// Returns [expressions] with each `var()` replaced by its value.
  ///
  /// A `var()` is replaced by a copy of the value of its definition. If it has
  /// no definition, or refers to a variable that is being defined or
  /// substituted, it is replaced by its default values, or removed if it has
  /// none.
  List<Expression> _resolve(List<Expression> expressions) {
    if (_depth >= _Parser._maxNestingDepth) {
      _messages.error('Circular or too deep var() resolution',
          expressions.firstOrNull?.span);
      return [];
    }
    _depth++;
    final result = <Expression>[];
    for (final expr in expressions) {
      if (_resolving.isNotEmpty) _expansions++;
      if (expr is! VarUsage || (currVarDefinition?.badUsage ?? false)) {
        // Resolves any var() in the arguments of a function.
        expr.visit(this);
        result.add(expr);
        continue;
      }
      var def = _knownVarDefs[expr.name];
      if (def == currVarDefinition) def = null;
      if (def != null && !def.badUsage && !_resolving.contains(expr.name)) {
        final value = def.expression;
        if (value is! Expressions) {
          result.add(expr);
        } else if (_resolving.length >= _maxExpansionDepth) {
          _messages.error('Circular or too deep var() resolution', expr.span);
        } else if (_expansions >= _maxExpansions) {
          _messages.error('Maximum var() expansion size reached', expr.span);
        } else {
          _resolving.add(expr.name);
          result
              .addAll(_resolve([for (final e in value.expressions) e.clone()]));
          _resolving.remove(expr.name);
        }
      } else if (expr.defaultValues.isNotEmpty) {
        result.addAll(_resolve(expr.defaultValues));
      } else {
        // Remove var usage that points at an undefined definition.
        currVarDefinition?.badUsage = true;
        if (def == null && _resolving.isEmpty) {
          _messages.warning('Variable is not defined.', expr.span);
        }
      }
    }
    _depth--;
    return result;
  }
}

/// Remove all var definitions.
class _RemoveVarDefinitions extends Visitor {
  @override
  void visitTree(StyleSheet tree) {
    visitStyleSheet(tree);
  }

  @override
  void visitStyleSheet(StyleSheet ss) {
    ss.topLevels.removeWhere((e) => e is VarDefinitionDirective);
    super.visitStyleSheet(ss);
  }

  @override
  void visitDeclarationGroup(DeclarationGroup node) {
    node.declarations.removeWhere((e) => e is VarDefinition);
    super.visitDeclarationGroup(node);
  }
}
