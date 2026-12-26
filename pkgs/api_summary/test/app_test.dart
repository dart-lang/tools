// Copyright (c) 2026, the Dart project authors. Please see the AUTHORS file
// for details. All rights reserved. Use of this source code is governed by a
// BSD-style license that can be found in the LICENSE file.

@Timeout.factor(3)
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:api_summary/api_summary.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';
import 'package:test_descriptor/test_descriptor.dart' as d;
import 'package:yaml/yaml.dart';

import 'test_utils.dart';

void main() {
  late Directory tempKernelDir;
  late String compiledCliDill;

  setUpAll(() async {
    final packageDir = _pkgDir();
    Directory.current = packageDir;
    tempKernelDir = Directory.systemTemp.createTempSync(
      'api_summary_cli_test_',
    );
    compiledCliDill = p.join(tempKernelDir.path, 'api_summary.dill');
    final compileRes = await Process.run(Platform.resolvedExecutable, [
      'compile',
      'kernel',
      if (Platform.packageConfig != null)
        '--packages=${Uri.parse(Platform.packageConfig!).toFilePath()}',
      p.join(packageDir, 'bin', 'api_summary.dart'),
      '-o',
      compiledCliDill,
    ], workingDirectory: packageDir);
    if (compileRes.exitCode != 0) {
      throw StateError(
        'Failed to compile bin/api_summary.dart to kernel:\n'
        '${compileRes.stderr}',
      );
    }
  });

  tearDownAll(() {
    if (tempKernelDir.existsSync()) {
      tempKernelDir.deleteSync(recursive: true);
    }
  });

  Future<ProcessResult> runCli(List<String> args) {
    final packageDir = _pkgDir();
    return Process.run(Platform.resolvedExecutable, [
      if (Platform.packageConfig != null)
        '--packages=${Platform.packageConfig}',
      compiledCliDill,
      ...args,
    ], workingDirectory: packageDir);
  }

  test('text output matches api.txt', expectApiSummaryClean);

  test(
    'json output matches api.json',
    () => expectApiSummaryClean(format: ApiSummaryFormat.json),
  );

  test(
    'yaml output matches api.yaml',
    () => expectApiSummaryClean(format: ApiSummaryFormat.yaml),
  );

  test(
    'checked-in api.json and api.yaml rehydrate to identical api.txt',
    () async {
      final pkgDir = _pkgDir();
      final expectedText = File(p.join(pkgDir, 'api.txt')).readAsStringSync();
      final jsonRaw = File(p.join(pkgDir, 'api.json')).readAsStringSync();
      final yamlRaw = File(p.join(pkgDir, 'api.yaml')).readAsStringSync();

      final fromJson = ApiSummary.fromJson(
        jsonDecode(jsonRaw) as Map<String, dynamic>,
      );
      final fromYaml = ApiSummary.fromJson(
        jsonDecode(jsonEncode(loadYaml(yamlRaw))) as Map<String, dynamic>,
      );

      expect(fromJson.toString(), equals(expectedText));
      expect(fromYaml.toString(), equals(expectedText));
      expect(fromYaml.toJson(), equals(fromJson.toJson()));

      final livePackage = await apiSummary(pkgDir);
      verifySummaryRoundTrip(livePackage);
    },
  );

  test('expectApiSummaryClean throws when golden file is missing', () async {
    final samplePkgDir = await _createSandboxPackage();
    final missingPath = p.join(samplePkgDir, 'missing_api.txt');
    await expectLater(
      expectApiSummaryClean(
        packagePath: samplePkgDir,
        goldenFilePath: missingPath,
      ),
      throwsA(
        isA<ApiSummaryVerificationException>()
            .having((e) => e.goldenFilePath, 'goldenFilePath', missingPath)
            .having((e) => e.expected, 'expected', isNull)
            .having(
              (e) => e.toString(),
              'toString',
              allOf(
                contains('does not exist'),
                contains('dart run api_summary --output=missing_api.txt'),
              ),
            ),
      ),
    );
  });

  test('expectApiSummaryClean throws with diff on mismatch', () async {
    final samplePkgDir = await _createSandboxPackage();
    File(
      p.join(samplePkgDir, 'api.txt'),
    ).writeAsStringSync('environment:\n  stale_line\n');

    await expectLater(
      expectApiSummaryClean(packagePath: samplePkgDir),
      throwsA(
        isA<ApiSummaryVerificationException>()
            .having((e) => e.expected, 'expected', contains('stale_line'))
            .having(
              (e) => e.toString(),
              'toString',
              allOf(
                contains('does not match the current public API'),
                contains('@@ line 2 @@'),
                contains('-   stale_line'),
                contains('dart run api_summary --write'),
              ),
            ),
      ),
    );
  });

  test('--omit-constant-values and --omit-dependency-constraints tolerate '
      'version bumps, and expectApiSummaryClean suggests the matching '
      'command', () async {
    final samplePkgDir = await _createSandboxPackage(
      dependencies: {'meta': '^1.0.0'},
      libFiles: {
        'sample_pkg.dart': """
import 'package:meta/meta.dart';

const version = '1.2.3';
Immutable marker() => const Immutable();
""",
      },
    );
    const customizer = ApiSummaryCustomizer(
      omitConstantValues: true,
      omitDependencyConstraints: true,
    );
    const flags = ['--omit-constant-values', '--omit-dependency-constraints'];

    final writeRes = await runCli(['-p', samplePkgDir, '--write', ...flags]);
    expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');
    final apiTxt = File(p.join(samplePkgDir, 'api.txt')).readAsStringSync();
    expect(apiTxt, contains('version (static const getter: String)\n'));
    expect(apiTxt, contains('package:meta/meta.dart:\n'));
    expect(apiTxt, isNot(contains('^1.0.0')));

    final checkRes = await runCli(['-p', samplePkgDir, '--check', ...flags]);
    expect(checkRes.exitCode, equals(0), reason: '${checkRes.stderr}');
    await expectApiSummaryClean(
      packagePath: samplePkgDir,
      customizer: customizer,
    );

    // A release bumps the constant and the dependency constraint; the golden
    // still matches.
    final libFile = File(p.join(samplePkgDir, 'lib', 'sample_pkg.dart'));
    libFile.writeAsStringSync(
      libFile.readAsStringSync().replaceFirst("'1.2.3'", "'1.2.4'"),
    );
    final pubspecFile = File(p.join(samplePkgDir, 'pubspec.yaml'));
    pubspecFile.writeAsStringSync(
      pubspecFile.readAsStringSync().replaceFirst('^1.0.0', '^1.1.0'),
    );
    final bumpedCheckRes = await runCli([
      '-p',
      samplePkgDir,
      '--check',
      ...flags,
    ]);
    expect(
      bumpedCheckRes.exitCode,
      equals(0),
      reason: '${bumpedCheckRes.stderr}',
    );
    await expectApiSummaryClean(
      packagePath: samplePkgDir,
      customizer: customizer,
    );

    // A real API change fails, and the suggested command keeps both flags.
    libFile.writeAsStringSync('${libFile.readAsStringSync()}void added() {}\n');
    const remediation =
        'dart run api_summary --omit-constant-values '
        '--omit-dependency-constraints --write';
    final staleCheckRes = await runCli([
      '-p',
      samplePkgDir,
      '--check',
      ...flags,
    ]);
    expect(staleCheckRes.exitCode, equals(1));
    expect(staleCheckRes.stderr, contains(remediation));
    await expectLater(
      expectApiSummaryClean(packagePath: samplePkgDir, customizer: customizer),
      throwsA(
        isA<ApiSummaryVerificationException>().having(
          (e) => e.message,
          'message',
          contains(remediation),
        ),
      ),
    );
  });

  test('expectApiSummaryClean and --check fail on lib/src/ non-public types '
      'unless allowNonPublicTypes is true', () async {
    final samplePkgDir = await _createSandboxPackage(
      libFiles: {
        'src/internal.dart': 'class HiddenType {}\n',
        'sample_pkg.dart': '''
import 'src/internal.dart';

HiddenType leak() => HiddenType();
''',
      },
    );

    final writeRes = await runCli(['-p', samplePkgDir, '--write']);
    expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');

    await expectLater(
      expectApiSummaryClean(packagePath: samplePkgDir),
      throwsA(
        isA<ApiSummaryVerificationException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('HiddenType'),
            contains('package:sample_pkg/src/internal.dart'),
          ),
        ),
      ),
    );

    final checkRes = await runCli(['-p', samplePkgDir, '--check']);
    expect(checkRes.exitCode, equals(1));
    expect(checkRes.stderr, contains('HiddenType'));
    expect(checkRes.stderr, contains('--allow-non-public-types'));

    final allowRes = await runCli([
      '-p',
      samplePkgDir,
      '--check',
      '--allow-non-public-types',
    ]);
    expect(allowRes.exitCode, equals(0), reason: '${allowRes.stderr}');

    await expectApiSummaryClean(
      packagePath: samplePkgDir,
      customizer: const ApiSummaryCustomizer(allowNonPublicTypes: true),
    );
  });

  test('expectApiSummaryClean and --check fail when primary barrel references '
      'types only exported by sibling libraries', () async {
    final samplePkgDir = await _createSandboxPackage(
      libFiles: {
        'src/shared_a.dart': 'class SameName {}\n',
        'src/shared_b.dart': 'class SameName {}\n',
        'protocol.dart': '''
export 'src/shared_a.dart';

class ProtocolPacket {}
enum ColumnType { text, integer }
class CallbackArg {}
class RecordFieldType {}
class BoundType {}
class AliasTarget {}
class ExtendedTarget {}
''',
        'sample_pkg.dart': '''
import 'protocol.dart' as proto;
import 'src/shared_b.dart';

export 'src/shared_b.dart';

class ResultSet<T extends proto.BoundType> {
  ResultSet({required proto.ProtocolPacket packet});
  List<proto.ColumnType> get columns => const [];
  (int, {proto.RecordFieldType meta}) readRow(
    void Function(proto.CallbackArg) onItem,
  ) => throw UnimplementedError();
  proto.SameName get wrongSameName => throw UnimplementedError();
  SameName get rightSameName => throw UnimplementedError();
}

typedef LeakedAlias = proto.AliasTarget;

extension LeakedExt on proto.ExtendedTarget {
  int get size => 0;
}
''',
      },
    );

    final writeRes = await runCli(['-p', samplePkgDir, '--write']);
    expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');

    await expectLater(
      expectApiSummaryClean(packagePath: samplePkgDir),
      throwsA(
        isA<ApiSummaryVerificationException>().having(
          (e) => e.message,
          'message',
          allOf([
            contains('package:sample_pkg/sample_pkg.dart'),
            contains('AliasTarget'),
            contains('BoundType'),
            contains('CallbackArg'),
            contains('ColumnType'),
            contains('ExtendedTarget'),
            contains('ProtocolPacket'),
            contains('RecordFieldType'),
            contains('SameName (package:sample_pkg/src/shared_a.dart'),
            contains('package:sample_pkg/protocol.dart'),
            isNot(contains('package:sample_pkg/src/shared_b.dart')),
          ]),
        ),
      ),
    );

    final checkRes = await runCli(['-p', samplePkgDir, '--check']);
    expect(checkRes.exitCode, equals(1));
    expect(checkRes.stderr, contains('ProtocolPacket'));

    await expectApiSummaryClean(
      packagePath: samplePkgDir,
      customizer: const ApiSummaryCustomizer(allowNonPublicTypes: true),
    );
  });

  test('expectApiSummaryClean and --check allow secondary entrypoints to '
      'reference primary barrel types', () async {
    final samplePkgDir = await _createSandboxPackage(
      libFiles: {
        'sample_pkg.dart': '''
class Request {}
typedef Handler = void Function(Request);
''',
        'sample_pkg_io.dart': '''
import 'sample_pkg.dart';

void serve(Handler handler, Request initial) {}
''',
      },
    );

    final writeRes = await runCli(['-p', samplePkgDir, '--write']);
    expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');

    await expectApiSummaryClean(packagePath: samplePkgDir);

    final checkRes = await runCli(['-p', samplePkgDir, '--check']);
    expect(checkRes.exitCode, equals(0), reason: '${checkRes.stderr}');
  });

  test(
    'expectApiSummaryClean and --check fail when primary barrel omits public '
    'sealed subtype exported by secondary barrel',
    () async {
      final pkgDir = await _createSandboxPackage(
        packageName: 'test',
        libFiles: {
          'src/s.dart': '''
sealed class S {}
final class Pub1 extends S {}
final class Pub2 extends S {}
''',
          'test.dart': "export 'src/s.dart' show S, Pub1;\n",
          'secondary.dart': "export 'src/s.dart' show Pub2;\n",
        },
      );

      final writeRes = await runCli(['-p', pkgDir, '--write']);
      expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');
      expect(
        File(p.join(pkgDir, 'api.txt')).readAsStringSync(),
        contains(
          'S (class extends Object, sealed (immediate subtypes: Pub1, Pub2))',
        ),
      );

      await expectLater(
        expectApiSummaryClean(packagePath: pkgDir),
        throwsA(
          isA<ApiSummaryVerificationException>().having(
            (e) => e.message,
            'message',
            allOf([
              contains('package:test/test.dart'),
              contains(
                'Pub2 (package:test/src/s.dart, '
                'exported by package:test/secondary.dart)',
              ),
              isNot(contains('Pub1 (')),
            ]),
          ),
        ),
      );

      final checkRes = await runCli(['-p', pkgDir, '--check']);
      expect(checkRes.exitCode, equals(1));
      expect(
        checkRes.stderr,
        allOf(
          contains('Pub2'),
          contains('exported by package:test/secondary.dart'),
        ),
      );

      final writeJsonRes = await runCli([
        '-p',
        pkgDir,
        '--write',
        '--format=json',
      ]);
      expect(
        writeJsonRes.exitCode,
        equals(0),
        reason: '${writeJsonRes.stderr}',
      );
      await expectLater(
        expectApiSummaryClean(
          packagePath: pkgDir,
          format: ApiSummaryFormat.json,
        ),
        throwsA(
          isA<ApiSummaryVerificationException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('Pub2'),
              contains('exported by package:test/secondary.dart'),
            ),
          ),
        ),
      );

      await expectApiSummaryClean(
        packagePath: pkgDir,
        customizer: const ApiSummaryCustomizer(allowNonPublicTypes: true),
      );
    },
  );

  test(
    'expectApiSummaryClean and --check pass on Regime 2 and Regime 3 private '
    'or unexported lib/src/ sealed subtypes',
    () async {
      final pkgDir = await _createSandboxPackage(
        packageName: 'test',
        libFiles: {
          'src/shapes.dart': '''
// ignore_for_file: unused_element
sealed class MixedShape {}
final class Circle extends MixedShape {}
final class UnexportedPolygon extends MixedShape {}
final class _PrivateShape extends MixedShape {}

sealed class OpaqueMode {}
final class UnexportedModeImpl extends OpaqueMode {}
final class _PrivateModeImpl extends OpaqueMode {}
''',
          'test.dart':
              "export 'src/shapes.dart' show MixedShape, Circle, OpaqueMode;\n",
        },
      );

      final writeRes = await runCli(['-p', pkgDir, '--write']);
      expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');
      expect(
        File(p.join(pkgDir, 'api.txt')).readAsStringSync(),
        allOf([
          contains(
            'MixedShape (class extends Object, '
            'sealed (immediate subtypes: Circle, <non-public>))',
          ),
          contains(
            'OpaqueMode (class extends Object, '
            'sealed (immediate subtypes: <non-public>))',
          ),
          isNot(contains('UnexportedPolygon')),
          isNot(contains('UnexportedModeImpl')),
        ]),
      );

      await expectApiSummaryClean(packagePath: pkgDir);

      final checkRes = await runCli(['-p', pkgDir, '--check']);
      expect(checkRes.exitCode, equals(0), reason: '${checkRes.stderr}');

      final writeJsonRes = await runCli([
        '-p',
        pkgDir,
        '--write',
        '--format=json',
      ]);
      expect(
        writeJsonRes.exitCode,
        equals(0),
        reason: '${writeJsonRes.stderr}',
      );
      await expectApiSummaryClean(
        packagePath: pkgDir,
        format: ApiSummaryFormat.json,
      );
      final checkJsonRes = await runCli([
        '-p',
        pkgDir,
        '--check',
        '--format=json',
      ]);
      expect(
        checkJsonRes.exitCode,
        equals(0),
        reason: '${checkJsonRes.stderr}',
      );
    },
  );

  test('expectApiSummaryClean reports both non-public types and unexported '
      'primary-barrel sibling types in one pass', () async {
    final samplePkgDir = await _createSandboxPackage(
      libFiles: {
        'src/private_writer.dart': 'class ByteWriter {}\n',
        'protocol.dart': 'class PacketOk {}\n',
        'sample_pkg.dart': '''
import 'protocol.dart';
import 'src/private_writer.dart';

PacketOk send(ByteWriter writer) => PacketOk();
''',
      },
    );

    final writeRes = await runCli(['-p', samplePkgDir, '--write']);
    expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');

    await expectLater(
      expectApiSummaryClean(packagePath: samplePkgDir),
      throwsA(
        isA<ApiSummaryVerificationException>().having(
          (e) => e.message,
          'message',
          allOf(contains('ByteWriter'), contains('PacketOk')),
        ),
      ),
    );
  });

  test(
    'expectApiSummaryClean allows opaque extension types and part files, and '
    'flags exposed representation types across formats',
    () async {
      final samplePkgDir = await _createSandboxPackage(
        libFiles: {
          'src/internal.dart': 'class InternalRep {}\n',
          'src/part_impl.dart': '''
part of '../sample_pkg.dart';

class PartDefined {}
''',
          'protocol.dart': '''
class SiblingRep {}
class LeakySiblingRep {}
''',
          'protocol_extra.dart':
              "export 'protocol.dart' show LeakySiblingRep;\n",
          'sample_pkg.dart': '''
import 'protocol.dart';
import 'src/internal.dart';

part 'src/part_impl.dart';

extension type SafeInternal._(InternalRep _rep) {
  factory SafeInternal.create() => SafeInternal._(InternalRep());
  int get id => 0;
}

extension type SafeSibling._(SiblingRep _rep) {
  factory SafeSibling.create() => SafeSibling._(SiblingRep());
  PartDefined get fromPart => PartDefined();
}
''',
        },
      );

      final writeJson = await runCli([
        '-p',
        samplePkgDir,
        '--write',
        '--format=json',
      ]);
      expect(writeJson.exitCode, equals(0), reason: '${writeJson.stderr}');
      await expectApiSummaryClean(
        packagePath: samplePkgDir,
        format: ApiSummaryFormat.json,
      );

      File(p.join(samplePkgDir, 'lib', 'sample_pkg.dart')).writeAsStringSync('''
import 'protocol.dart';
import 'src/internal.dart';

part 'src/part_impl.dart';

extension type SafeInternal._(InternalRep _rep) {
  int get id => 0;
}

extension type LeakyHandle(LeakySiblingRep rep) {}
''');

      await expectLater(
        expectApiSummaryClean(
          packagePath: samplePkgDir,
          format: ApiSummaryFormat.json,
        ),
        throwsA(
          isA<ApiSummaryVerificationException>().having(
            (e) => e.message,
            'message',
            allOf([
              contains(
                'LeakySiblingRep (package:sample_pkg/protocol.dart, '
                'exported by package:sample_pkg/protocol_extra.dart)',
              ),
              isNot(contains('InternalRep')),
              isNot(contains('PartDefined')),
            ]),
          ),
        ),
      );
    },
  );

  test(
    'packages without a primary barrel allow cross-entrypoint types',
    () async {
      final samplePkgDir = await _createSandboxPackage(
        libFiles: {
          'core.dart': 'class CoreType {}\n',
          'io.dart': '''
import 'core.dart';

void serve(CoreType value) {}
''',
        },
      );

      final writeRes = await runCli(['-p', samplePkgDir, '--write']);
      expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');
      await expectApiSummaryClean(packagePath: samplePkgDir);
    },
  );

  test('expectApiSummaryClean and --check allow non-public types named only '
      'by @internal and @visibleForTesting members', () async {
    const restricted = '''
import 'package:meta/meta.dart';

import 'src/internal.dart';

class Agent {
  @internal
  Agent({HiddenMapper mapper = const HiddenMapper()});

  @visibleForTesting
  HiddenHelper get helper => HiddenHelper();
}

@internal
HiddenTop internalTop() => HiddenTop();

@internal
class InternalHolder {
  HiddenHeld get held => HiddenHeld();
}
''';
    final samplePkgDir = await _createSandboxPackage(
      libFiles: {
        'src/internal.dart': '''
class HiddenMapper {
  const HiddenMapper();
}

class HiddenHelper {}

class HiddenTop {}

class HiddenHeld {}

class StillLeaked {}
''',
        'sample_pkg.dart': restricted,
      },
    );

    final writeRes = await runCli(['-p', samplePkgDir, '--write']);
    expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');
    expect(
      File(p.join(samplePkgDir, 'api.txt')).readAsStringSync(),
      allOf(
        contains('HiddenMapper (non-public)'),
        contains('HiddenHelper (non-public)'),
      ),
    );

    await expectApiSummaryClean(packagePath: samplePkgDir);
    final checkRes = await runCli(['-p', samplePkgDir, '--check']);
    expect(checkRes.exitCode, equals(0), reason: '${checkRes.stderr}');

    File(p.join(samplePkgDir, 'lib', 'sample_pkg.dart')).writeAsStringSync('''
$restricted
StillLeaked leak() => StillLeaked();

HiddenHelper alsoLeaked() => HiddenHelper();
''');

    await expectLater(
      expectApiSummaryClean(packagePath: samplePkgDir),
      throwsA(
        isA<ApiSummaryVerificationException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('StillLeaked'),
            contains('HiddenHelper'),
            isNot(contains('HiddenMapper')),
            isNot(contains('HiddenTop')),
            isNot(contains('HiddenHeld')),
          ),
        ),
      ),
    );
  });

  test('expectApiSummaryClean and --check allow @experimental primary-barrel '
      'members to name types exported by a sibling library', () async {
    const experimentalOnly = '''
import 'package:meta/meta.dart';

import 'src/streams.dart';

class Action {
  @experimental
  BidiStream streamBidi() => BidiStream();
}

@experimental
BidiStream openBidi() => BidiStream();
''';
    final samplePkgDir = await _createSandboxPackage(
      libFiles: {
        'src/streams.dart': '''
import 'package:meta/meta.dart';

@experimental
final class BidiStream {}
''',
        'src/hidden.dart': 'class Unexported {}\n',
        'experimental.dart': '''
@experimental
library;

import 'package:meta/meta.dart';

export 'src/streams.dart';
''',
        'sample_pkg.dart': experimentalOnly,
      },
    );

    final writeRes = await runCli(['-p', samplePkgDir, '--write']);
    expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');

    await expectApiSummaryClean(packagePath: samplePkgDir);
    final checkRes = await runCli(['-p', samplePkgDir, '--check']);
    expect(checkRes.exitCode, equals(0), reason: '${checkRes.stderr}');

    File(p.join(samplePkgDir, 'lib', 'sample_pkg.dart')).writeAsStringSync('''
$experimentalOnly
BidiStream stable() => BidiStream();
''');

    await expectLater(
      expectApiSummaryClean(packagePath: samplePkgDir),
      throwsA(
        isA<ApiSummaryVerificationException>().having(
          (e) => e.message,
          'message',
          contains(
            'BidiStream (package:sample_pkg/src/streams.dart, '
            'exported by package:sample_pkg/experimental.dart)',
          ),
        ),
      ),
    );

    File(p.join(samplePkgDir, 'lib', 'sample_pkg.dart')).writeAsStringSync('''
import 'src/hidden.dart';
$experimentalOnly
@experimental
Unexported peek() => Unexported();
''');

    await expectLater(
      expectApiSummaryClean(packagePath: samplePkgDir),
      throwsA(
        isA<ApiSummaryVerificationException>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('Unexported (package:sample_pkg/src/hidden.dart)'),
            isNot(contains('BidiStream')),
          ),
        ),
      ),
    );
  });

  test('expectApiSummaryClean and --check allow library-private supertype, '
      'mixin, and superclass constraint declarations', () async {
    final samplePkgDir = await _createSandboxPackage(
      libFiles: {
        'src/internal.dart': '''
class HiddenReturn {}
class HiddenField {}

abstract class _PrivateBase {
  const _PrivateBase();
}

mixin _PrivateMixin {
  int get helper => 1;
}

class PublicWidget extends _PrivateBase with _PrivateMixin {
  const PublicWidget();
}

class LeakyWidget extends _PrivateBase {
  HiddenReturn get leaked => HiddenReturn();
}

class _PrivateWithLeak {
  HiddenField get field => HiddenField();
}

class StillLeaky extends _PrivateWithLeak {}

mixin PublicMixin on _PrivateBase {}
''',
        'sample_pkg.dart': '''
export 'src/internal.dart'
    show PublicWidget, LeakyWidget, StillLeaky, PublicMixin;
''',
      },
    );

    final writeRes = await runCli(['-p', samplePkgDir, '--write']);
    expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');

    await expectLater(
      expectApiSummaryClean(packagePath: samplePkgDir),
      throwsA(
        isA<ApiSummaryVerificationException>().having(
          (e) => e.message,
          'message',
          allOf([
            contains('HiddenReturn'),
            isNot(contains('_PrivateBase')),
            isNot(contains('_PrivateMixin')),
            isNot(contains('_PrivateWithLeak')),
          ]),
        ),
      ),
    );

    await expectLater(
      expectApiSummaryClean(
        packagePath: samplePkgDir,
        customizer: const ApiSummaryCustomizer(
          includeImplicitNonPublicMembers: true,
        ),
      ),
      throwsA(
        isA<ApiSummaryVerificationException>().having(
          (e) => e.message,
          'message',
          allOf([
            contains('HiddenReturn'),
            contains('HiddenField'),
            isNot(contains('_PrivateBase')),
            isNot(contains('_PrivateMixin')),
            isNot(contains('_PrivateWithLeak')),
          ]),
        ),
      ),
    );
  });

  test('expectApiSummaryClean and --check allow library-private types only '
      'in supertype/mixin clauses, still flagging value signatures', () async {
    final samplePkgDir = await _createSandboxPackage(
      libFiles: {
        'src/internal.dart': '''
class _PrivateBase {}
class _PrivateArg {}

class Good extends _PrivateBase {
  const Good();
}

class Bad {
  _PrivateArg get leaked => _PrivateArg();
}
''',
        'sample_pkg.dart': "export 'src/internal.dart' show Good, Bad;\n",
      },
    );

    final writeRes = await runCli(['-p', samplePkgDir, '--write']);
    expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');

    await expectLater(
      expectApiSummaryClean(packagePath: samplePkgDir),
      throwsA(
        isA<ApiSummaryVerificationException>().having(
          (e) => e.message,
          'message',
          allOf([contains('_PrivateArg'), isNot(contains('_PrivateBase'))]),
        ),
      ),
    );
  });

  test('expectApiSummaryClean and --check allow primary-barrel types exported '
      'via typedef alias', () async {
    final samplePkgDir = await _createSandboxPackage(
      libFiles: {
        'src/button.dart': '''
enum RawButtonSize { sm, md }
class RawTheme {}
''',
        'engine.dart': "export 'src/button.dart';\n",
        'sample_pkg.dart': '''
import 'src/button.dart';

typedef PublicButtonSize = RawButtonSize;
typedef PublicTheme = RawTheme;

class PublicButton {
  const PublicButton({this.size});
  final PublicButtonSize? size;
  PublicTheme get theme => PublicTheme();
}
''',
      },
    );

    final writeRes = await runCli(['-p', samplePkgDir, '--write']);
    expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');

    await expectApiSummaryClean(packagePath: samplePkgDir);
    final checkRes = await runCli(['-p', samplePkgDir, '--check']);
    expect(checkRes.exitCode, equals(0), reason: '${checkRes.stderr}');
  });

  test('expectApiSummaryClean and --check allow typedef alias to satisfy '
      'primary-barrel check without forgiving unrelated gaps', () async {
    final samplePkgDir = await _createSandboxPackage(
      libFiles: {
        'src/types.dart': '''
class AliasedType {}
class UnaliasedType {}
class GenericBox<T> {}
''',
        'engine.dart': "export 'src/types.dart';\n",
        'sample_pkg.dart': '''
import 'src/types.dart';

typedef PublicAliased = AliasedType;
typedef PublicBox = GenericBox<int>;

class Surface {
  PublicAliased get ok => PublicAliased();
  PublicBox get box => PublicBox();
  UnaliasedType get missing => UnaliasedType();
}
''',
      },
    );

    final writeRes = await runCli(['-p', samplePkgDir, '--write']);
    expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');

    await expectLater(
      expectApiSummaryClean(packagePath: samplePkgDir),
      throwsA(
        isA<ApiSummaryVerificationException>().having(
          (e) => e.message,
          'message',
          allOf([
            contains('UnaliasedType'),
            contains('GenericBox'),
            isNot(contains('AliasedType')),
          ]),
        ),
      ),
    );
  });

  test('CLI --write and --check round-trip in sandbox package', () async {
    final samplePkgDir = await _createSandboxPackage();

    // 1. --check fails with exit code 1 before api.txt exists
    final checkMissing = await runCli(['-p', samplePkgDir, '--check']);
    expect(checkMissing.exitCode, equals(1));
    expect(checkMissing.stderr, contains('does not exist'));
    expect(checkMissing.stderr, contains('dart run api_summary --write'));

    // 2. --write creates api.txt
    final writeRes = await runCli(['-p', samplePkgDir, '--write']);
    expect(writeRes.exitCode, equals(0), reason: '${writeRes.stderr}');
    final generatedFile = File(p.join(samplePkgDir, 'api.txt'));
    expect(generatedFile.existsSync(), isTrue);
    expect(
      generatedFile.readAsStringSync(),
      contains('add (function: int Function(int, int))'),
    );

    // 3. --check now succeeds with exit code 0
    final checkClean = await runCli(['-p', samplePkgDir, '--check']);
    expect(checkClean.exitCode, equals(0), reason: '${checkClean.stderr}');

    // 4. Relative -o with -p resolves relative to packagePath for writing
    final writeCustom = await runCli([
      '-p',
      samplePkgDir,
      '-o',
      'custom_api.txt',
    ]);
    expect(writeCustom.exitCode, equals(0), reason: '${writeCustom.stderr}');
    expect(File(p.join(samplePkgDir, 'custom_api.txt')).existsSync(), isTrue);

    // 5. Mutually exclusive flag combinations exit with code 64
    for (final (args, expectedMessage) in [
      (
        ['-p', samplePkgDir, '--write', '--check'],
        'Cannot specify both --write and --check.',
      ),
      (
        ['-p', samplePkgDir, '--write', '-o', 'custom_api.txt'],
        'Cannot specify both --write and --output.',
      ),
      (
        ['-p', samplePkgDir, '--check', '-o', 'custom_api.txt'],
        'Cannot specify both --check and --output.',
      ),
      (
        ['-p', samplePkgDir, '--allow-non-public-types'],
        '--allow-non-public-types can only be used with --check.',
      ),
      (
        ['-p', samplePkgDir, '--write', '--allow-non-public-types'],
        '--allow-non-public-types can only be used with --check.',
      ),
      (
        ['some_positional_arg'],
        'Unexpected positional arguments: "some_positional_arg".',
      ),
    ]) {
      final res = await runCli(args);
      expect(res.exitCode, equals(64), reason: 'Args: $args');
      expect(res.stderr, contains(expectedMessage), reason: 'Args: $args');
    }
  });

  test('throws ArgumentError on missing pubspec.yaml', () async {
    await expectLater(
      apiSummary('/non_existent_directory_12345'),
      throwsArgumentError,
    );
  });

  test('exits with code 64 on invalid arguments', () async {
    final result = await runCli(['--invalid-option']);

    expect(result.exitCode, equals(64));
    expect(result.stderr, contains('Usage: api_summary'));
  });

  test('exits with code 64 on invalid pubspec.yaml', () async {
    await d.file('pubspec.yaml', 'not_a_map').create();

    final result = await runCli(['-p', d.sandbox]);

    expect(result.exitCode, equals(64));
    expect(result.stderr, contains('Failed to parse pubspec.yaml'));
  });

  test(
    'exits with code 64 when no analysis context is found (missing lib/)',
    () async {
      await d.file('pubspec.yaml', 'name: foo\n').create();

      final result = await runCli(['-p', d.sandbox]);

      expect(result.exitCode, equals(64));
      expect(result.stderr, contains('No "lib" directory found'));
    },
  );
}

