// Copyright (c) 2020, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

// ignore_for_file: avoid_dynamic_calls

import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';
import 'package:yaml_edit/src/equality.dart';
import 'package:yaml_edit/yaml_edit.dart';

import 'test_utils.dart';

void main() {
  group('wrapAsYamlNode', () {
    group('checks for invalid scalars', () {
      test('fails to wrap an invalid scalar', () {
        expect(() => wrapAsYamlNode(File('test.dart')), throwsArgumentError);
      });

      test('fails to wrap an invalid map', () {
        expect(() => wrapAsYamlNode({'a': File('test.dart')}),
            throwsArgumentError);
      });

      test('fails to wrap an invalid list', () {
        expect(
            () => wrapAsYamlNode([
                  'a',
                  [File('test.dart')]
                ]),
            throwsArgumentError);
      });

      test('checks YamlScalar for invalid scalar value', () {
        expect(() => wrapAsYamlNode(YamlScalar.wrap(File('test.dart'))),
            throwsArgumentError);
      });

      test('checks YamlMap for deep invalid scalar value', () {
        expect(
            () => wrapAsYamlNode(YamlMap.wrap({
                  'a': {'b': File('test.dart')}
                })),
            throwsArgumentError);
      });

      test('checks YamlList for deep invalid scalar value', () {
        expect(
            () => wrapAsYamlNode(YamlList.wrap([
                  'a',
                  [File('test.dart')]
                ])),
            throwsArgumentError);
      });
    });

    test('wraps scalars', () {
      final scalar = wrapAsYamlNode('foo');

      expect((scalar as YamlScalar).style, equals(ScalarStyle.ANY));
      expect(scalar.value, equals('foo'));
    });

    test('wraps scalars with style', () {
      final scalar =
          wrapAsYamlNode('foo', scalarStyle: ScalarStyle.DOUBLE_QUOTED);

      expect((scalar as YamlScalar).style, equals(ScalarStyle.DOUBLE_QUOTED));
      expect(scalar.value, equals('foo'));
    });

    test('wraps lists', () {
      final list = wrapAsYamlNode([
        [1, 2, 3],
        {
          'foo': 'bar',
          'nested': [4, 5, 6]
        },
        'value'
      ]);

      expect(
          list,
          equals([
            [1, 2, 3],
            {
              'foo': 'bar',
              'nested': [4, 5, 6]
            },
            'value'
          ]));
      expect((list as YamlList).style, equals(CollectionStyle.ANY));
      expect(list[0].style, equals(CollectionStyle.ANY));
      expect(list[1].style, equals(CollectionStyle.ANY));
    });

    test('wraps lists with collectionStyle', () {
      final list = wrapAsYamlNode([
        [1, 2, 3],
        {
          'foo': 'bar',
          'nested': [4, 5, 6]
        },
        'value'
      ], collectionStyle: CollectionStyle.BLOCK);

      expect((list as YamlList).style, equals(CollectionStyle.BLOCK));
      expect(list[0].style, equals(CollectionStyle.BLOCK));
      expect(list[1].style, equals(CollectionStyle.BLOCK));
    });

    test('wraps nested lists while preserving style', () {
      final list = wrapAsYamlNode([
        wrapAsYamlNode([1, 2, 3], collectionStyle: CollectionStyle.FLOW),
        wrapAsYamlNode({
          'foo': 'bar',
          'nested': [4, 5, 6]
        }, collectionStyle: CollectionStyle.FLOW),
        'value'
      ], collectionStyle: CollectionStyle.BLOCK);

      expect((list as YamlList).style, equals(CollectionStyle.BLOCK));
      expect(list[0].style, equals(CollectionStyle.FLOW));
      expect(list[1].style, equals(CollectionStyle.FLOW));
    });

    test('wraps maps', () {
      final map = wrapAsYamlNode({
        'list': [1, 2, 3],
        'map': {
          'foo': 'bar',
          'nested': [4, 5, 6]
        },
        'scalar': 'value'
      });

      expect(
          map,
          equals({
            'list': [1, 2, 3],
            'map': {
              'foo': 'bar',
              'nested': [4, 5, 6]
            },
            'scalar': 'value'
          }));

      expect((map as YamlMap).style, equals(CollectionStyle.ANY));
    });

    test('wraps maps with collectionStyle', () {
      final map = wrapAsYamlNode({
        'list': [1, 2, 3],
        'map': {
          'foo': 'bar',
          'nested': [4, 5, 6]
        },
        'scalar': 'value'
      }, collectionStyle: CollectionStyle.BLOCK);

      expect((map as YamlMap).style, equals(CollectionStyle.BLOCK));
    });

    test('wraps nested maps while preserving style', () {
      final map = wrapAsYamlNode({
        'list':
            wrapAsYamlNode([1, 2, 3], collectionStyle: CollectionStyle.FLOW),
        'map': wrapAsYamlNode({
          'foo': 'bar',
          'nested': [4, 5, 6]
        }, collectionStyle: CollectionStyle.BLOCK),
        'scalar': 'value'
      }, collectionStyle: CollectionStyle.BLOCK);

      expect((map as YamlMap).style, equals(CollectionStyle.BLOCK));
      expect(map['list'].style, equals(CollectionStyle.FLOW));
      expect(map['map'].style, equals(CollectionStyle.BLOCK));
    });

    test('works with YamlMap.wrap', () {
      final map = wrapAsYamlNode({
        'list':
            wrapAsYamlNode([1, 2, 3], collectionStyle: CollectionStyle.FLOW),
        'map': YamlMap.wrap({
          'foo': 'bar',
          'nested': [4, 5, 6]
        }),
      }, collectionStyle: CollectionStyle.BLOCK);

      expect((map as YamlMap).style, equals(CollectionStyle.BLOCK));
      expect(map['list'].style, equals(CollectionStyle.FLOW));
      expect(map['map'].style, equals(CollectionStyle.ANY));
    });
  });

  test('applies collectionStyle recursively', () {
    final list = wrapAsYamlNode([
      [1, 2, 3],
      {
        'foo': 'bar',
        'nested': [4, 5, 6]
      },
    ], collectionStyle: CollectionStyle.BLOCK);

    expect((list as YamlList).style, equals(CollectionStyle.BLOCK));
    expect(list[0].style, equals(CollectionStyle.BLOCK));
    expect(list[1].style, equals(CollectionStyle.BLOCK));
    expect(list[1]['nested'].style, equals(CollectionStyle.BLOCK));
  });

  test('applies scalarStyle recursively', () {
    final list = wrapAsYamlNode([
      ['a', 'b', 'c'],
      {
        'foo': 'bar',
      },
      'hello',
    ], scalarStyle: ScalarStyle.SINGLE_QUOTED);

    expect((list as YamlList).style, equals(CollectionStyle.ANY));
    final item1 = list.nodes[0] as YamlList;
    final item2 = list.nodes[1] as YamlMap;
    final item3 = list.nodes[2] as YamlScalar;
    expect(item1.style, equals(CollectionStyle.ANY));
    expect(item2.style, equals(CollectionStyle.ANY));
    expect(item3.style, equals(ScalarStyle.SINGLE_QUOTED));

    final item1entry1 = item1.nodes[0] as YamlScalar;
    expect(item1entry1.style, equals(ScalarStyle.SINGLE_QUOTED));

    final item2foo = item2.nodes['foo'] as YamlScalar;
    expect(item2foo.style, equals(ScalarStyle.SINGLE_QUOTED));
  });

  group('deepHashCode', () {
    test('returns the same result for scalar and its value', () {
      final hashCode1 = deepHashCode('foo');
      final hashCode2 = deepHashCode(wrapAsYamlNode('foo'));

      expect(hashCode1, equals(hashCode2));
    });

    test('returns different results for different values', () {
      final hashCode1 = deepHashCode('foo');
      final hashCode2 = deepHashCode(wrapAsYamlNode('bar'));

      expect(hashCode1, notEquals(hashCode2));
    });

    test('returns the same result for YamlScalar with style and its value', () {
      final hashCode1 = deepHashCode('foo');
      final hashCode2 =
          deepHashCode(wrapAsYamlNode('foo', scalarStyle: ScalarStyle.LITERAL));

      expect(hashCode1, equals(hashCode2));
    });

    test(
        'returns the same result for two YamlScalars with same value but '
        'different styles', () {
      final hashCode1 =
          deepHashCode(wrapAsYamlNode('foo', scalarStyle: ScalarStyle.PLAIN));
      final hashCode2 =
          deepHashCode(wrapAsYamlNode('foo', scalarStyle: ScalarStyle.LITERAL));

      expect(hashCode1, equals(hashCode2));
    });

    test('returns the same result for list and its value', () {
      final hashCode1 = deepHashCode([1, 2, 3]);
      final hashCode2 = deepHashCode(wrapAsYamlNode([1, 2, 3]));

      expect(hashCode1, equals(hashCode2));
    });

    test('returns the same result for list and the YamlList.wrap() value', () {
      final hashCode1 = deepHashCode([
        1,
        [1, 2],
        3
      ]);
      final hashCode2 = deepHashCode(YamlList.wrap([
        1,
        YamlList.wrap([1, 2]),
        3
      ]));

      expect(hashCode1, equals(hashCode2));
    });

    test('returns the different results for different lists', () {
      final hashCode1 = deepHashCode([1, 2, 3]);
      final hashCode2 = deepHashCode([1, 2, 4]);
      final hashCode3 = deepHashCode([1, 2, 3, 4]);

      expect(hashCode1, notEquals(hashCode2));
      expect(hashCode2, notEquals(hashCode3));
      expect(hashCode3, notEquals(hashCode1));
    });

    test('returns the same result for YamlList with style and its value', () {
      final hashCode1 = deepHashCode([1, 2, 3]);
      final hashCode2 = deepHashCode(
          wrapAsYamlNode([1, 2, 3], collectionStyle: CollectionStyle.FLOW));

      expect(hashCode1, equals(hashCode2));
    });

    test(
        'returns the same result for two YamlLists with same value but '
        'different styles', () {
      final hashCode1 = deepHashCode(
          wrapAsYamlNode([1, 2, 3], collectionStyle: CollectionStyle.BLOCK));
      final hashCode2 = deepHashCode(wrapAsYamlNode([1, 2, 3]));

      expect(hashCode1, equals(hashCode2));
    });

    test('returns the same result for a map and its value', () {
      final hashCode1 = deepHashCode({'a': 1, 'b': 2});
      final hashCode2 = deepHashCode(wrapAsYamlNode({'a': 1, 'b': 2}));

      expect(hashCode1, equals(hashCode2));
    });

    test('returns the same result for list and the YamlList.wrap() value', () {
      final hashCode1 = deepHashCode({
        'a': 1,
        'b': 2,
        'c': {'d': 4, 'e': 5}
      });
      final hashCode2 = deepHashCode(YamlMap.wrap({
        'a': 1,
        'b': 2,
        'c': YamlMap.wrap({'d': 4, 'e': 5})
      }));

      expect(hashCode1, equals(hashCode2));
    });

    test('returns the different results for different maps', () {
      final hashCode1 = deepHashCode({'a': 1, 'b': 2});
      final hashCode2 = deepHashCode({'a': 1, 'b': 3});
      final hashCode3 = deepHashCode({'a': 1, 'b': 2, 'c': 3});

      expect(hashCode1, notEquals(hashCode2));
      expect(hashCode2, notEquals(hashCode3));
      expect(hashCode3, notEquals(hashCode1));
    });

    test('returns the same result for YamlMap with style and its value', () {
      final hashCode1 = deepHashCode({'a': 1, 'b': 2});
      final hashCode2 = deepHashCode(wrapAsYamlNode({'a': 1, 'b': 2},
          collectionStyle: CollectionStyle.FLOW));

      expect(hashCode1, equals(hashCode2));
    });

    test(
        'returns the same result for two YamlMaps with same value but '
        'different styles', () {
      final hashCode1 = deepHashCode(wrapAsYamlNode({'a': 1, 'b': 2},
          collectionStyle: CollectionStyle.BLOCK));
      final hashCode2 = deepHashCode(wrapAsYamlNode({'a': 1, 'b': 2},
          collectionStyle: CollectionStyle.FLOW));

      expect(hashCode1, equals(hashCode2));
    });
  });

  group('wrapAsCustomStyledYamlNode', () {
    test('uses literal style for multiline strings and block style for parent',
        () {
      final doc = YamlEditor('');
      final input = {
        'title': 'Short string as title',
        'description': [
          'Multiple lines with lots of text',
          'that really makes you want',
          'the YAML to be written with literal strings',
        ].join('\n'),
      };

      doc.update([], wrapAsCustomStyledYamlNode(input));

      expect(
        doc.toString(),
        equals(
          'title: Short string as title\n'
          'description: |-\n'
          '    Multiple lines with lots of text\n'
          '    that really makes you want\n'
          '    the YAML to be written with literal strings',
        ),
      );
      expectYamlBuilderValue(doc, input);
    });

    test('uses block style for short map containing a multiline string', () {
      final doc = YamlEditor('');
      final input = {'note': 'line 1\nline 2'};

      doc.update([], wrapAsCustomStyledYamlNode(input));

      expect(
        doc.toString(),
        equals(
          'note: |-\n'
          '    line 1\n'
          '    line 2',
        ),
      );
      expectYamlBuilderValue(doc, input);
    });

    test('uses flow style for compact flat maps and lists', () {
      final mapNode = wrapAsCustomStyledYamlNode({'a': 1, 'b': 'two'});
      expect(mapNode, isA<YamlMap>());
      expect((mapNode as YamlMap).style, equals(CollectionStyle.FLOW));

      final listNode = wrapAsCustomStyledYamlNode([1, 'two', true, null]);
      expect(listNode, isA<YamlList>());
      expect((listNode as YamlList).style, equals(CollectionStyle.FLOW));

      final doc = YamlEditor('');
      doc.update([], listNode);
      expect(doc.toString(), equals('[1, two, true, null]'));
      expectYamlBuilderValue(doc, [1, 'two', true, null]);
    });

    test('uses block style for maps and lists of size 80 or more', () {
      final longList = List.generate(20, (i) => 'item_$i');
      final listNode = wrapAsCustomStyledYamlNode(longList) as YamlList;
      expect(listNode.style, equals(CollectionStyle.BLOCK));

      final longMap = {for (var i = 0; i < 10; i++) 'key_$i': 'value_$i'};
      final mapNode = wrapAsCustomStyledYamlNode(longMap) as YamlMap;
      expect(mapNode.style, equals(CollectionStyle.BLOCK));
    });

    test('uses block style for maps and lists containing nested collections',
        () {
      final doc = YamlEditor('');
      final input = {
        'nestedMap': {'a': 1},
        'nestedList': [1, 2],
      };

      final wrapped = wrapAsCustomStyledYamlNode(input) as YamlMap;
      expect(wrapped.style, equals(CollectionStyle.BLOCK));
      expect(
        (wrapped.nodes.values.first as YamlMap).style,
        equals(CollectionStyle.FLOW),
      );
      expect(
        (wrapped.nodes.values.last as YamlList).style,
        equals(CollectionStyle.FLOW),
      );

      doc.update([], wrapped);
      expect(
        doc.toString(),
        equals(
          'nestedMap: {a: 1}\n'
          'nestedList: [1, 2]',
        ),
      );
      expectYamlBuilderValue(doc, input);
    });

    test('selects scalar styles for folded, plain, and quoted strings', () {
      final longLine = 'a' * 81;
      final folded = wrapAsCustomStyledYamlNode(longLine) as YamlScalar;
      expect(folded.style, equals(ScalarStyle.FOLDED));

      final plain = wrapAsCustomStyledYamlNode('hello') as YamlScalar;
      expect(plain.style, equals(ScalarStyle.PLAIN));

      final singleQuoted = wrapAsCustomStyledYamlNode('say "hi"') as YamlScalar;
      expect(singleQuoted.style, equals(ScalarStyle.SINGLE_QUOTED));

      final doubleQuoted =
          wrapAsCustomStyledYamlNode("it's fine") as YamlScalar;
      expect(doubleQuoted.style, equals(ScalarStyle.DOUBLE_QUOTED));

      final bothQuotes =
          wrapAsCustomStyledYamlNode('it\'s "fine"') as YamlScalar;
      expect(bothQuotes.style, equals(ScalarStyle.DOUBLE_QUOTED));
    });

    test('switches collections to flow style at or beyond maxBlockDepth', () {
      Object nested = {'leaf': 'value'};
      for (var i = 0; i < 18; i++) {
        nested = {'level': nested};
      }

      var current = wrapAsCustomStyledYamlNode(nested) as YamlMap;
      for (var depth = 0; depth < 16; depth++) {
        expect(
          current.style,
          equals(CollectionStyle.BLOCK),
          reason: 'expected block style at depth $depth',
        );
        current = current.nodes.values.first as YamlMap;
      }
      expect(current.style, equals(CollectionStyle.FLOW));

      final shallowCut = wrapAsCustomStyledYamlNode(
        {
          'a': {
            'b': {'c': 1},
          },
        },
        maxBlockDepth: 1,
      ) as YamlMap;
      expect(shallowCut.style, equals(CollectionStyle.BLOCK));
      final child = shallowCut.nodes.values.first as YamlMap;
      expect(child.style, equals(CollectionStyle.FLOW));
    });

    test('passes accurate depth and values to custom style callbacks', () {
      final mapDepths = <int>[];
      final listDepths = <int>[];
      final stringDepths = <String, int>{};

      final wrapped = wrapAsCustomStyledYamlNode(
        {
          'items': ['alpha'],
        },
        styleMap: (map, depth) {
          mapDepths.add(depth);
          return CollectionStyle.FLOW;
        },
        styleList: (list, depth) {
          listDepths.add(depth);
          return CollectionStyle.BLOCK;
        },
        styleString: (string, depth) {
          stringDepths[string] = depth;
          return ScalarStyle.DOUBLE_QUOTED;
        },
      ) as YamlMap;

      expect(mapDepths, equals([0]));
      expect(listDepths, equals([1]));
      expect(stringDepths, equals({'items': 1, 'alpha': 2}));
      expect(wrapped.style, equals(CollectionStyle.FLOW));
      final items = wrapped.nodes.values.first as YamlList;
      expect(items.style, equals(CollectionStyle.BLOCK));
      expect(
        (items.nodes.first as YamlScalar).style,
        equals(ScalarStyle.DOUBLE_QUOTED),
      );
    });

    test('preserves existing YamlNode instances and validates scalars', () {
      final customScalar =
          wrapAsYamlNode('custom', scalarStyle: ScalarStyle.DOUBLE_QUOTED);
      final wrapped =
          wrapAsCustomStyledYamlNode({'key': customScalar}) as YamlMap;
      expect(wrapped.nodes.values.first, same(customScalar));

      final multilineScalar =
          wrapAsYamlNode('line 1\nline 2', scalarStyle: ScalarStyle.LITERAL);
      final wrappedMultiline =
          wrapAsCustomStyledYamlNode({'note': multilineScalar}) as YamlMap;
      expect(wrappedMultiline.style, equals(CollectionStyle.BLOCK));
      expect(wrappedMultiline.nodes.values.first, same(multilineScalar));

      expect(
        () => wrapAsCustomStyledYamlNode(Object()),
        throwsArgumentError,
      );
    });
  });
}
