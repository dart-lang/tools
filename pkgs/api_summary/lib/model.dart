// Copyright (c) 2026, the Dart project authors.  Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

/// Data model and text renderer for `package:api_summary`, usable on all
/// platforms without `dart:io`, `package:cli_util`, or running analysis.
library;

export 'src/api_declaration.dart';
export 'src/api_facet.dart';
export 'src/api_type.dart';
export 'src/js_facet.dart';
export 'src/meta_facet.dart';
export 'src/text_renderer.dart' show renderTextSummary;

/// Version of `package:api_summary`.
const String apiSummaryVersion = '1.4.0-wip';

/// Identifier (`'api_summary:$apiSummaryVersion'`) for downstream tools to
/// record which version of `package:api_summary` produced a summary.
const String apiSummaryToolVersion = 'api_summary:$apiSummaryVersion';
