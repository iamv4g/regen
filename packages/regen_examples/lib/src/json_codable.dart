import 'package:regen/regen.dart';

const _annotations = 'package:regen_examples/regen_examples.dart';

/// `@JsonCodable()`: `fromJson` and `toJson`. See the annotation's docs in
/// package:regen_examples for the supported types.
class JsonCodableGenerator extends TypeGenerator {
  const JsonCodableGenerator();

  @override
  String get annotation => 'JsonCodable';

  /// Whether to add `fromJson` / `toJson`.
  bool get decodes => true;
  bool get encodes => true;

  @override
  String? get annotationLibrary => _annotations;

  @override
  Future<void> buildType(TypeTarget t, TypeBuilder out) async {
    if (t.kind != TypeKind.classType) {
      out.error('@$annotation only applies to classes');
      return;
    }
    final rename = t.annotation.literal('fieldRename') as String?;
    if (rename != null && !_renames.containsKey(rename)) {
      out.error(
        "fieldRename must be one of ${_renames.keys.join(', ')}",
        at: t.annotation.node,
      );
      return;
    }
    final includeIfNull =
        t.annotation.literal('includeIfNull') as bool? ?? true;
    final typeParams = <String>{
      for (final p
          in (t.node as ClassDeclaration)
                  .namePart
                  .typeParameters
                  ?.typeParameters ??
              const <TypeParameter>[])
        p.name.lexeme,
    };

    final fields = <_Field>[];
    final ignored = <FieldInfo>[];
    for (final f in t.fields) {
      final key = f.annotation('JsonKey');
      if (key?.literal('ignore') == true) {
        if (!f.hasInitializer && !f.type.isNullable && !f.isLate) {
          out.error(
            'An ignored field needs an initializer or a nullable type',
            at: f.node,
          );
        }
        ignored.add(f);
        continue;
      }
      if (f.type.isImplicit) {
        out.error('Declare the type of `${f.name}`', at: f.node);
        continue;
      }
      fields.add(
        _Field(
          f,
          key?.literal('name') as String? ??
              _renames[rename ?? 'none']!(f.name),
          key?.named('defaultValue'),
          key?.literal('includeIfNull') as bool? ?? includeIfNull,
        ),
      );
    }

    // Types the syntax can't classify (enum or class?) and superclasses need
    // the analyzer.
    final superclass = t.superclass;
    if (superclass != null ||
        fields.any((f) => _needsResolution(f.info.type, typeParams))) {
      await t.resolve();
    }
    final codec = _Codec(out, typeParams);

    // A JSON-serializable superclass contributes its own keys.
    final superDecodes =
        superclass != null &&
        (superclass.hasConstructorOrStatic('fromJson') ||
            _jsonAnnotations.any(superclass.hasAnnotation) &&
                !superclass.hasAnnotation('JsonEncodable'));
    final superEncodes =
        superclass != null &&
        (superclass.hasMethod('toJson') ||
            _jsonAnnotations.any(superclass.hasAnnotation) &&
                !superclass.hasAnnotation('JsonDecodable'));

    if (decodes && !t.isAbstract && !t.constructors.contains('fromJson')) {
      final values = <String, String>{
        for (final f in ignored)
          if (t.initializableFields.contains(f)) f.name: 'null',
      };
      for (final f in fields) {
        if (!t.initializableFields.contains(f.info)) continue;
        final value = "json['${_escape(f.key)}']";
        values[f.info.name] = switch (f.defaultValue) {
          null => codec.decodeNullable(f.info.type, value, f.info.node),
          final d =>
            '$value == null ? $d : ${codec.decode(f.info.type, value, f.info.node)}',
        };
      }
      out.add(
        '${t.name}.fromJson(Map<String, Object?> json)'
        '${t.initializerFor(values, superInitializer: superDecodes ? 'super.fromJson(json)' : null)};',
      );
    }

    if (encodes && !t.members.contains('toJson')) {
      // Filling an empty map is ~20% faster than a map literal on the VM
      // (AOT, 3.14): the literal goes through a temporary key/value list.
      final lines = <String>[];
      for (final f in fields) {
        final name = f.info.name;
        final key = "'${_escape(f.key)}'";
        final type = f.info.type;
        if (type.isNullable && !f.includeIfNull) {
          lines.add(
            'if ($name case final $name?) '
            'json\$[$key] = ${codec.encode(type, name, nonNull: true)};',
          );
        } else {
          lines.add('json\$[$key] = ${codec.encode(type, name)};');
        }
      }
      out.add(
        'Map<String, Object?> toJson() {\n'
        '  final ${superEncodes ? 'Map<String, Object?> json\$ = super.toJson()' : 'json\$ = <String, Object?>{}'};\n'
        '${lines.map((e) => '  $e\n').join()}'
        '  return json\$;\n'
        '}',
      );
    }
  }
}

