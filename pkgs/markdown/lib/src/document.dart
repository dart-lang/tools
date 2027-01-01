// Copyright (c) 2017, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import 'dart:math';

import 'ast.dart';
import 'block_parser.dart';
import 'block_syntaxes/block_syntax.dart';
import 'extension_set.dart';
import 'inline_parser.dart';
import 'inline_syntaxes/inline_syntax.dart';
import 'line.dart';
import 'util.dart';

/// Maintains the context needed to parse a Markdown document.
class Document {
  final Map<String, LinkReference> linkReferences = {};

  /// Footnote ref count, keys are case-sensitive and added by define syntax.
  final footnoteReferences = <String, int>{};

  /// Footnote labels by appearing order.
  ///
  /// They are case-insensitive and added by ref syntax.
  final footnoteLabels = <String>[];

  Map<String, String>? _footnoteKeyByLower;
  final _footnoteLabelIndex = <String, int>{};

  /// Characters of destination and title text that reference links and
  /// images may still copy out of [linkReferences].
  ///
  /// Like cmark, the total is limited to the larger of the input size and
  /// 100,000 characters, so a definition referenced many times cannot make the
  /// output superlinear in the input.
  int _referenceExpansionBudget = _minReferenceExpansion;
  static const _minReferenceExpansion = 100000;

  final LinkBuilder? linkBuilder;
  final LinkBuilder? imageLinkBuilder;
  final bool encodeHtml;

  /// Whether to use default block syntaxes.
  final bool withDefaultBlockSyntaxes;

  /// Whether to use default inline syntaxes.
  ///
  /// Need to set both [withDefaultInlineSyntaxes] and [encodeHtml] to
  /// `false` to disable all inline syntaxes including html encoding syntaxes.
  final bool withDefaultInlineSyntaxes;

  final _blockSyntaxes = <BlockSyntax>{};
  final _inlineSyntaxes = <InlineSyntax>{};
  final bool hasCustomInlineSyntaxes;

  Iterable<BlockSyntax> get blockSyntaxes => _blockSyntaxes;

  Iterable<InlineSyntax> get inlineSyntaxes => _inlineSyntaxes;

  Document({
    Iterable<BlockSyntax>? blockSyntaxes,
    Iterable<InlineSyntax>? inlineSyntaxes,
    ExtensionSet? extensionSet,
    Resolver? linkResolver,
    LinkBuilder? linkBuilder,
    Resolver? imageLinkResolver,
    LinkBuilder? imageLinkBuilder,
    this.encodeHtml = true,
    this.withDefaultBlockSyntaxes = true,
    this.withDefaultInlineSyntaxes = true,
  }) : linkBuilder = linkBuilder ?? linkBuilderFromResolver(linkResolver),
       imageLinkBuilder =
           imageLinkBuilder ?? linkBuilderFromResolver(imageLinkResolver),
       hasCustomInlineSyntaxes =
           (inlineSyntaxes?.isNotEmpty ?? false) ||
           (extensionSet?.inlineSyntaxes.isNotEmpty ?? false) {
    if (blockSyntaxes != null) {
      _blockSyntaxes.addAll(blockSyntaxes);
    }
    if (inlineSyntaxes != null) {
      _inlineSyntaxes.addAll(inlineSyntaxes);
    }

    if (extensionSet == null) {
      if (withDefaultBlockSyntaxes) {
        _blockSyntaxes.addAll(ExtensionSet.commonMark.blockSyntaxes);
      }

      if (withDefaultInlineSyntaxes) {
        _inlineSyntaxes.addAll(ExtensionSet.commonMark.inlineSyntaxes);
      }
    } else {
      _blockSyntaxes.addAll(extensionSet.blockSyntaxes);
      _inlineSyntaxes.addAll(extensionSet.inlineSyntaxes);
    }
  }

  Resolver? get linkResolver => linkResolverFromBuilder(linkBuilder);
  Resolver? get imageLinkResolver => linkResolverFromBuilder(imageLinkBuilder);

  /// Parses the given [lines] of Markdown to a series of AST nodes.
  List<Node> parseLines(List<String> lines) =>
      parseLineList(lines.map(Line.new).toList());

  /// Parses the given [text] to a series of AST nodes.
  List<Node> parse(String text) => parseLineList(text.toLines());

  /// Parses the given [lines] of [Line] to a series of AST nodes.
  List<Node> parseLineList(List<Line> lines) {
    var length = 0;
    for (final line in lines) {
      length += line.content.length + 1;
    }
    _referenceExpansionBudget = max(length, _minReferenceExpansion);
    final nodes = BlockParser(lines, this).parseLines();
    _footnoteKeyByLower = null;
    _parseInlineContent(nodes);
    // Do filter after parsing inline as we need ref count.
    return _filterFootnotes(nodes);
  }

  /// Parses the given inline Markdown [text] to a series of AST nodes.
  List<Node> parseInline(String text) => InlineParser(text, this).parse();

  void _parseInlineContent(List<Node> nodes) {
    // Only lists that hold UnparsedContent are modified; `parsed` collects the
    // new content of such a list.
    final stack = <({List<Node> list, int index, List<Node>? parsed})>[
      (list: nodes, index: 0, parsed: null),
    ];
    outer:
    while (stack.isNotEmpty) {
      var (:list, :index, :parsed) = stack.removeLast();
      for (; index < list.length; index++) {
        final node = list[index];
        if (node is UnparsedContent) {
          parsed ??= list.sublist(0, index);
          parsed.addAll(parseInline(node.textContent));
          continue;
        }
        parsed?.add(node);
        if (node is Element) {
          if (node.children case final children?) {
            stack.add((list: list, index: index + 1, parsed: parsed));
            stack.add((list: children, index: 0, parsed: null));
            continue outer;
          }
        }
      }
      if (parsed != null) {
        list.replaceRange(0, list.length, parsed);
      }
    }
  }

