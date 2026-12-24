// Part extensions and experiments (`regen:` in pubspec.yaml).

import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:regen/regen.dart';
import 'package:regen_examples/regen_generators.dart' show generators;
import 'package:regen/src/discovery.dart';
import 'package:regen/src/engine.dart' show FileResult;
import 'package:regen/src/resolver.dart';
import 'package:regen/unstable/analyzer_cache.dart';
import 'package:test/test.dart';

import 'fixture.dart';

const _import =
    "import 'package:regen_examples/regen_examples.dart';\n"
    "import 'ann.dart';\n";

/// The test generators' annotations.
const _annotations = '''
class Top { const Top(); }
class Kfg { const Kfg(); }
class Fill { const Fill(); }
class Adaptive { const Adaptive(); }
''';

const _noExperiment = 'regen:\n  experiments: []\n';

void main() {
  test('part_extension: the project\'s parts get that name', () async {
    final fx = await _fixture(
      {
        'lib/a.dart': '''
import 'package:regen_examples/regen_examples.dart';
part 'a.regen.dart';

@JsonCodable()
class A {
  final int x;
  A(this.x);
}
''',
        'bin/main.dart': '''
import 'package:fx/a.dart';
void main() => print(A.fromJson({'x': 1}).toJson());
''',
      },
      regen: 'regen:\n  part_extension: .regen.dart\n  experiments: [augmentations]\n',
    );
    final r = _a(await fx.generate());
    expect(r.writtenParts, [fx.path('lib/a.regen.dart')]);
    expect(File(fx.path('lib/a.g.dart')).existsSync(), isFalse);
    expect(fx.read('lib/a.regen.dart'), contains('augment class A'));
    expect(await fx.analyze(), isEmpty);
    expect(await fx.run(), '{x: 1}');
  });

  test('without augmentations: plain declarations only, plain Dart', () async {
    final fx = await _fixture(
      {
        'lib/a.dart':
            '''
$_import
part 'a.g.dart';

@Top()
class A {}

@JsonCodable()
class B {}

@Fill()
int answer();
''',
        'bin/main.dart': '''
import 'package:fx/a.dart';
void main() => print(describeA());
''',
      },
      regen: _noExperiment,
      with_: [_Top(), _Fill(), ...generators],
    );
    // The Dart tools without the experiment, too.
    fx.write('analysis_options.yaml', '');
    final r = _a(await fx.generate());
    expect(r.diagnostics.map((d) => d.message), [
      startsWith(
        '@JsonCodable adds members to B with an augmentation, a Dart '
        'experiment this project has not turned on.',
      ),
      startsWith('@Fill completes answer with an augmentation'),
    ]);
    final part = fx.read('lib/a.g.dart');
    expect(part, isNot(contains('augment')));
    expect(part, contains("String describeA() => 'A';"));
    expect(part, contains('// ignore_for_file: type=lint\n'));
    // What's left is the user's bodiless `answer` and the JsonCodable error.
    fx.write(
      'lib/a.dart',
      fx
          .read('lib/a.dart')
          .replaceAll(
            RegExp(
              r'@JsonCodable\(\)\nclass B \{\}\n\n@Fill\(\)\nint answer\(\);\n',
            ),
            '',
          ),
    );
    await fx.changed(['lib/a.dart']);
    expect(await fx.analyze(), isEmpty);
    expect(await fx.run(augmentations: false), 'A');
  });

  test('a generator can check whether augmentations are on', () async {
    for (final on in [true, false]) {
      final fx = await _fixture(
        {
          'lib/a.dart':
              '$_import\npart \'a.g.dart\';\n\n@Adaptive()\nclass A {}\n',
        },
        regen: on ? 'regen:\n  experiments: [augmentations]\n' : '',
        with_: [_Adaptive()],
      );
      final r = _a(await fx.generate());
      expect(r.diagnostics, isEmpty);
      expect(
        fx.read('lib/a.g.dart'),
        on
            ? contains('augment class A {\n  int get adaptive => 1;')
            : contains('int adaptive(A a) => 1;'),
      );
    }
  });

  test('a generator with its own part extension writes its own part', () async {
    final fx = await _fixture(
      {
        'lib/a.dart':
            '''
$_import
part 'a.kfg.dart';
part 'a.g.dart';

@Kfg()
@Top()
class A {}
''',
        'lib/b.dart':
            '''
$_import
part 'b.g.dart';

@Kfg()
class B {}
''',
        'lib/c.dart':
            '''
$_import
part 'c.kfg.dart';

class C {}
''',
        'bin/main.dart': '''
import 'package:fx/a.dart';
void main() => print('\${kfgA()} \${describeA()}');
''',
      },
      with_: [_Kfg(), _Top()],
    );
    final results = {
      for (final r in await fx.generate()) p.basename(r.source): r,
    };
    expect(
      results['a.dart']!.writtenParts.map(p.basename),
      unorderedEquals(['a.kfg.dart', 'a.g.dart']),
    );
    expect(fx.read('lib/a.kfg.dart'), contains("String kfgA() => 'kfg';"));
    expect(fx.read('lib/a.kfg.dart'), isNot(contains('describeA')));
    expect(fx.read('lib/a.g.dart'), contains('describeA'));
    expect(
      results['b.dart']!.diagnostics.single.message,
      "Add `part 'b.kfg.dart';` to use generators in this file.",
    );
    // A part with nothing in it keeps its directive valid.
    expect(results['c.dart']!.writtenParts.map(p.basename), ['c.kfg.dart']);
    expect(fx.engine.isGeneratedPath(fx.path('lib/x.kfg.dart')), isTrue);
    fx.write('lib/b.dart', fx.read('lib/b.dart').replaceAll('@Kfg()\n', ''));
    await fx.changed(['lib/b.dart']);
    expect(await fx.analyze(), isEmpty);
    expect(await fx.run(), 'kfg A');

    // Both parts of a deleted library go away.
    File(fx.path('lib/a.dart')).deleteSync();
    await fx.changed(['lib/a.dart']);
    expect(File(fx.path('lib/a.kfg.dart')).existsSync(), isFalse);
    expect(File(fx.path('lib/a.g.dart')).existsSync(), isFalse);
  });

  test("another generator's part is never overwritten or deleted", () async {
    const foreign =
        '// GENERATED CODE - DO NOT MODIFY BY HAND\n'
        "part of 'a.dart';\n";
    final fx = await _fixture(
      {
        'lib/a.dart': '$_import\npart \'a.g.dart\';\n\n@Top()\nclass A {}\n',
        'lib/a.g.dart': foreign,
        'lib/b.dart': "part 'b.g.dart';\n\nclass B {}\n",
        'lib/b.g.dart':
            "// GENERATED CODE - DO NOT MODIFY BY HAND\npart of 'b.dart';\n",
      },
      regen: 'regen:\n  part_extension: .g.dart\n',
      with_: [_Top()],
    );
    final results = {
      for (final r in await fx.generate()) p.basename(r.source): r,
    };
    expect(
      results['a.dart']!.diagnostics.single.message,
      '`a.g.dart` was not written by regen; delete it so regen can '
      'write it.',
    );
    expect(results['a.dart']!.written, isFalse);
    // No generator output for b: nothing to say about b.g.dart.
    expect(results['b.dart']!.diagnostics, isEmpty);
    expect(fx.read('lib/a.g.dart'), foreign);
    File(fx.path('lib/a.dart')).deleteSync();
    await fx.changed(['lib/a.dart']);
    expect(fx.read('lib/a.g.dart'), foreign);
    expect(fx.engine.orphanParts(['lib']), isEmpty);
  });

  test('a part checked out with CRLF line endings is current', () async {
    final fx = await _fixture(
      {'lib/a.dart': '$_import\npart \'a.g.dart\';\n\n@Top()\nclass A {}\n'},
      regen: '',
      with_: [_Top()],
    );
    expect(_a(await fx.generate()).written, isTrue);
    final crlf = fx.read('lib/a.g.dart').replaceAll('\n', '\r\n');
    fx.write('lib/a.g.dart', crlf);
    expect(_a(await fx.generate()).written, isFalse);
    expect(fx.read('lib/a.g.dart'), crlf);
  });

  test('rewriteParts writes only regen parts, unchanged', () async {
    const foreign =
        '// GENERATED CODE - DO NOT MODIFY BY HAND\n'
        "part of 'b.dart';\n";
    final fx = await _fixture(
      {
        'lib/a.dart': '$_import\npart \'a.g.dart\';\n\n@Top()\nclass A {}\n',
        'lib/b.dart': "part 'b.g.dart';\n\nclass B {}\n",
        'lib/b.g.dart': foreign,
      },
      regen: '',
      with_: [_Top()],
    );
    await fx.generate();
    final part = File(fx.path('lib/a.g.dart'));
    final text = part.readAsStringSync();
    final before = part.statSync().modified;
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    expect(fx.engine.rewriteParts(fx.path('lib/a.dart')), [part.path]);
    expect(part.readAsStringSync(), text);
    expect(part.statSync().modified.isAfter(before), isTrue);
    expect(fx.engine.rewriteParts(fx.path('lib/b.dart')), isEmpty);
    expect(fx.read('lib/b.g.dart'), foreign);
    expect(
      Directory(fx.path('lib'))
          .listSync()
          .where((f) => f.path.endsWith('.tmp')),
      isEmpty,
    );
  });

  test('pubspec.yaml changes are picked up by a running engine', () async {
    final fx = await _fixture(
      {
        'lib/a.dart':
            '$_import\npart \'a.regen.dart\';\n\n@Top()\nclass A {}\n',
      },
      regen: '',
      with_: [_Top()],
    );
    final first = _a(await fx.generate());
    expect(first.diagnostics.single.message, contains("part 'a.g.dart'"));
    // Make sure the modification time moves.
    await Future<void>.delayed(const Duration(milliseconds: 20));
    fx.write(
      'pubspec.yaml',
      '${fx.read('pubspec.yaml')}regen:\n  part_extension: .regen.dart\n',
    );
    final second = _a(await fx.generate());
    expect(second.diagnostics, isEmpty);
    expect(fx.read('lib/a.regen.dart'), contains('describeA'));
  });

  test('the runner imports the analyzer cache only with the experiment', () {
    final project = Project('/x');
    final sources = [GeneratorSource('package:m/regen_generators.dart', null)];
    final off = project.runnerProgram(sources);
    expect(off, isNot(contains('unstable')));
    expect(off, contains(']);'));
    final on = project.runnerProgram(sources, analyzerCache: true);
    expect(
      on,
      contains("import 'package:regen/unstable/analyzer_cache.dart';"),
    );
    expect(on, contains('], analysisContexts: persistentAnalysisContexts);'));
  });

  test('analyzer cache: summaries on disk only with the experiment', () async {
    const files = {
      'lib/a.dart': '''
import 'package:regen_examples/regen_examples.dart';
part 'a.g.dart';

class NoJson {}

@JsonCodable()
class A {
  final NoJson n;
  A(this.n);
}
''',
    };
    for (final cache in [false, true]) {
      final fx = await _fixture(
        files,
        contexts: cache ? persistentAnalysisContexts : null,
      );
      final r = _a(await fx.generate());
      // Resolved: the analyzer looked at NoJson.
      expect(r.diagnostics.single.message, contains('NoJson has no fromJson'));
      final dir = Directory(fx.path('.dart_tool/regen/analyzer'));
      expect(dir.existsSync() && dir.listSync().isNotEmpty, cache);
    }
  });
}

