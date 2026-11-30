// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

/// Deterministic small-scope exhaustive verification of `YamlEditor`.
///
/// Enumerates canonical small-scope YAML layouts across CST node kinds,
/// indicator combinations, comment positions, blank lines, trailing spaces and
/// tabs, BOM, document markers, and LF/CRLF line endings, applying every
/// supported mutation (`update`, `remove`, `insertIntoList`, `prependToList`,
/// `appendToList`, `spliceList`, and 2-step stateful chains) against an
/// independent plain-Dart semantic oracle with `CstDocument.parse` tiling and
/// `checkEditInvariants` active.
library;

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';
import 'package:yaml_edit/src/equality.dart';
import 'package:yaml_edit/yaml_edit.dart';

List<({List<Object?> path, YamlNode node})> _collectPaths(
  YamlNode node, [
  List<Object?> current = const [],
  int depth = 0,
]) {
  if (depth > 16) return const [];
  final entries = <({List<Object?> path, YamlNode node})>[
    (path: current, node: node),
  ];
  if (node is YamlMap) {
    for (final entry in node.nodes.entries) {
      final key = (entry.key as YamlNode).value;
      if (key is String || key is int || key is bool || key == null) {
        entries
            .addAll(_collectPaths(entry.value, [...current, key], depth + 1));
      }
    }
  } else if (node is YamlList) {
    for (var i = 0; i < node.nodes.length; i++) {
      entries.addAll(_collectPaths(node.nodes[i], [...current, i], depth + 1));
    }
  }
  return entries;
}

/// Deep-clones [node] into plain mutable Dart maps, lists, and scalars so test
/// assertions compare `YamlEditor`'s output against an independent model.
Object? _clonePlain(YamlNode node) {
  if (node is YamlMap) {
    return <Object?, Object?>{
      for (final entry in node.nodes.entries)
        (entry.key as YamlNode).value: _clonePlain(entry.value),
    };
  }
  if (node is YamlList) {
    return <Object?>[for (final item in node.nodes) _clonePlain(item)];
  }
  return node.value;
}

Object? _navigatePlain(Object? root, List<Object?> path) {
  var current = root;
  for (final step in path) {
    current = switch (current) {
      final Map<Object?, Object?> m => m[step],
      final List<Object?> l => l[step as int],
      _ => throw StateError('Cannot navigate $step in $current'),
    };
  }
  return current;
}

Object? _expectedUpdate(
  YamlNode root,
  List<Object?> path,
  YamlNode payload,
) {
  final plainPayload = _clonePlain(payload);
  if (path.isEmpty) return plainPayload;
  final model = _clonePlain(root);
  final parent = _navigatePlain(model, path.sublist(0, path.length - 1));
  final last = path.last;
  switch (parent) {
    case final Map<Object?, Object?> m:
      m[last] = plainPayload;
    case final List<Object?> l:
      l[last as int] = plainPayload;
    default:
      throw StateError('Unexpected parent $parent');
  }
  return model;
}

Object? _expectedRemove(YamlNode root, List<Object?> path) {
  if (path.isEmpty) return null;
  final model = _clonePlain(root);
  final parent = _navigatePlain(model, path.sublist(0, path.length - 1));
  final last = path.last;
  switch (parent) {
    case final Map<Object?, Object?> m:
      m.remove(last);
    case final List<Object?> l:
      l.removeAt(last as int);
    default:
      throw StateError('Unexpected parent $parent');
  }
  return model;
}

Object? _expectedListSplice(
  YamlNode root,
  List<Object?> path,
  int index,
  int deleteCount,
  List<YamlNode> values,
) {
  final model = _clonePlain(root);
  final list = _navigatePlain(model, path) as List<Object?>;
  list.replaceRange(index, index + deleteCount, values.map(_clonePlain));
  return model;
}

final YamlNode _literalPayload =
    wrapAsYamlNode('line1\nline2', scalarStyle: ScalarStyle.LITERAL);

