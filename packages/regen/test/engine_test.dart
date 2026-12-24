import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:regen/regen.dart';
import 'package:regen_examples/regen_generators.dart' show generators;
import 'package:regen/src/engine.dart';
import 'package:test/test.dart';

import 'fixture.dart';

const _import = "import 'package:regen_examples/regen_examples.dart';\n";

void main() {
  late Fixture fx;

  test('JsonCodable + Data round trip on the VM, analyzer clean', () async {
    fx = await _fixture({
      'lib/m.dart':
          '''
$_import
part 'm.g.dart';

enum Kind { a, b }

@JsonCodable(fieldRename: 'snake')
@Data()
class Item {
  final String itemName;
  final Kind kind;
  final List<int> sizes;
  final Map<String, List<double>>? scores;
  final Item? parent;
  final DateTime? at;
  Item(this.itemName, this.kind,
      {this.sizes = const [], this.scores, this.parent, this.at});
}

class Pair(final int a, final String b) {}

@Data()
class Wrapped(final List<Item> items, {final String? note}) {}
''',
      'bin/main.dart': '''
import 'dart:convert';
import 'package:fx/m.dart';

void main() {
  final json = {
    'item_name': 'x',
    'kind': 'b',
    'sizes': [1, 2],
    'scores': {'q': [1.5]},
    'parent': {'item_name': 'p', 'kind': 'a', 'sizes': <int>[], 'scores': null, 'parent': null, 'at': null},
    'at': '2026-01-02T00:00:00.000',
  };
  final item = Item.fromJson(json);
  print(jsonEncode(item.toJson()) == jsonEncode(json));
  print(item == Item.fromJson(jsonDecode(jsonEncode(json)) as Map<String, Object?>));
  print(item.copyWith(itemName: 'y').itemName);
  final w = Wrapped([item], note: 'n');
  print(w == w.copyWith() && w.copyWith(note: 'm').note == 'm');
}
''',
    });
    final results = await fx.generate();
    expect(results.single.diagnostics, isEmpty);
    expect(fx.read('lib/m.g.dart'), contains("Kind.values.byName("));
    expect(await fx.analyze(), isEmpty);
    expect(await fx.run(), 'true\ntrue\ny\ntrue');
  });

  test('regenerates dependents when a referenced type changes', () async {
    fx = await _fixture({
      'lib/k.dart': 'enum K { x, y }\n',
      'lib/a.dart':
          '''
$_import
import 'k.dart';
part 'a.g.dart';

@JsonCodable()
class A {
  final K k;
  A(this.k);
}
''',
    });
    await fx.generate();
    expect(fx.read('lib/a.g.dart'), contains('K.values.byName('));

    fx.write('lib/k.dart', '''
class K {
  final String v;
  K(this.v);
  factory K.fromJson(Map<String, Object?> json) => K(json['v'] as String);
  Map<String, Object?> toJson() => {'v': v};
}
''');
    final results = await fx.changed(['lib/k.dart']);
    expect(results.map((r) => r.source), [fx.path('lib/a.dart')]);
    expect(results.single.written, isTrue);
    expect(fx.read('lib/a.g.dart'), contains('K.fromJson('));
  });

  test('diagnostics: location, missing fromJson, missing part', () async {
    fx = await _fixture({
      'lib/a.dart':
          '''
$_import
part 'a.g.dart';

class NoJson {}

@JsonCodable()
class A {
  final NoJson n;
  final x;
  A(this.n, this.x);
}
''',
      'lib/b.dart':
          '''
$_import

@Data()
class B {}
''',
    });
    final results = {
      for (final r in await fx.generate()) p.basename(r.source): r,
    };
    final a = results['a.dart']!.diagnostics.map(
      (d) => _posix(d.format(fx.root)),
    );
    expect(a, [
      'lib/a.dart:10:9: Error: [JsonCodable] Declare the type of `x`',
      'lib/a.dart:9:16: Error: [JsonCodable] NoJson has no fromJson '
          'constructor; give it one or annotate it with @JsonCodable()',
    ]);
    final b = results['b.dart']!;
    expect(b.diagnostics.single.message, contains("part 'b.g.dart'"));
    expect(b.written, isFalse);
  });

  test(
    'annotation with the same name from another library is ignored',
    () async {
      fx = await _fixture({
        'lib/own.dart': 'class Data { const Data(); }\n',
        'lib/a.dart': '''
import 'own.dart';
part 'a.g.dart';

@Data()
class A {}
''',
        'lib/b.dart': '''
import 'package:regen_examples/regen_examples.dart' as r;
part 'b.g.dart';

@r.Data()
class B {}
''',
      });
      await fx.generate();
      expect(fx.read('lib/a.g.dart'), isNot(contains('augment class A')));
      expect(fx.read('lib/b.g.dart'), contains('augment class B'));
    },
  );

  test('Memoize, EnumHelpers on the VM', () async {
    fx = await _fixture({
      'lib/m.dart':
          '''
$_import
part 'm.g.dart';

int calls = 0;

@Memoize()
int slow(int x, [int add = 10]);
int _slow(int x, [int add = 10]) {
  calls++;
  return x + add;
}

class C {
  @Memoize(impl: 'compute')
  static String label(String s, {bool loud = false});
  static String compute(String s, {bool loud = false}) {
    calls++;
    return loud ? s.toUpperCase() : s;
  }
}

@EnumHelpers()
enum Dir { up, down }
''',
      'bin/main.dart': '''
import 'package:fx/m.dart';

void main() {
  print([slow(1), slow(1), slow(1, 5), calls].join(','));
  print([C.label('a'), C.label('a'), C.label('a', loud: true), calls].join(','));
  print([Dir.up.isUp, Dir.tryParse('down'), Dir.down.when(up: () => 1, down: () => 2)].join(','));
}
''',
    });
    final results = await fx.generate();
    expect(results.expand((r) => r.diagnostics), isEmpty);
    expect(await fx.analyze(), isEmpty);
    expect(await fx.run(), '11,11,6,2\na,a,A,4\ntrue,Dir.down,2');
  });

  test('Memoize requires a declaration without body', () async {
    fx = await _fixture({
      'lib/m.dart':
          '''
$_import
part 'm.g.dart';

@Memoize()
int f(int x) => x;
''',
    });
    final r = (await fx.generate()).single;
    expect(
      _posix(r.diagnostics.single.format(fx.root)),
      startsWith('lib/m.dart:5:1: Error: [Memoize] Declare `f` without'),
    );
  });

  test(
    'generator exceptions become diagnostics, other generators still run',
    () async {
      fx = await _fixture({
        'lib/m.dart':
            '''
$_import
part 'm.g.dart';

@EnumHelpers()
@Data()
class X {}
''',
      });
      final r = (await fx.generate()).single;
      expect(r.diagnostics.single.message, contains('only applies to enums'));
      expect(fx.read('lib/m.g.dart'), contains('augment class X'));
    },
  );

  test(
    'unsaved editor content drives the output; syntax errors skip',
    () async {
      fx = await _fixture({
        'lib/k.dart': 'enum K { x }\n',
        'lib/a.dart':
            '''
$_import
import 'k.dart';
part 'a.g.dart';

@JsonCodable()
class A {
  final int n;
  A(this.n);
}
''',
      });
      await fx.generate();
      final path = fx.path('lib/a.dart');
      final edited = fx
          .read('lib/a.dart')
          .replaceFirst(
            'final int n;\n  A(this.n);',
            'final int n;\n  final K k;\n  A(this.n, this.k);',
          );
      fx.engine.resolver.overlay(path, edited);
      final r = await fx.engine.process(path, content: edited);
      expect(r!.written, isTrue);
      expect(fx.read('lib/a.g.dart'), contains('K.values.byName('));
      expect(
        fx.read('lib/a.dart'),
        isNot(contains('final K k')),
        reason: 'the source file is not touched',
      );

      final broken = edited.replaceFirst('final K k;', 'final K k');
      expect(await fx.engine.process(path, content: broken), isNull);
      expect(fx.read('lib/a.g.dart'), contains('K.values.byName('));
    },
  );

  test(
    'a part changed by someone else is regenerated from its library',
    () async {
      fx = await _fixture({
        'lib/a.dart':
            '''
$_import
part 'a.g.dart';

@Data()
class A {}
''',
      });
      await fx.generate();
      final good = fx.read('lib/a.g.dart');
      fx.write('lib/a.g.dart', '$good\n// from an unsaved buffer\n');
      final r = await fx.changed(['lib/a.g.dart']);
      expect(r.single.written, isTrue);
      expect(fx.read('lib/a.g.dart'), good);
    },
  );

  test('deleting a library deletes its part', () async {
    fx = await _fixture({
      'lib/a.dart':
          '''
$_import
part 'a.g.dart';

@Data()
class A {}
''',
    });
    await fx.generate();
    expect(File(fx.path('lib/a.g.dart')).existsSync(), isTrue);
    File(fx.path('lib/a.dart')).deleteSync();
    expect(await fx.changed(['lib/a.dart']), isEmpty);
    expect(File(fx.path('lib/a.g.dart')).existsSync(), isFalse);
  });

  test(
    'generate --check writes nothing and finds stale and orphan parts',
    () async {
      fx = await _fixture({
        'lib/a.dart':
            '''
$_import
part 'a.g.dart';

@Data()
class A {
  final int x;
  A(this.x);
}
''',
        'lib/gone.g.dart': '$generatedHeader\npart of \'gone.dart\';\n',
      });
      await fx.generate();
      final checker = RegenEngine(generators, root: fx.root, write: false);
      addTearDown(checker.dispose);
      expect(
        (await checker.processAll(['lib'])).where((r) => r.written),
        isEmpty,
      );
      expect(checker.orphanParts(['lib']), [fx.path('lib/gone.g.dart')]);

      final before = fx.read('lib/a.g.dart');
      fx.write('lib/a.dart', fx.read('lib/a.dart').replaceAll('x', 'y'));
      final stale = await checker.processAll(['lib']);
      expect(stale.single.written, isTrue);
      expect(fx.read('lib/a.g.dart'), before);
      File(fx.path('lib/a.dart')).deleteSync();
      await checker.process(fx.path('lib/a.dart'));
      expect(File(fx.path('lib/a.g.dart')).existsSync(), isTrue);
    },
  );

  test(
    'a library saved again while its generators run is regenerated',
    () async {
      final generator = _SaveAgain();
      fx = await Fixture.create(
        {
          'lib/a.dart':
              '''
$_import
part 'a.g.dart';

@SaveAgain()
class A {}
''',
        },
        with_: [generator],
      );
      addTearDown(fx.dispose);
      final r = await fx.generate();
      expect(r.single.written, isTrue);
      expect(generator.runs, 2);
      // The part is for the text on disk, not the one the first run saw.
      expect(fx.read('lib/a.g.dart'), contains('saved twice'));
    },
  );

  test('Data equality and hash for every collection shape', () async {
    fx = await _fixture({
      'lib/m.dart':
          '''
$_import
part 'm.g.dart';

@Data()
class D {
  final List<int> a;
  final Set<String>? b;
  final Map<String, int> c;
  final List<List<int>> d;
  final Map<String, List<int>>? e;
  final Iterable<int> f;
  D(this.a, this.b, this.c, this.d, this.e, this.f);
}
''',
      'bin/main.dart': '''
import 'package:fx/m.dart';

D make() => D([1, 2], {'x', 'y'}, {'k': 1}, [[1], [2, 3]], {'l': [1]}, [4]);

void main() {
  final x = make(), y = make();
  print([x == y, x.hashCode == y.hashCode].join(','));
  print(D([1, 2], {'y', 'x'}, {'k': 1}, [[1], [2, 3]], {'l': [1]}, [4]) == x);
  print([
    x == x.copyWith(a: [2, 1]),
    x == x.copyWith(c: {'k': 2}),
    x == x.copyWith(d: [[1], [2, 4]]),
    x == x.copyWith(e: {'l': [2]}),
    x == x.copyWith(f: [5]),
  ].join(','));
  final n = D([], null, {}, [], null, []);
  print(n == D([], null, {}, [], null, []) && n.hashCode == D([], null, {}, [], null, []).hashCode);
}
''',
    });
    final results = await fx.generate();
    expect(results.expand((r) => r.diagnostics), isEmpty);
    expect(await fx.analyze(), isEmpty);
    expect(
      await fx.run(),
      'true,true\ntrue\nfalse,false,false,false,false\ntrue',
    );
  });

  test('part names', () {
    final parts = PartNames('.macro.dart', ['.g.dart', '.schema.g.dart']);
    expect(parts.sourceOf('/a/b.macro.dart'), '/a/b.dart');
    expect(parts.partOf('/a/b.dart', '.macro.dart'), '/a/b.macro.dart');
    expect(parts.isPart('/a/b.macro.dart'), isTrue);
    expect(parts.isPart('/a/b.dart'), isFalse);
    // The longest extension wins.
    expect(parts.sourceOf('/a/b.schema.g.dart'), '/a/b.dart');
    expect(parts.sourceOf('/a/b.g.dart'), '/a/b.dart');
    expect(parts.isPart('/a/.g.dart'), isTrue);
  });
}

Future<Fixture> _fixture(Map<String, String> files) async {
  final fx = await Fixture.create(files);
  addTearDown(fx.dispose);
  return fx;
}

/// Saves its library again (a second editor write) during its first run.
class _SaveAgain extends TypeGenerator {
  int runs = 0;

  @override
  String get annotation => 'SaveAgain';

  @override
  void buildType(TypeTarget target, TypeBuilder out) {
    runs++;
    final text = File(target.path).readAsStringSync();
    if (runs == 1) {
      File(target.path).writeAsStringSync('$text\n// saved twice\n');
    }
    final saved = text.contains('saved twice') ? 'saved twice' : 'saved once';
    out.addTopLevel("const aState = '$saved';");
  }
}

/// A formatted diagnostic with `/` in its path, as on Linux and macOS.
String _posix(String formatted) => formatted.replaceAll(p.separator, '/');
