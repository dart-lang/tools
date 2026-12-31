// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

// ignore_for_file: non_constant_identifier_names

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:api_summary/src/doc_references.dart';
import 'package:test/test.dart';
import 'package:test_reflective_loader/test_reflective_loader.dart';

import 'test_utils.dart';

void main() {
  defineReflectiveSuite(() {
    defineReflectiveTests(DocReferencesTest);
  });
}

@reflectiveTest
class DocReferencesTest extends ApiSummaryTest {
  @override
  bool get addMetaPackageDep => true;

  /// The library that is not exported by the primary barrel.
  static const _other = '''
class Other {
  static int member = 0;
  Other();
  Other.named();
}
int otherVariable = 0;
set onlySetter(int value) {}
void otherFunction() {}
''';

  Future<void> test_allReferenceForms() async {
    expect(
      await _find('''
import 'package:test/other.dart';
import 'package:test/other.dart' as prefixed;

/// [Other]
class ByName {}
/// [Other.member]
class ByMember {}
/// [Other.named]
class ByConstructor {}
/// [Other.new]
class ByNew {}
/// [prefixed.Other]
class ByPrefix {}
/// [prefixed.Other.member]
class ByPrefixedMember {}
/// [otherVariable] and [otherFunction]
class ByTopLevelMember {}
'''),
      {
        'Other': {
          'ByName',
          'ByMember',
          'ByConstructor',
          'ByNew',
          'ByPrefix',
          'ByPrefixedMember',
        },
        'otherVariable': {'ByTopLevelMember'},
        'otherFunction': {'ByTopLevelMember'},
      },
    );
  }

  Future<void> test_typeArguments() async {
    final unit = parseString(content: '/// [List<int>]\nclass C {}').unit;
    final comment = unit.declarations.single.documentationComment!;
    if (!comment.references.any((r) => r.endToken.lexeme == '>')) {
      markTestSkipped('This analyzer does not parse doc type arguments.');
      return;
    }

    expect(
      await _find('''
import 'package:test/other.dart';
import 'package:test/other.dart' as p;

/// [List<Other>]
class Direct {}
/// [Map<String, List<p.Other>>]
class Nested {}
'''),
      {
        'Other': {'Direct', 'Nested'},
      },
    );
  }

  Future<void> test_allDocumentedDeclarations() async {
    expect(
      await _find('''
import 'package:test/other.dart';

class C {
  /// [Other]
  int field = 0;
  /// [Other]
  C();
  /// [Other]
  C.named();
  /// [Other]
  int get getter => 0;
  /// [Other]
  void method() {}
}
enum E {
  /// [Other]
  value,
}
extension Ext on int {
  /// [Other]
  void extensionMethod() {}
}
extension type Id(
  /// [Other]
  int value
) {}
/// [Other]
typedef Alias = int;
/// [Other]
void function() {}
/// [Other]
int variable = 0;
/// [Other]
int get topLevelGetter => 0;
'''),
      {
        'Other': {
          'C.field',
          'C.new',
          'C.named',
          'C.getter',
          'C.method',
          'E.value',
          'Ext.extensionMethod',
          'Id.value',
          'Alias',
          'function',
          'variable',
          'topLevelGetter',
        },
      },
    );
  }

  Future<void> test_ignoresNonPublicDocs() async {
    expect(
      await _find('''
import 'package:meta/meta.dart';
import 'package:test/other.dart';

/// [Other]
class Hidden {}
/// [Other]
class _Private {
  /// [Other]
  void method() {}
}
/// [Other]
@internal
class Internal {
  /// [Other]
  void method() {}
}
class C {
  /// [Other]
  void _private() {}
  /// [Other]
  @internal
  void internalMethod() {}
  /// [Other]
  @visibleForTesting
  void testingMethod() {}
  void method() {
    /// [Other]
    void local() {}
    local();
    _private();
    _Private();
  }
}
''', barrel: "export 'src/impl.dart' hide Hidden;"),
      isEmpty,
    );
  }

  Future<void> test_ignoresNamesResolvedForCallers() async {
    expect(
      await _find('''
import 'dart:async';

class Exported<T> {}
int exportedVariable = 0;
class _Helper {}
class _Base {
  int inherited = 0;
}
class C<T> extends _Base {
  /// [Exported], [exportedVariable], [Future], [_Helper], [inherited],
  /// [method], [parameter], [T] and [unresolved].
  void method(int parameter) => _Helper();
}
'''),
      isEmpty,
    );
  }

  Future<void> test_ignoresDocImports() async {
    expect(
      await _find('''
/// @docImport 'package:test/other.dart';
library;

/// See [Other], [Other.member] and [otherVariable].
class C {}
'''),
      isEmpty,
    );
  }

  Future<void> test_docImportWinsOverRegularImport() async {
    expect(
      await _find('''
/// @docImport 'package:test/other.dart' show Other;
library;

import 'package:test/other.dart';

/// See [Other] and [otherVariable].
class C {
  Object get value => Other();
}
'''),
      {
        'otherVariable': {'C'},
      },
    );
  }

  Future<void> test_docImportHidesMutableVariable() async {
    expect(
      await _find('''
/// @docImport 'package:test/other.dart' hide otherVariable;
library;

import 'package:test/other.dart';

/// See [otherVariable] and [Other].
class C {}
'''),
      {
        'otherVariable': {'C'},
      },
    );
  }

  Future<void> test_docImportShowsSetterOnly() async {
    expect(
      await _find('''
/// @docImport 'package:test/other.dart' show onlySetter;
library;

import 'package:test/other.dart';

/// See [onlySetter] and [Other].
class C {}
'''),
      {
        'Other': {'C'},
      },
    );
  }

  Future<void> test_emptyDocImportDoesNotImportCurrentLibrary() async {
    expect(
      await _find('''
/// @docImport '';
library;

import 'package:test/other.dart';
export 'package:test/other.dart';

/// See [Other].
class C {}
''', barrel: "export 'src/impl.dart' show C;"),
      {
        'Other': {'C'},
      },
    );
  }

  Future<void> test_partFile() async {
    newFile('$testPackageLibPath/src/part.dart', '''
part of 'impl.dart';

/// [Other]
class InPart {}
''');
    expect(
      await _find('''
import 'package:test/other.dart';
part 'part.dart';
'''),
      {
        'Other': {'InPart'},
      },
    );
  }

  Future<void> test_noPrimaryBarrel() async {
    newFile('$testPackageLibPath/other.dart', _other);
    newFile('$testPackageLibPath/secondary.dart', '''
import 'package:test/other.dart';

/// [Other]
class C {}
''');
    expect(await _run(), isEmpty);
  }

  /// Analyzes [implementation] as a library exported by the primary barrel, and
  /// returns the names it references by where they are referenced from.
  Future<Map<String, Set<String>>> _find(
    String implementation, {
    String barrel = "export 'src/impl.dart';",
  }) {
    newFile('$testPackageLibPath/other.dart', _other);
    newFile('$testPackageLibPath/src/impl.dart', implementation);
    newFile('$testPackageLibPath/test.dart', barrel);
    return _run();
  }

  Future<Map<String, Set<String>>> _run() async {
    final context = contextCollection.contextFor(
      convertPath(testPackageLibPath),
    );
    final references = await findUnexportedDocReferences('test', context);
    for (final reference in references) {
      expect(reference.libraryUri, 'package:test/other.dart');
    }
    return {for (final r in references) r.name: r.referencedFrom};
  }
}
