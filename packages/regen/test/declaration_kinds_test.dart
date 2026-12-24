// The declaration kinds the Dart team's macro executor tests apply their
// SimpleMacro to (pkg/_macros/test/executor/executor_test.dart, 3.6.2):
// functions, methods, getters, setters, variables, constructors, fields,
// classes, enums, enum values, extensions, extension types, type aliases,
// mixins and libraries. Here one regen generator does the same kind of work on
// each: it introspects the target and adds or completes code, and the result
// has to analyze cleanly and run.
import 'package:regen/regen.dart';
import 'package:test/test.dart';

import 'fixture.dart';

class SimpleTypeGenerator extends TypeGenerator {
  const SimpleTypeGenerator();
  @override
  String get annotation => 'Simple';

  @override
  void buildType(TypeTarget t, TypeBuilder out) {
    final fields = t.fields.map((f) => f.name).join(',');
    out.add(
      "String get simpleInfo => '${t.kind.name} ${t.name}"
      "${t.extendedType == null ? '' : ' on ${t.extendedType!.source}'}"
      " fields=[$fields] values=[${t.enumValues.join(',')}]';",
    );
    if (t.kind == TypeKind.classType || t.kind == TypeKind.enumType) {
      out.addInterface('HasSimpleInfo');
    }
  }
}

class SimpleMemberGenerator extends MemberGenerator {
  const SimpleMemberGenerator();
  @override
  String get annotation => 'Simple';

  @override
  Future<void> buildMember(MemberTarget t, MemberBuilder out) async {
    // Implicit types (`static const label = 'A'`) need inference.
    if (t.returnType.isImplicit) await t.resolve();
    switch (t.kind) {
      case MemberKind.function || MemberKind.method:
        final args = t.parameters.map((p) => '\$${p.name}').join(' ');
        out.complete("=> '${t.name}($args)';");
      case MemberKind.getter:
        out.complete("=> '${t.name} getter';");
      case MemberKind.setter:
        out.complete(
          '{ log.add(\'${t.name}=\$${t.parameters.single.name}\'); }',
        );
      case MemberKind.constructor:
        final p = t.parameters.single.name;
        out.complete(': x = $p * 10 { log.add(\'ctor ${t.name}\'); }');
      case MemberKind.field:
        out.addToOwner(
          '${t.isStatic ? 'static ' : ''}String get '
          "${t.name}Info => '${t.returnType.display} ${t.name}';",
        );
      case MemberKind.enumValue:
        out.addToOwner(
          "static String get ${t.name}Info => "
          "'value ${t.owner!.name}.${t.name}';",
        );
      case MemberKind.variable:
        out.addTopLevel(
          "String get ${t.name}Info => "
          "'${t.returnType.display} ${t.name} = \$${t.name}';",
        );
      case MemberKind.typeAlias:
        out.addTopLevel("String ${t.name}Info() => 'typedef ${t.name}';");
      case MemberKind.library:
        out.addTopLevel("String get libraryInfo => 'library ${t.name}';");
    }
  }
}

void main() {
  test('every declaration kind of the executor tests', () async {
    final fx = await Fixture.create(
      {
        'lib/simple.dart': '''
class Simple { const Simple(); }
abstract interface class HasSimpleInfo { String get simpleInfo; }
final log = <String>[];
''',
        'bin/main.dart': r'''
@Simple()
library kinds;

import 'package:fx/simple.dart';

part 'main.g.dart';

@Simple()
external String function(int a, String b);

@Simple()
external String get topGetter;

@Simple()
external set topSetter(int v);

@Simple()
int variable = 42;

@Simple()
typedef IntMap = Map<String, int>;

@Simple()
class A {
  @Simple()
  final int x;

  @Simple()
  static const label = 'A';

  A(this.x);

  @Simple()
  external A.scaled(int by);

  @Simple()
  external String method(int y);

  @Simple()
  external String get getter;

  @Simple()
  external set setter(String v);
}

@Simple()
enum Color {
  @Simple()
  red,
  green;
}

@Simple()
mixin M {
  int get m => 1;
}

@Simple()
extension Ext on int {
  int get twice => this * 2;
}

@Simple()
extension type Id(int value) {}

class B with M {}

void main() {
  final a = A.scaled(3);
  a.setter = 'v';
  topSetter = 7;
  for (final line in [
    libraryInfo,
    function(1, 'b'),
    topGetter,
    variableInfo,
    IntMapInfo(),
    a.x,
    a.method(5),
    a.getter,
    a.xInfo,
    A.labelInfo,
    (a as HasSimpleInfo).simpleInfo,
    Color.red.simpleInfo,
    Color.redInfo,
    B().simpleInfo,
    2.simpleInfo,
    Id(1).simpleInfo,
    log.join(' '),
  ]) {
    print(line);
  }
}
''',
      },
      with_: const [SimpleTypeGenerator(), SimpleMemberGenerator()],
    );
    final results = await fx.generate();
    expect([for (final r in results) ...r.diagnostics], isEmpty);
    expect(await fx.analyze(), isEmpty);
    expect((await fx.run()).trim().split('\n'), [
      'library kinds',
      'function(1 b)',
      'topGetter getter',
      'int variable = 42',
      'typedef IntMap',
      '30',
      'method(5)',
      'getter getter',
      'int x',
      'String label',
      'classType A fields=[x] values=[]',
      'enumType Color fields=[] values=[red,green]',
      'value Color.red',
      'mixinType M fields=[] values=[]',
      'extension Ext on int fields=[] values=[]',
      'extensionType Id fields=[value] values=[]',
      'ctor scaled setter=v topSetter=7',
    ]);
  });
}
