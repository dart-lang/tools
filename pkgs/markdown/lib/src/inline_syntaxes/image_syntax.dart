// Copyright (c) 2022, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

import '../ast.dart';
import '../charcode.dart';
import '../inline_parser.dart';
import '../util.dart';
import 'delimiter_syntax.dart';
import 'link_syntax.dart';

/// Matches images like `![alternate text](url "optional title")` and
/// `![alternate text][label]`.
class ImageSyntax extends LinkSyntax {
  ImageSyntax({super.linkResolver, super.linkBuilder})
    : super(pattern: r'!\[', startCharacter: $exclamation);

  @override
  Iterable<Node>? close(
    InlineParser parser,
    covariant SimpleDelimiter opener,
    Delimiter? closer, {
    String? tag,
    required List<Node> Function() getChildren,
  }) {
    final nodes = super.close(
      parser,
      opener,
      closer,
      tag: tag,
      getChildren: getChildren,
    );
    // The alt text is escaped for an attribute only when the document encodes
    // HTML, so `encodeHtml: false` keeps it as plain text.
    if (nodes != null && parser.encodeHtml) {
      for (final node in nodes) {
        if (node case Element(tag: 'img', attributes: {'alt': final alt})) {
          node.attributes['alt'] = escapeAttributeCharactersValue(alt);
        }
      }
    }
    return nodes;
  }

  @override
  Element createNode(
    String destination,
    String? title, {
    required List<Node> Function() getChildren,
  }) {
    final element = Element.empty('img');
    final children = getChildren();
    element.attributes['src'] = normalizeLinkDestination(
      escapePunctuation(destination),
    );
    // See https://spec.commonmark.org/0.30/#image-description.
    // An image description may contain links. Fetch text from the alt
    // attribute if this nested link is an image.
    element.attributes['alt'] = children
        .map(
          (node) => switch (node) {
            Element(tag: 'img', attributes: {'alt': final alt}) => alt,
            _ => node.textContent,
          },
        )
        .join();
    if (title != null && title.isNotEmpty) {
      element.attributes['title'] = normalizeLinkTitle(title);
    }
    return element;
  }
}