  /// Footnotes could be defined in arbitrary positions of a document, we need
  /// to distinguish them and put them behind; and every footnote definition
  /// may have multiple backrefs, we need to append backrefs for it.
  List<Node> _filterFootnotes(List<Node> nodes) {
    final footnotes = <Element>[];
    final blocks = <Node>[];
    for (final node in nodes) {
      if (node is Element &&
          node.tag == 'li' &&
          footnoteReferences.containsKey(node.footnoteLabel)) {
        final label = node.footnoteLabel;
        var count = 0;
        if (label != null && (count = footnoteReferences[label] ?? 0) > 0) {
          footnoteReferences[label] = 0;
          footnotes.add(node);
          final children = node.children;
          if (children != null) {
            _appendBackref(children, Uri.encodeComponent(label), count);
          }
        }
      } else {
        blocks.add(node);
      }
    }

    if (footnotes.isNotEmpty) {
      // Sort footnotes by appearing order.
      footnotes.sort((l, r) {
        // HTML IDs are URI-encoded, but the reference order uses raw labels.
        final labelL = l.footnoteLabel?.toLowerCase();
        final labelR = r.footnoteLabel?.toLowerCase();
        return (_footnoteLabelIndex[labelL] ?? 0) -
            (_footnoteLabelIndex[labelR] ?? 0);
      });
      final list = Element('ol', <Node>[...footnotes]);

      // Ignore GFM attribute: <data-footnotes>.
      final section = Element('section', [list])
        ..attributes['class'] = 'footnotes';
      blocks.add(section);
    }
    return blocks;
  }

  /// Generate backref nodes, append them to footnote definition's last child.
  void _appendBackref(List<Node> children, String ref, int count) {
    final refs = [
      for (var i = 0; i < count; i++) ...[
        Text(' '),
        _ElementExt.footnoteAnchor(ref, i),
      ],
    ];
    if (children.isEmpty) {
      children.addAll(refs);
    } else {
      final last = children.last;
      if (last is Element && last.children != null) {
        last.children!.addAll(refs);
      } else if (last is Element) {
        children.addAll(refs);
      } else {
        children.last = Element('p', [last, ...refs]);
      }
    }
  }
}

extension _ElementExt on Element {
  static Element footnoteAnchor(String ref, int i) {
    final num = '${i + 1}';
    final suffix = i > 0 ? '-$num' : '';
    final e = Element.empty('tag');
    e.match;
    return Element('a', [
        Text('\u21a9'),
        if (i > 0)
          Element('sup', [Text(num)])..attributes['class'] = 'footnote-ref',
      ])
      // Ignore GFM's attributes:
      // <data-footnote-backref aria-label="Back to content">.
      ..attributes['href'] = '#fnref-$ref$suffix'
      ..attributes['class'] = 'footnote-backref';
  }

  String get match => tag;
}

/// A [link reference
/// definition](https://spec.commonmark.org/0.30/#link-reference-definitions).
class LinkReference {
  /// The [link label](https://spec.commonmark.org/0.30/#link-label).
  ///
  /// Temporarily, this class is also being used to represent the link data for
  /// an inline link (the destination and title), but this should change before
  /// the package is released.
  final String label;

  /// The [link destination](https://spec.commonmark.org/0.30/#link-destination).
  final String destination;

  /// The [link title](https://spec.commonmark.org/0.30/#link-title).
  final String? title;

  /// Construct a new [LinkReference], with all necessary fields.
  ///
  /// If the parsed link reference definition does not include a title, use
  /// `null` for the [title] parameter.
  LinkReference(this.label, this.destination, this.title);
}

/// Reference expansion accounting used by `LinkSyntax`, kept on the
/// [Document] because the limit applies to the document as a whole.
extension DocumentLinkReferences on Document {
  /// Charges the destination and title of [reference] to this document's
  /// reference expansion limit.
  ///
  /// Returns `false`, without charging, if that would exceed the limit.
  bool expandReference(LinkReference reference) {
    final length =
        reference.destination.length + (reference.title?.length ?? 0);
    if (length > _referenceExpansionBudget) return false;
    _referenceExpansionBudget -= length;
    return true;
  }
}

/// Footnote lookups used by `FootnoteRefSyntax`, cached on the [Document] so
/// that each reference costs O(1) instead of a scan over all definitions.
extension DocumentFootnotes on Document {
  /// Finds the footnote definition label whose lower-cased form is [key].
  ///
  /// When several definitions share a lower-cased label, the first one wins.
  String? findFootnoteLabel(String key) {
    var byLower = _footnoteKeyByLower;
    if (byLower == null) {
      byLower = <String, String>{};
      for (final k in footnoteReferences.keys) {
        byLower[k.toLowerCase()] ??= k;
      }
      _footnoteKeyByLower = byLower;
    }
    return byLower[key];
  }

  /// The 0-based position of [key] in [footnoteLabels], adding it if absent.
  int footnoteLabelOrdinal(String key) =>
      _footnoteLabelIndex.putIfAbsent(key, () {
        final index = footnoteLabels.length;
        footnoteLabels.add(key);
        return index;
      });
}
