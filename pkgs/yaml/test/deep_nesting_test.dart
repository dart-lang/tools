// Copyright (c) 2026, the Dart project authors.
// Copyright (c) 2006, Kirill Simonov.
//
// Use of this source code is governed by an MIT-style
// license that can be found in the LICENSE file or at
// https://opensource.org/licenses/MIT.

import 'package:test/test.dart';
import 'package:yaml/src/equality.dart';
import 'package:yaml/yaml.dart';

void main() {
  test('loads deeply nested flow sequences without stack overflow', () {
    const depth = 50000;
    final doc = loadYaml('${'[' * depth}${']' * depth}');
    var current = doc;
    for (var i = 0; i < depth; i++) {
      expect(current, isA<YamlList>());
      final list = current as YamlList;
      if (i == depth - 1) {
        expect(list, isEmpty);
      } else {
        expect(list, hasLength(1));
        current = list[0];
      }
    }
  });

  test('loads deeply nested flow mappings without stack overflow', () {
    const depth = 50000;
    final doc = loadYaml('${'{a: ' * depth}1${'}' * depth}');
    var current = doc;
    for (var i = 0; i < depth; i++) {
      expect(current, isA<YamlMap>());
      current = (current as YamlMap)['a'];
    }
    expect(current, 1);
  });

  test('handles deeply nested sequence keys in mappings', () {
    const depth = 20000;
    final key1 = '${'[' * depth}1${']' * depth}';
    final key2 = '${'[' * depth}2${']' * depth}';

    final doc = loadYaml('{$key1: a, $key2: b}') as YamlMap;
    expect(doc, hasLength(2));

    expect(
      () => loadYaml('{$key1: a, $key1: b}'),
      throwsA(
        isA<YamlException>().having(
          (e) => e.message,
          'message',
          'Duplicate mapping key.',
        ),
      ),
    );
  });

  test('handles deeply nested mapping keys in mappings', () {
    const depth = 20000;
    final key1 = '${'{a: ' * depth}1${'}' * depth}';
    final key2 = '${'{a: ' * depth}2${'}' * depth}';

    final doc = loadYaml('{? $key1: x, ? $key2: y}') as YamlMap;
    expect(doc, hasLength(2));

    expect(
      () => loadYaml('{? $key1: x, ? $key1: y}'),
      throwsA(
        isA<YamlException>().having(
          (e) => e.message,
          'message',
          'Duplicate mapping key.',
        ),
      ),
    );
  });

  test('handles nested maps as keys of maps without stack overflow', () {
    const depth = 500;
    final key1 = '${'{? ' * depth}{a: 1}${': 1}' * depth}';
    final key2 = '${'{? ' * depth}{a: 2}${': 1}' * depth}';

    final doc = loadYaml('{? $key1: x, ? $key2: y}') as YamlMap;
    expect(doc, hasLength(2));

    expect(
      () => loadYaml('{? $key1: x, ? $key1: y}'),
      throwsA(
        isA<YamlException>().having(
          (e) => e.message,
          'message',
          'Duplicate mapping key.',
        ),
      ),
    );
  });

  test('loads deeply nested block sequences without stack overflow', () {
    const depth = 50000;
    final doc = loadYaml('${'- ' * depth}1');
    var current = doc;
    for (var i = 0; i < depth; i++) {
      expect(current, isA<YamlList>());
      final list = current as YamlList;
      expect(list, hasLength(1));
      current = list[0];
    }
    expect(current, 1);
  });

  test('detects duplicate mapping keys containing collection keys', () {
    expect(
      () => loadYaml('{? {[1]: a}: x, ? {[1]: a}: y}'),
      throwsA(
        isA<YamlException>().having(
          (e) => e.message,
          'message',
          'Duplicate mapping key.',
        ),
      ),
    );
  });

  group('deepEquals and deepHashCode', () {
    test('handles deeply nested lists and maps iteratively', () {
      const depth = 20000;
      Object buildList(int leaf) {
        Object node = leaf;
        for (var i = 0; i < depth; i++) {
          node = [node];
        }
        return node;
      }

      Object buildMap(int leaf, {bool multiEntry = false}) {
        Object node = leaf;
        for (var i = 0; i < depth; i++) {
          node = multiEntry ? {'a': node, 'b': i} : {'a': node};
        }
        return node;
      }

      final a1 = buildList(1);
      final a2 = buildList(1);
      final b = buildList(2);
      expect(deepHashCode(a1), deepHashCode(a2));
      expect(deepEquals(a1, a2), isTrue);
      expect(deepEquals(a1, b), isFalse);

      final m1 = buildMap(1);
      final m2 = buildMap(1);
      final m3 = buildMap(2);
      expect(deepHashCode(m1), deepHashCode(m2));
      expect(deepEquals(m1, m2), isTrue);
      expect(deepEquals(m1, m3), isFalse);

      final mm1 = buildMap(1, multiEntry: true);
      final mm2 = buildMap(1, multiEntry: true);
      final mm3 = buildMap(2, multiEntry: true);
      expect(deepHashCode(mm1), deepHashCode(mm2));
      expect(deepEquals(mm1, mm2), isTrue);
      expect(deepEquals(mm1, mm3), isFalse);
    });

    test('handles YamlMap.wrap with collection keys', () {
      final wrapped1 = YamlMap.wrap({
        [1]: 'a',
        [2]: 'b',
      });
      final wrapped2 = YamlMap.wrap({
        [1]: 'a',
        [2]: 'b',
      });
      final loaded = loadYaml('{[1]: a, [2]: b}') as YamlMap;

      expect(deepHashCode(wrapped1), deepHashCode(loaded));
      expect(deepEquals(wrapped1, loaded), isTrue);
      expect(deepEquals(wrapped1, wrapped2), isTrue);

      final outer = loadYaml('{? {[1]: a, x: b}: found}') as YamlMap;
      expect(
        outer[YamlMap.wrap({
          [1]: 'a',
          'x': 'b',
        })],
        'found',
      );
    });

    test('distinguishes cycles from lassos sharing a cyclic subgraph', () {
      final x = <Object?>[];
      final y = <Object?>[];
      final sharedList = <Object?>[x];
      x.add(sharedList);
      y.add(sharedList);
      expect(deepEquals(x, y), isFalse);

      final mx = <Object?, Object?>{};
      final my = <Object?, Object?>{};
      final sharedMap = <Object?, Object?>{'k': mx};
      mx['k'] = sharedMap;
      my['k'] = sharedMap;
      expect(deepEquals(mx, my), isFalse);
    });

    test('handles self-referential lists and maps', () {
      final list1 = <Object?>[];
      list1.add(list1);
      final list2 = <Object?>[];
      list2.add(list2);
      final list3 = <Object?>[];
      list3.add([list3]);

      expect(deepHashCode(list1), deepHashCode(list2));
      expect(deepEquals(list1, list2), isTrue);
      expect(deepEquals(list1, list3), isFalse);

      final map1 = <Object?, Object?>{};
      map1['self'] = map1;
      final map2 = <Object?, Object?>{};
      map2['self'] = map2;
      final map3 = <Object?, Object?>{};
      map3['self'] = {'self': map3};

      expect(deepHashCode(map1), deepHashCode(map2));
      expect(deepEquals(map1, map2), isTrue);
      expect(deepEquals(map1, map3), isFalse);
    });

    test('handles hash collisions among map keys', () {
      final k1a = _CollidingKey(1, 'a');
      final k1b = _CollidingKey(1, 'b');
      final k2a = _CollidingKey(1, 'a');
      final k2b = _CollidingKey(1, 'b');

      expect(deepEquals({k1a: 1, k1b: 2}, {k2b: 2, k2a: 1}), isTrue);
      expect(deepEquals({k1a: 1, k1b: 2}, {k2b: 9, k2a: 1}), isFalse);
      expect(deepEquals({k1a: 1, k1b: 2}, {k2a: 1, _CollidingKey(1, 'c'): 2}),
          isFalse);

      // Nested maps with colliding keys trigger nested _MapKeyMatchFrame
      // backtracking, including key match followed by value mismatch.
      final nested1 = {
        {k1a: 1, k1b: 2}: 'first',
        {k1a: 1, k1b: 3}: 'second',
      };
      final nested2 = {
        {k2b: 3, k2a: 1}: 'second',
        {k2b: 2, k2a: 1}: 'first',
      };
      final nestedMismatch = {
        {k2b: 3, k2a: 1}: 'wrong',
        {k2b: 2, k2a: 1}: 'first',
      };
      expect(deepEquals(nested1, nested2), isTrue);
      expect(deepEquals(nested1, nestedMismatch), isFalse);
    });
  });
}

class _CollidingKey {
  final int bucket;
  final String id;

  _CollidingKey(this.bucket, this.id);

  @override
  int get hashCode => bucket;

  @override
  bool operator ==(Object other) =>
      other is _CollidingKey && other.bucket == bucket && other.id == id;
}