Future<String> _createSandboxPackage({
  String packageName = 'sample_pkg',
  Map<String, String> libFiles = const {
    'sample_pkg.dart': 'int add(int a, int b) => a + b;\n',
  },
  // Only `meta` is resolvable in the sandbox's package config.
  Map<String, String> dependencies = const {},
}) async {
  final pkgDir = p.join(d.sandbox, 'pkg');
  final dependenciesYaml = [
    if (dependencies.isNotEmpty) 'dependencies:\n',
    for (final MapEntry(:key, :value) in dependencies.entries)
      '  $key: $value\n',
  ].join();
  final metaLibUri = Isolate.resolvePackageUriSync(
    Uri.parse('package:meta/meta.dart'),
  );
  await d.dir('pkg', [
    d.file(
      'pubspec.yaml',
      'name: $packageName\nenvironment:\n  sdk: ^3.12.0\n$dependenciesYaml',
    ),
    d.dir('.dart_tool', [
      d.file(
        'package_config.json',
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {
              'name': packageName,
              'rootUri': '../',
              'packageUri': 'lib/',
              'languageVersion': '3.12',
            },
            if (metaLibUri != null)
              {
                'name': 'meta',
                'rootUri': metaLibUri.resolve('..').toString(),
                'packageUri': 'lib/',
              },
          ],
        }),
      ),
    ]),
  ]).create();
  for (final MapEntry(:key, :value) in libFiles.entries) {
    final file = File(p.join(pkgDir, 'lib', key));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(value);
  }
  return pkgDir;
}

// Dynamically locate the api_summary package root
String _pkgDir() {
  var packageDir = p.normalize(p.absolute(Directory.current.path));
  if (!_isApiSummaryDir(packageDir)) {
    for (final dir in ['pkgs', 'pkg']) {
      final candidate = p.join(packageDir, dir, 'api_summary');
      if (_isApiSummaryDir(candidate)) {
        packageDir = candidate;
        break;
      }
    }
  }

  return packageDir;
}

bool _isApiSummaryDir(String dir) {
  final pubspec = File(p.join(dir, 'pubspec.yaml'));
  if (!pubspec.existsSync()) return false;
  return pubspec.readAsStringSync().contains('name: api_summary');
}
