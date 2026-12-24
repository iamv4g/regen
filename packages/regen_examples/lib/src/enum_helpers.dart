import 'package:regen/regen.dart';

/// `@EnumHelpers()`: `isValue` getters, `tryParse` and an exhaustive `when`.
class EnumHelpersGenerator extends TypeGenerator {
  const EnumHelpersGenerator();

  @override
  String get annotation => 'EnumHelpers';

  @override
  String? get annotationLibrary => 'package:regen_examples/regen_examples.dart';

  @override
  void buildType(TypeTarget e, TypeBuilder out) {
    if (e.kind != TypeKind.enumType) {
      out.error('@EnumHelpers only applies to enums');
      return;
    }
    String cap(String s) => s[0].toUpperCase() + s.substring(1);
    for (final v in e.enumValues) {
      if (!e.members.contains('is${cap(v)}')) {
        out.add('bool get is${cap(v)} => this == ${e.name}.$v;');
      }
    }
    if (!e.members.contains('tryParse')) {
      out.add(
        'static ${e.name}? tryParse(String name) {\n'
        '  for (final v in values) {\n'
        '    if (v.name == name) return v;\n'
        '  }\n'
        '  return null;\n'
        '}',
      );
    }
    if (!e.members.contains('when')) {
      final params = e.enumValues
          .map((v) => 'required R Function() $v')
          .join(', ');
      final cases = e.enumValues
          .map((v) => '  ${e.name}.$v => $v(),')
          .join('\n');
      out.add('R when<R>({$params}) => switch (this) {\n$cases\n};');
    }
  }
}