Future<Fixture> _fixture(
  Map<String, String> files, {
  List<Generator>? with_,
  String regen = 'regen:\n  experiments: [augmentations]\n',
  AnalysisContextsFactory? contexts,
}) async {
  final fx = await Fixture.create(
    {'lib/ann.dart': _annotations, ...files},
    with_: with_,
    regen: regen,
    contexts: contexts,
  );
  addTearDown(fx.dispose);
  return fx;
}

/// `String describe<Name>()`, a plain top-level function.
class _Top extends TypeGenerator {
  @override
  String get annotation => 'Top';

  @override
  void buildType(TypeTarget target, TypeBuilder out) =>
      out.addTopLevel("String describe${target.name}() => '${target.name}';");
}

/// Same, written to `.kfg.dart`.
class _Kfg extends TypeGenerator {
  @override
  String get annotation => 'Kfg';

  @override
  String get partExtension => '.kfg.dart';

  @override
  void buildType(TypeTarget target, TypeBuilder out) =>
      out.addTopLevel("String kfg${target.name}() => 'kfg';");
}

/// Completes a bodiless function (an augmentation).
class _Fill extends MemberGenerator {
  @override
  String get annotation => 'Fill';

  @override
  void buildMember(MemberTarget target, MemberBuilder out) =>
      out.complete('=> 42;');
}

/// A getter with augmentations, a function without.
class _Adaptive extends TypeGenerator {
  @override
  String get annotation => 'Adaptive';

  @override
  void buildType(TypeTarget target, TypeBuilder out) {
    if (target.augmentationsEnabled) {
      out.add('int get adaptive => 1;');
    } else {
      out.addTopLevel('int adaptive(${target.name} a) => 1;');
    }
  }
}

/// The result for lib/a.dart (ann.dart, mentioning the annotation names, has
/// one too).
FileResult _a(List<FileResult> results) =>
    results.singleWhere((r) => p.basename(r.source) == 'a.dart');
