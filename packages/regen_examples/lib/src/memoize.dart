import 'package:regen/regen.dart';

/// `@Memoize()` on a method, getter or top-level function declared without
/// a body: caches the result of its implementation (`_name`, or `impl:`)
/// per instance (per isolate for static and top-level members), keyed by
/// all arguments.
class MemoizeGenerator extends MemberGenerator {
  const MemoizeGenerator();

  @override
  String get annotation => 'Memoize';

  @override
  String? get annotationLibrary => 'package:regen_examples/regen_examples.dart';

  @override
  void buildMember(MemberTarget m, MemberBuilder out) {
    if (m.kind == MemberKind.field || m.kind == MemberKind.setter) {
      out.error('@Memoize applies to methods, getters and functions');
      return;
    }
    if (!m.isIncomplete) {
      out.error(
        'Declare `${m.name}` without a body (end it with `;`); '
        '@Memoize provides it and calls `_${m.name}`.',
      );
      return;
    }
    if (m.returnType.isImplicit || m.returnType.source == 'void') {
      out.error('@Memoize needs a declared, non-void return type');
      return;
    }
    final impl = m.annotation.literal('impl') as String? ?? '_${m.name}';
    final type = m.returnType.code;
    final cache = '_\$${m.name}Memo';
    final static = m.owner != null && m.isStatic ? 'static ' : '';
    void declare(String code) =>
        m.owner == null ? out.addTopLevel(code) : out.addToOwner(code);

    final params = m.parameters;
    if (m.kind == MemberKind.getter || params.isEmpty) {
      final call = m.kind == MemberKind.getter ? impl : '$impl()';
      declare('${static}late final $type $cache = $call;');
      out.complete('=> $cache;');
      return;
    }
    final key = params.length == 1
        ? params.single.name
        : '(${params.map((p) => p.isNamed ? '${p.name}: ${p.name}' : p.name).join(', ')})';
    final keyType = params.length == 1
        ? (params.single.type.isImplicit ? 'Object?' : params.single.type.code)
        : '(${params.where((p) => !p.isNamed).map((p) => p.type.code).join(', ')}'
              '${params.any((p) => p.isNamed) ? '${params.any((p) => !p.isNamed) ? ', ' : ''}'
                        '{${params.where((p) => p.isNamed).map((p) => '${p.type.code} ${p.name}').join(', ')}}' : ''}'
              '${params.where((p) => !p.isNamed).length == 1 && !params.any((p) => p.isNamed) ? ',' : ''})';
    declare('${static}final Map<$keyType, $type> $cache = {};');
    out.complete(
      '=> $cache.putIfAbsent($key, () => $impl(${m.forwardArguments}));',
    );
  }
}