final List<YamlNode> _payloads = [
  wrapAsYamlNode('u_val'),
  wrapAsYamlNode(null),
  wrapAsYamlNode('has: special # chars'),
  _literalPayload,
  wrapAsYamlNode(' sp\nline2', scalarStyle: ScalarStyle.LITERAL),
  wrapAsYamlNode({'nk': 'nv'}),
  wrapAsYamlNode(<String, Object?>{}),
  wrapAsYamlNode(['na', 'nb']),
];

/// Exhaustively applies all supported mutations to every valid path in
/// [documents] and returns the number of verified non-throwing operations.
///
/// Every generated input document in [documents] must be valid YAML; invalid
/// generator output fails the test immediately rather than being skipped.
int _verifyAllMutations(Iterable<String> documents) {
  var verifiedOperations = 0;

  void checkOperation(
    String yaml,
    String description,
    Object? Function() computeExpected,
    void Function(YamlEditor editor) mutate,
  ) {
    final expected = wrapAsYamlNode(computeExpected());
    try {
      final editor = YamlEditor(yaml);
      mutate(editor);
      final reparsed = loadYamlNode(editor.toString());
      expect(
        deepEquals(reparsed, expected),
        isTrue,
        reason: 'Independent oracle mismatch on $description for:\n$yaml',
      );
      verifiedOperations++;
    } on AliasException {
      // Expected when mutating or removing an active anchor/alias target.
    }
  }

  for (final yaml in documents) {
    final YamlNode root;
    try {
      root = loadYamlNode(yaml);
    } on YamlException catch (error) {
      fail('Generator produced invalid YAML:\n$yaml\nError: $error');
    }

    for (final (:path, :node) in _collectPaths(root)) {
      checkOperation(
        yaml,
        'remove($path)',
        () => _expectedRemove(root, path),
        (editor) => editor.remove(path),
      );

      final candidatePayloads = path.isEmpty ? _payloads.take(5) : _payloads;
      var payloadIndex = 0;
      for (final payload in candidatePayloads) {
        final currentIndex = payloadIndex++;
        checkOperation(
          yaml,
          'update($path, #$currentIndex)',
          () => _expectedUpdate(root, path, payload),
          (editor) => editor.update(path, payload),
        );
      }

      if (node is YamlMap) {
        if (!node.containsKey('00_a')) {
          final value = wrapAsYamlNode('first_v');
          checkOperation(
            yaml,
            'add_first($path)',
            () => _expectedUpdate(root, [...path, '00_a'], value),
            (editor) => editor.update([...path, '00_a'], value),
          );
        }
        if (!node.containsKey('mm_m')) {
          final value = wrapAsYamlNode('mid_v');
          checkOperation(
            yaml,
            'add_mid($path)',
            () => _expectedUpdate(root, [...path, 'mm_m'], value),
            (editor) => editor.update([...path, 'mm_m'], value),
          );
        }
        if (!node.containsKey('zz_z')) {
          checkOperation(
            yaml,
            'add_last_lit($path)',
            () => _expectedUpdate(root, [...path, 'zz_z'], _literalPayload),
            (editor) => editor.update([...path, 'zz_z'], _literalPayload),
          );
          checkOperation(
            yaml,
            'chain_map_add_remove($path)',
            () => _clonePlain(root),
            (editor) {
              editor.update([...path, 'zz_z'], 'temp');
              editor.remove([...path, 'zz_z']);
            },
          );
        }
      }

      if (node is YamlList) {
        final prepValue = wrapAsYamlNode('prep');
        checkOperation(
          yaml,
          'prepend($path)',
          () => _expectedListSplice(root, path, 0, 0, [prepValue]),
          (editor) => editor.prependToList(path, prepValue),
        );
        checkOperation(
          yaml,
          'append_lit($path)',
          () => _expectedListSplice(
            root,
            path,
            node.length,
            0,
            [_literalPayload],
          ),
          (editor) => editor.appendToList(path, _literalPayload),
        );
        if (node.length >= 2) {
          final midValue = wrapAsYamlNode('mid');
          checkOperation(
            yaml,
            'insert_mid($path)',
            () => _expectedListSplice(root, path, 1, 0, [midValue]),
            (editor) => editor.insertIntoList(path, 1, midValue),
          );
        }
        if (node.isNotEmpty) {
          final sp1 = wrapAsYamlNode('sp1');
          final sp2 = wrapAsYamlNode('sp2');
          checkOperation(
            yaml,
            'splice($path)',
            () => _expectedListSplice(root, path, 0, 1, [sp1, sp2]),
            (editor) => editor.spliceList(path, 0, 1, [sp1, sp2]),
          );
        }
        checkOperation(
          yaml,
          'chain_list_append_remove($path)',
          () => _clonePlain(root),
          (editor) {
            final length = (editor.parseAt(path) as YamlList).length;
            editor.appendToList(path, 'temp_item');
            editor.remove([...path, length]);
          },
        );
      }
    }
  }

  return verifiedOperations;
}