/// `@JsonEncodable()`: only `toJson`.
class JsonEncodableGenerator extends JsonCodableGenerator {
  const JsonEncodableGenerator();
  @override
  String get annotation => 'JsonEncodable';
  @override
  bool get decodes => false;
}

/// `@JsonDecodable()`: only `fromJson`.
class JsonDecodableGenerator extends JsonCodableGenerator {
  const JsonDecodableGenerator();
  @override
  String get annotation => 'JsonDecodable';
  @override
  bool get encodes => false;
}

const _jsonAnnotations = ['JsonCodable', 'JsonEncodable', 'JsonDecodable'];

class _Field {
  final FieldInfo info;
  final String key;
  final String? defaultValue;
  final bool includeIfNull;
  _Field(this.info, this.key, this.defaultValue, this.includeIfNull);
}

const _plain = {'String', 'bool', 'int', 'num', 'Object', 'dynamic'};
const _known = {
  ..._plain,
  'double',
  'DateTime',
  'Uri',
  'Duration',
  'BigInt',
  'List',
  'Set',
  'Iterable',
  'Map',
};

bool _needsResolution(TypeInfo t, Set<String> typeParams) =>
    (!_known.contains(t.name) && !typeParams.contains(t.name)) ||
    t.arguments.any((a) => _needsResolution(a, typeParams));

final Map<String, String Function(String)> _renames = {
  'none': (n) => n,
  'snake': (n) => _words(n).join('_'),
  'kebab': (n) => _words(n).join('-'),
  'pascal': (n) =>
      _words(n).map((w) => w[0].toUpperCase() + w.substring(1)).join(),
};

List<String> _words(String name) => name
    .replaceAll(RegExp('^_+'), '')
    .replaceAllMapped(RegExp('(?<=[a-z0-9])([A-Z])'), (m) => ' ${m[1]}')
    .toLowerCase()
    .split(' ');

