import 'package:regen/regen.dart';

/// `@Data()`: toString, == (collections by content), hashCode, copyWith.
class DataGenerator extends TypeGenerator {
  const DataGenerator();

  @override
  String get annotation => 'Data';

  @override
  String? get annotationLibrary => 'package:regen_examples/regen_examples.dart';

  @override
  void buildType(TypeTarget c, TypeBuilder out) {
    if (c.kind != TypeKind.classType) {
      out.error('@Data only applies to classes');
      return;
    }
    final fields = c.fields;
    if (!c.members.contains('toString')) {
      final parts = fields.map((f) => '${f.name}: \$${f.name}').join(', ');
      out.add("@override\nString toString() => '${c.name}($parts)';");
    }
    if (!c.members.contains('==')) {
      final checks = [
        'other is ${c.thisType}',
        for (final f in fields) _equals(f, out),
      ];
      out.add(
        '@override\nbool operator ==(Object other) =>\n'
        '    identical(this, other) ||\n'
        '    (${checks.join(' &&\n        ')});',
      );
    }
    if (!c.members.contains('hashCode')) {
      String h(FieldInfo f) => _hash(f, out);
      final hash = switch (fields.length) {
        0 => '${c.name}.hashCode',
        1 => '${h(fields.single)}.hashCode',
        <= 20 => 'Object.hash(${fields.map(h).join(', ')})',
        _ => 'Object.hashAll([${fields.map(h).join(', ')}])',
      };
      out.add('@override\nint get hashCode => $hash;');
    }
    if (!c.members.contains('copyWith') && !c.isAbstract) {
      final copyable = c.initializableFields.toList();
      String param(FieldInfo f) => f.name.replaceFirst(RegExp('^_+'), '');
      String type(FieldInfo f) =>
          f.type.isImplicit ? 'Object?' : '${f.type.source}?';
      final params = copyable.map((f) => '${type(f)} ${param(f)}').join(', ');
      // A generative constructor can't be called with `this.` values
      // directly, so copyWith goes through a private constructor.
      out.add(
        '${c.thisType} copyWith({$params}) => '
        '${c.name}._\$copy(this, ${copyable.map(param).join(', ')});',
      );
      out.add(
        '${c.name}._\$copy(${c.thisType} source, $params)'
        '${c.initializerFor({for (final f in copyable) f.name: '${param(f)} ?? source.${f.name}'})};',
      );
    }
  }
}

bool _isCollection(TypeInfo t) =>
    const {'List', 'Map', 'Set', 'Iterable'}.contains(t.name);

/// A collection whose elements (and map values) are compared with `==`.
bool _isFlat(TypeInfo t) =>
    _isCollection(t) &&
    t.arguments.isNotEmpty &&
    t.arguments.every(
      (a) =>
          !_isCollection(a) &&
          !a.isImplicit &&
          a.name != 'Object' &&
          a.name != 'dynamic',
    );

/// `==` for field [f]: by content for collections, with a helper specialized
/// for flat lists, sets and maps (2-4x faster than the deep one).
String _equals(FieldInfo f, TypeBuilder out) {
  final a = f.name, b = 'other.${f.name}';
  final t = f.type;
  if (!_isCollection(t)) return '$a == $b';
  if (_isFlat(t)) {
    switch (t.name) {
      case 'List':
        out.addTopLevel(_listEquals);
        return '_\$listEquals($a, $b)';
      case 'Set':
        out.addTopLevel(_setEquals);
        return '_\$setEquals($a, $b)';
      case 'Map':
        out.addTopLevel(_mapEquals);
        return '_\$mapEquals($a, $b)';
    }
  }
  out.addTopLevel(_deepEqualsHelper);
  return '_\$deepEquals($a, $b)';
}

String _hash(FieldInfo f, TypeBuilder out) {
  final t = f.type;
  if (!_isCollection(t)) return f.name;
  if (_isFlat(t) && t.name != 'Map') {
    final all = t.name == 'Set' ? 'Object.hashAllUnordered' : 'Object.hashAll';
    return t.isNullable
        ? 'switch (${f.name}) { null => 0, final v => $all(v) }'
        : '$all(${f.name})';
  }
  out.addTopLevel(_deepHashHelper);
  return '_\$deepHash(${f.name})';
}

const _listEquals = r'''
bool _$listEquals<T>(List<T>? a, List<T>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}''';

const _setEquals = r'''
bool _$setEquals<T>(Set<T>? a, Set<T>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  return a.containsAll(b);
}''';

const _mapEquals = r'''
bool _$mapEquals<K, V>(Map<K, V>? a, Map<K, V>? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null || a.length != b.length) return false;
  for (final MapEntry(:key, :value) in a.entries) {
    if (value != b[key] || (value == null && !b.containsKey(key))) {
      return false;
    }
  }
  return true;
}''';

const _deepEqualsHelper = r'''
bool _$deepEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_$deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Set && b is Set) {
    return a.length == b.length && a.every(b.contains);
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final MapEntry(:key, :value) in a.entries) {
      if (!b.containsKey(key) || !_$deepEquals(value, b[key])) return false;
    }
    return true;
  }
  if (a is Iterable && b is Iterable) {
    return _$deepEquals(a.toList(), b.toList());
  }
  return a == b;
}''';

const _deepHashHelper = r'''
int _$deepHash(Object? o) => switch (o) {
      List() => Object.hashAll(o.map(_$deepHash)),
      Set() => Object.hashAllUnordered(o.map(_$deepHash)),
      Map() => Object.hashAllUnordered(
          o.entries.map((e) => Object.hash(e.key, _$deepHash(e.value)))),
      Iterable() => Object.hashAll(o.map(_$deepHash)),
      _ => o.hashCode,
    };''';