Set<String> _withSelectedCrlf(Iterable<String> lfDocs) {
  final result = <String>{};
  var index = 0;
  for (final doc in lfDocs) {
    result.add(doc);
    // Include CRLF for every 4th layout to keep browser/Node CI fast while
    // covering every structural family under CRLF.
    if (index % 4 == 0) {
      result.add(doc.replaceAll('\n', '\r\n'));
    }
    index++;
  }
  return result;
}

void main() {
  group('small-scope exhaustive verification', () {
    test('block mappings across value shapes, comments, blank lines, and BOM',
        () {
      final builders = <String Function(String key, String indent)>[
        (k, i) => '$i$k: v_$k',
        (k, i) => '$i$k: v_$k  ',
        (k, i) => '$i$k: v_$k # c_$k',
        (k, i) => '$i$k:',
        (k, i) => '$i$k: # c_$k',
        (k, i) => '$i$k: |-\n$i  l1_$k\n$i  l2_$k',
        (k, i) => '$i$k: |- # hdr_$k',
        (k, i) => '$i$k: |- # hdr_$k\n$i  l1_$k',
        (k, i) => '$i$k: |+\n$i  l1_$k\n',
        (k, i) => '$i$k:\n$i  s1: 1  ',
        (k, i) => '$i? $k\n$i: v_$k',
        (k, i) => '$i? $k',
        (k, i) => '$i$k: !!map\n$i  s1: 1',
      ];

      final docs = <String>[];
      for (final b1 in builders) {
        for (final pre in ['', '\n', '# lead\n\n']) {
          for (final post in [
            '\n',
            '',
            '\n\n',
            '\n  ',
            '\n# foot\n',
            '\n...\n'
          ]) {
            docs.add('$pre${b1('k1', '')}$post');
          }
        }
        // `package:yaml` counts a leading BOM at offset 0 as column 1, so
        // continuation lines of a BOM-line entry align at indent `' '`.
        docs.add('\uFEFF${b1('k1', ' ').substring(1)}\n');
      }
      docs.addAll([
        '\uFEFFk1: 1\n k2: 2\n',
        '\uFEFFk1: 1\n\n k2: 2\n',
        'a: &ref\n  x: 1\n\nb: *ref\n',
      ]);

      final pairBuilders = [
        builders[0],
        builders[1],
        builders[3],
        builders[5],
        builders[6],
        builders[8],
        builders[9],
        builders[10],
      ];
      for (final b1 in pairBuilders) {
        for (final b2 in pairBuilders) {
          for (final gap in ['\n', '\n\n', '\n  # ind\n\n']) {
            for (final tail in ['\n', '\n\n']) {
              docs.add('${b1('k1', '')}$gap${b2('k2', '')}$tail');
              docs.add(
                'sec1:\n${b1('k1', '  ')}$gap${b2('k2', '  ')}$tail'
                'sec2:\n  z: 0\n',
              );
            }
          }
        }
      }

      final ops = _verifyAllMutations(_withSelectedCrlf(docs));
      expect(ops, greaterThan(15000));
    });

    test('block sequences across compact collections, block scalars, and BOM',
        () {
      final builders = <String Function(String item, String indent)>[
        (v, i) => '$i- $v',
        (v, i) => '$i- $v  ',
        (v, i) => '$i- $v # c_$v',
        (v, i) => '$i-',
        (v, i) => '$i- | # hdr_$v',
        (v, i) => '$i- |-\n$i    l1_$v\n$i    l2_$v',
        (v, i) => '$i- |+\n$i    l1_$v\n',
        (v, i) => '$i- a: $v\n$i  b: 2  ',
        (v, i) => '$i- &anc_$v\n$i  a: $v\n$i  b: 2',
        (v, i) => '$i- - $v\n$i  - q',
        (v, i) => '$i- [k: $v]',
      ];

      final docs = <String>[];
      for (final s1 in builders) {
        for (final post in ['\n', '', '\n\n', '\n  ', '\n...\n']) {
          docs.add('${s1('e1', '')}$post');
        }
        for (final s2 in builders) {
          for (final gap in ['\n', '\n\n']) {
            docs.add('${s1('e1', '')}$gap${s2('e2', '')}\n');
          }
        }
      }
      docs.addAll([
        '\uFEFF- e1\n',
        '\uFEFF- e1\n - e2\n',
        '- - - a\n    - b\n  - c\n- d\n',
      ]);

      final ops = _verifyAllMutations(_withSelectedCrlf(docs));
      expect(ops, greaterThan(10000));
    });

    test(
        'flow collections and flow pairs (0..3 entries, leading/trailing comma)',
        () {
      const openTrivia = ['', '\n  ', ' # oc\n  '];
      const closeTrivia = ['', '\n', ' # cc\n', '\n  # bc\n'];
      const separators = [
        ', ',
        ',\n  ',
        ', # ac\n  ',
        ' # bc\n  , ',
        '\n  , ',
      ];

      final docs = <String>[];
      for (final open in openTrivia) {
        for (final close in closeTrivia) {
          docs.add('[$open$close]\n');
          docs.add('{$open$close}\n');
          for (final comma in ['', ',']) {
            docs.add('[${open}a$comma$close]\n');
            docs.add('[${open}k: 1$comma$close]\n');
            docs.add('[$open? k$comma$close]\n');
            docs.add('[$open?$comma$close]\n');
            docs.add('{${open}a: 1$comma$close}\n');
            docs.add('{${open}a:$comma$close}\n');
            docs.add('{$open? k$comma$close}\n');
            docs.add('{$open?$comma$close}\n');
          }
          for (final sep in separators) {
            for (final comma in ['', ',']) {
              docs.add('[${open}a${sep}b: 2$comma$close]\n');
              docs.add('{${open}a: 1${sep}b:$comma$close}\n');
              docs.add('[${open}a${sep}b${sep}c$comma$close]\n');
              docs.add('[${open}a:${sep}b:${sep}c:$comma$close]\n');
              docs.add('{${open}a: 1${sep}b: 2${sep}c: 3$comma$close}\n');
            }
          }
        }
      }

      final ops = _verifyAllMutations(_withSelectedCrlf(docs));
      expect(ops, greaterThan(10000));
    });

    test('tab trivia, directives, empty documents, and multiline flow scalars',
        () {
      final docs = <String>[
        '',
        '\n',
        '# only comment\n',
        '# c1\n\n# c2\n',
        '---\n',
        '---\n...\n',
        '%YAML 1.2\n---\na: 1 # c\n...\n',
        'k1:\tv1\n\t\nk2: v2\t\n',
        'k1:\t# c1\n \t \nk2:\t\n',
        '-\te1\n\t# tc\n- e2\t\n',
        "a: 'l1\n\n  l2'\nb: 2\n",
        'a: "l1\n\n  l2"\nb: 2\n',
        'a: plain1\n  plain2\nb: 2\n',
      ];

      final ops = _verifyAllMutations(_withSelectedCrlf(docs));
      expect(ops, greaterThan(200));
    });
  });
}