String _escape(String key) =>
    key.replaceAll(r'\', r'\\').replaceAll("'", r"\'").replaceAll(r'$', r'\$');

class _Codec {
  _Codec(this.out, this.typeParams);
  final TypeBuilder out;
  final Set<String> typeParams;
  int _depth = 0;

  /// Expression turning [v] (an `Object?` from JSON) into [t].
  String decode(TypeInfo t, String v, AstNode at) {
    if (typeParams.contains(t.name)) {
      out.error('Type parameters (${t.name}) are not supported', at: at);
      return 'throw UnimplementedError()';
    }
    switch (t.name) {
      case 'dynamic' || 'Object' when t.arguments.isEmpty:
        return v;
      case 'String' || 'bool' || 'int' || 'num':
        return '$v as ${t.name}';
      case 'double':
        return '($v as num).toDouble()';
      case 'DateTime':
        return 'DateTime.parse($v as String)';
      case 'Uri':
        return 'Uri.parse($v as String)';
      case 'Duration':
        return 'Duration(microseconds: $v as int)';
      case 'BigInt':
        return 'BigInt.parse($v as String)';
      case 'List' || 'Iterable':
        // List.generate over the index is 2-3x faster than a for element
        // or cast().toList() (AOT, Dart 3.14).
        final e = t.arguments.firstOrNull ?? TypeInfo.implicit;
        final l = _var('l'), i = _var('i');
        final element = _element(e, '$l[$i]', at);
        return 'switch ($v as List<Object?>) { final $l => '
            'List<${e.code}>.generate($l.length, ($i) => $element) }';
      case 'Set':
        final e = t.arguments.firstOrNull ?? TypeInfo.implicit;
        final x = _var('e');
        return '{for (final $x in $v as List<Object?>) ${_element(e, x, at)}}';
      case 'Map':
        if (t.arguments.isNotEmpty && t.arguments.first.name != 'String') {
          out.error('Map keys must be String', at: at);
        }
        final value = t.arguments.length == 2
            ? t.arguments[1]
            : TypeInfo.implicit;
        final k = _var('k'), x = _var('v');
        return '{for (final MapEntry(key: $k, value: $x) in '
            '($v as Map<String, Object?>).entries) $k: ${_element(value, x, at)}}';
    }
    final kind = t.declarationKind;
    if (kind == TypeDeclarationKind.enumType) {
      return '${t.source}.values.byName($v as String)';
    }
    if (t.resolved != null &&
        !t.hasConstructorOrStatic('fromJson') &&
        !t.hasAnnotation('JsonCodable') &&
        !t.hasAnnotation('JsonDecodable')) {
      out.error(
        '${t.source} has no fromJson constructor; give it one or '
        'annotate it with @JsonCodable()',
        at: at,
      );
    }
    // A hand-written fromJson may take any JSON value (String, a Map typed
    // differently...): cast to its parameter type.
    final parameter =
        t.firstParameterTypeOf('fromJson') ?? 'Map<String, Object?>';
    return '${t.source}.fromJson($v as $parameter)';
  }

  String _element(TypeInfo e, String v, AstNode at) {
    _depth++;
    try {
      return decodeNullable(e, v, at);
    } finally {
      _depth--;
    }
  }

  /// [decode] that also accepts null when [t] is nullable.
  String decodeNullable(TypeInfo t, String v, AstNode at) {
    if (t.isImplicit || !t.isNullable) return decode(t, v, at);
    if (const {'String', 'bool', 'int', 'num'}.contains(t.name)) {
      return '$v as ${t.name}?';
    }
    if (t.name == 'double') return '($v as num?)?.toDouble()';
    final x = _depth == 0 ? r'v$' : 'v\$$_depth';
    return 'switch ($v) { null => null, final $x => ${decode(t, x, at)} }';
  }

  String _var(String base) => _depth == 0 ? base : '$base$_depth';

  bool _isPlain(TypeInfo t) => _plain.contains(t.name);

  /// Expression turning field [v] of type [t] into JSON.
  String encode(TypeInfo t, String v, {bool nonNull = false}) {
    if (t.isNullable && !t.isImplicit && !nonNull && !_isIdentity(t)) {
      if (nullAware(t, v) case final simple?) return simple;
      // A pattern binds the non-null value without `!`, which a promoted
      // local wouldn't need and a field can't avoid.
      final x = 'x\$$_depth';
      return 'switch ($v) { null => null, final $x => ${_encodeNonNull(t, x)} }';
    }
    return _encodeNonNull(t, v);
  }

  /// `v?.member` when [t] is encoded by one member access on the value
  /// (or [v] itself when it is JSON already); otherwise null.
  String? nullAware(TypeInfo t, String v) {
    if (_isIdentity(t)) return v;
    final member = switch (t.name) {
      'DateTime' => '.toIso8601String()',
      'Uri' || 'BigInt' => '.toString()',
      'Duration' => '.inMicroseconds',
      'List' || 'Set' || 'Iterable' || 'Map' => null,
      _ when t.declarationKind == TypeDeclarationKind.enumType => '.name',
      _ => '.toJson()',
    };
    return member == null ? null : '$v?$member';
  }

  /// Whether values of [t] are JSON as they are.
  bool _isIdentity(TypeInfo t) =>
      _isPlain(t) ||
      t.name == 'double' ||
      (t.name == 'List' && t.arguments.every(_isIdentity)) ||
      (t.name == 'Map' &&
          t.arguments.length == 2 &&
          t.arguments.first.name == 'String' &&
          _isIdentity(t.arguments[1]));

  String _encodeNonNull(TypeInfo t, String v) {
    switch (t.name) {
      case 'String' ||
          'bool' ||
          'int' ||
          'num' ||
          'double' ||
          'Object' ||
          'dynamic':
        return v;
      case 'DateTime':
        return '$v.toIso8601String()';
      case 'Uri':
        return '$v.toString()';
      case 'Duration':
        return '$v.inMicroseconds';
      case 'BigInt':
        return '$v.toString()';
      case 'List' || 'Set' || 'Iterable':
        final e = t.arguments.firstOrNull ?? TypeInfo.implicit;
        // A list of JSON values is already JSON: no copy.
        if (t.name == 'List' && _isIdentity(e)) return v;
        _depth++;
        try {
          if (t.name == 'List') {
            final i = _var('i');
            return 'List<Object?>.generate($v.length, ($i) => '
                '${encode(e, '$v[$i]')})';
          }
          final name = _var('e');
          return '[for (final $name in $v) ${encode(e, name)}]';
        } finally {
          _depth--;
        }
      case 'Map':
        final value = t.arguments.length == 2
            ? t.arguments[1]
            : TypeInfo.implicit;
        if (_isIdentity(value)) return v;
        _depth++;
        try {
          final k = _var('k'), x = _var('v');
          return '{for (final MapEntry(key: $k, value: $x) in $v.entries) '
              '$k: ${encode(value, x)}}';
        } finally {
          _depth--;
        }
    }
    if (t.declarationKind == TypeDeclarationKind.enumType) return '$v.name';
    return '$v.toJson()';
  }
}
