// Copyright (c) project authors. All rights reserved.
// Licensed under the MIT license.
// See LICENSE file in the project root for details.

import 'package:html/dom.dart';
import 'package:html/parser.dart';
import 'package:test/test.dart';

void main() {
  group('parent pointer invariants', () {
    test('nodes.remove detaches the removed node', () {
      final parent = Element.tag('div');
      final child = Element.tag('span');
      parent.append(child);
      expect(parent.nodes.remove(child), isTrue);
      expect(child.parentNode, isNull);
      expect(parent.nodes, isEmpty);
      expect(parent.nodes.remove(child), isFalse);
    });

    test('children.remove only detaches the matching element', () {
      final parent = parseFragment('<b></b>text<!--comment--><b></b>');
      final first = parent.children.first;
      final last = parent.children.last;
      expect(parent.children.remove(parent.nodes[1]), isFalse);
      expect(parent.children.remove(Element.tag('b')), isFalse);
      expect(parent.children.remove(last), isTrue);
      expect(last.parentNode, isNull);
      expect(parent.children.remove(last), isFalse);
      expect(parent.children.single, same(first));
      expect(parent.outerHtml, '<b></b>text<!--comment-->');
    });

    test('replacing with an earlier sibling adjusts the index', () {
      final parent = Element.tag('div');
      final a = Element.tag('a');
      final b = Element.tag('b');
      final c = Element.tag('c');
      parent.nodes.addAll([a, b, c]);
      parent.nodes[2] = a;
      expect(parent.nodes, [b, a]);
      expect(c.parentNode, isNull);
      expect(a.parentNode, same(parent));
      expect(b.parentNode, same(parent));
      parent.nodes[1] = a;
      expect(parent.nodes, [b, a]);
    });

    test('replacing with a later sibling preserves other children', () {
      final parent = Element.tag('div');
      final a = Element.tag('a');
      final b = Element.tag('b');
      final c = Element.tag('c');
      parent.nodes.addAll([a, b, c]);
      parent.nodes[0] = c;
      expect(parent.nodes, [c, b]);
      expect(a.parentNode, isNull);
      expect(c.parentNode, same(parent));
    });

    test('insert moves an earlier sibling to the end', () {
      final parent = Element.tag('div');
      final a = Element.tag('a');
      final b = Element.tag('b');
      final c = Element.tag('c');
      parent.nodes.addAll([a, b, c]);
      parent.nodes.insert(3, a);
      expect(parent.nodes, [b, c, a]);
      for (final child in parent.nodes) {
        expect(child.parentNode, same(parent));
      }
    });

    test('insertBefore moves an earlier sibling before the reference', () {
      final parent = Element.tag('div');
      final a = Element.tag('a');
      final b = Element.tag('b');
      final c = Element.tag('c');
      parent.nodes.addAll([a, b, c]);
      parent.insertBefore(a, c);
      expect(parent.nodes, [b, a, c]);
      a.remove();
      expect(a.parentNode, isNull);
      expect(parent.nodes, [b, c]);
    });

    test('insertAll moves siblings without duplicates', () {
      final parent = Element.tag('div');
      final a = Element.tag('a');
      final b = Element.tag('b');
      final c = Element.tag('c');
      final d = Element.tag('d');
      parent.nodes.addAll([a, b, c, d]);
      parent.nodes.insertAll(3, [a, b]);
      expect(parent.nodes, [c, a, b, d]);
      for (final child in parent.nodes) {
        expect(child.parentNode, same(parent));
      }
    });

    test('insertAll with duplicate detached nodes at index 0', () {
      final parent = Element.tag('div');
      final a = Element.tag('a');
      final x = Element.tag('span');
      parent.append(a);
      parent.nodes.insertAll(0, [x, x]);
      expect(parent.nodes, [x, a]);
      expect(x.parentNode, same(parent));
      expect(a.parentNode, same(parent));
    });

    test('insertAll with duplicate detached nodes at non-zero index', () {
      final parent = Element.tag('div');
      final a = Element.tag('a');
      final b = Element.tag('b');
      final x = Element.tag('span');
      final y = Element.tag('em');
      parent.nodes.addAll([a, b]);
      parent.nodes.insertAll(1, [x, y, x]);
      expect(parent.nodes, [a, y, x, b]);
      for (final child in parent.nodes) {
        expect(child.parentNode, same(parent));
      }
    });

    test('insertAll with fragment and duplicate reference to its child', () {
      final parent = Element.tag('div');
      final a = Element.tag('a');
      final x = Element.tag('span');
      final fragment = DocumentFragment()..append(x);
      parent.append(a);
      parent.nodes.insertAll(0, [fragment, x]);
      expect(parent.nodes, [x, a]);
      expect(fragment.nodes, isEmpty);
      expect(x.parentNode, same(parent));
    });

    test('insertAll with duplicate earlier sibling', () {
      final parent = Element.tag('div');
      final a = Element.tag('a');
      final b = Element.tag('b');
      parent.nodes.addAll([a, b]);
      parent.nodes.insertAll(1, [a, a]);
      expect(parent.nodes, [a, b]);
      expect(a.parentNode, same(parent));
      expect(b.parentNode, same(parent));
    });

    test('addAll with duplicate nodes keeps last occurrence', () {
      final parent = Element.tag('div');
      final a = Element.tag('a');
      final x = Element.tag('span');
      final y = Element.tag('em');
      parent.append(a);
      parent.nodes.addAll([x, y, x]);
      expect(parent.nodes, [a, y, x]);
      for (final child in parent.nodes) {
        expect(child.parentNode, same(parent));
      }
    });

    test('insert ignores stale parentNode not in list', () {
      final parent = Element.tag('div');
      final a = Element.tag('a');
      final x = Element.tag('span')..parentNode = parent;
      parent.append(a);
      parent.nodes.insert(0, x);
      expect(parent.nodes, [x, a]);
      expect(x.parentNode, same(parent));
    });

    test('operator []= ignores stale parentNode not in list', () {
      final parent = Element.tag('div');
      final a = Element.tag('a');
      final x = Element.tag('span')..parentNode = parent;
      parent.append(a);
      parent.nodes[0] = x;
      expect(parent.nodes, [x]);
      expect(a.parentNode, isNull);
      expect(x.parentNode, same(parent));
    });
  });

  group('bulk fragment insertion', () {
    test('reparentChildren keeps order and empties the source', () {
      final from = parseFragment('<p>א</p><hr><p>ב</p>');
      final to = Element.tag('article');
      from.reparentChildren(to);
      expect(from.nodes, isEmpty);
      expect(to.children.map((e) => e.localName), ['p', 'hr', 'p']);
      for (final node in to.nodes) {
        expect(node.parentNode, same(to));
      }
      to.reparentChildren(to);
      expect(to.children, hasLength(3));
    });

    test('inserting a large fragment moves all nodes once', () {
      final source = DocumentFragment();
      for (var i = 0; i < 1000; i++) {
        source.append(Element.tag('span')..id = '$i');
      }
      final destination = Element.tag('div');
      destination.nodes.addAll(source.nodes);
      expect(source.nodes, isEmpty);
      expect(destination.children.length, 1000);
      expect(destination.children.first.id, '0');
      expect(destination.children.last.id, '999');
    });

    test('innerHtml replaces children without stale parent pointers', () {
      final target = Element.tag('div');
      final old = Element.tag('b');
      target.append(old);
      target.innerHtml = '<i>חדש</i><span>טקסט</span>';
      expect(old.parentNode, isNull);
      expect(target.children.map((e) => e.localName), ['i', 'span']);
      expect(target.text, 'חדש' 'טקסט');
    });
  });
}
