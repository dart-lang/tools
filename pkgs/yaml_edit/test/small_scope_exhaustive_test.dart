// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

/// Deterministic small-scope exhaustive verification of `YamlEditor`.
///
/// Enumerates canonical <=4-line YAML layouts across CST node kinds, indicator
/// combinations, comment positions, blank lines, trailing spaces/tabs, BOM,
/// document markers, and LF/CRLF line endings, applying every supported
/// mutation (`update`, `remove`, `insertIntoList`, `prependToList`,
/// `appendToList`, `spliceList`, and 2-step stateful chains) with
/// `CstDocument.parse` tiling and `checkEditInvariants` active.
library;

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';
import 'package:yaml_edit/src/equality.dart';
import 'package:yaml_edit/yaml_edit.dart';

String _applyEdits(String initial, List<SourceEdit> edits) {
  var current = initial;
  for (final edit in edits) {
    current = edit.apply(current);
  }
  return current;
}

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

final List<YamlNode> _payloads = [
  wrapAsYamlNode('u_val'),
  wrapAsYamlNode(null),
  wrapAsYamlNode('has: special # chars'),
  wrapAsYamlNode('line1\nline2', scalarStyle: ScalarStyle.LITERAL),
  wrapAsYamlNode(' sp\nline2', scalarStyle: ScalarStyle.LITERAL),
  wrapAsYamlNode({'nk': 'nv'}),
  wrapAsYamlNode(<String, Object?>{}),
  wrapAsYamlNode(['na', 'nb']),
];

final YamlNode _literalPayload =
    wrapAsYamlNode('line1\nline2', scalarStyle: ScalarStyle.LITERAL);

/// Exhaustively applies all supported mutations to every valid path in
/// [documents] and returns the number of verified mutation operations.
int _verifyAllMutations(Iterable<String> documents) {
  var verifiedOperations = 0;

  void checkOperation(
    String yaml,
    String description,
    void Function(YamlEditor editor) mutate,
  ) {
    verifiedOperations++;
    try {
      final editor = YamlEditor(yaml);
      mutate(editor);
      final output = editor.toString();
      final replayed = _applyEdits(yaml, editor.edits);
      expect(
        replayed,
        equals(output),
        reason: 'SourceEdit replay mismatch on $description for:\n$yaml',
      );
      final reparsed = loadYamlNode(output);
      expect(
        deepEquals(reparsed, editor.parseAt([])),
        isTrue,
        reason: 'Reparse semantic mismatch on $description for:\n$yaml',
      );
    } on AliasException {
      // Expected when mutating or removing an active anchor/alias target.
    }
  }

  for (final yaml in documents) {
    final YamlNode root;
    try {
      root = loadYamlNode(yaml);
    } on YamlException {
      continue;
    }

    for (final (:path, :node) in _collectPaths(root)) {
      checkOperation(yaml, 'remove($path)', (editor) => editor.remove(path));

      final candidatePayloads = path.isEmpty ? _payloads.take(5) : _payloads;
      var payloadIndex = 0;
      for (final payload in candidatePayloads) {
        final currentIndex = payloadIndex++;
        checkOperation(
          yaml,
          'update($path, #$currentIndex)',
          (editor) => editor.update(path, payload),
        );
      }

      if (node is YamlMap) {
        if (!node.containsKey('00_a')) {
          checkOperation(
            yaml,
            'add_first($path)',
            (editor) => editor.update([...path, '00_a'], 'first_v'),
          );
        }
        if (!node.containsKey('mm_m')) {
          checkOperation(
            yaml,
            'add_mid($path)',
            (editor) => editor.update([...path, 'mm_m'], 'mid_v'),
          );
        }
        if (!node.containsKey('zz_z')) {
          checkOperation(
            yaml,
            'add_last_lit($path)',
            (editor) => editor.update([...path, 'zz_z'], _literalPayload),
          );
          checkOperation(yaml, 'chain_map_add_remove($path)', (editor) {
            editor.update([...path, 'zz_z'], 'temp');
            editor.remove([...path, 'zz_z']);
          });
        }
      }

      if (node is YamlList) {
        checkOperation(
          yaml,
          'prepend($path)',
          (editor) => editor.prependToList(path, 'prep'),
        );
        checkOperation(
          yaml,
          'append_lit($path)',
          (editor) => editor.appendToList(path, _literalPayload),
        );
        if (node.length >= 2) {
          checkOperation(
            yaml,
            'insert_mid($path)',
            (editor) => editor.insertIntoList(path, 1, 'mid'),
          );
        }
        if (node.isNotEmpty) {
          checkOperation(
            yaml,
            'splice($path)',
            (editor) => editor.spliceList(path, 0, 1, ['sp1', 'sp2']),
          );
        }
        checkOperation(yaml, 'chain_list_append_remove($path)', (editor) {
          final length = (editor.parseAt(path) as YamlList).length;
          editor.appendToList(path, 'temp_item');
          editor.remove([...path, length]);
        });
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
    if (index.isEven && index % 4 == 0) {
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
        docs.add('\uFEFF${b1('k1', '')}\n');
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
            docs.add('{${open}a: 1$comma$close}\n');
            docs.add('{${open}a:$comma$close}\n');
          }
          for (final sep in separators) {
            for (final comma in ['', ',']) {
              docs.add('[${open}a${sep}b: 2$comma$close]\n');
              docs.add('{${open}a: 1${sep}b:$comma$close}\n');
              docs.add('[${open}a$sep${sep == ', ' ? '' : 'b'}$sep'
                  'c$comma$close]\n');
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
