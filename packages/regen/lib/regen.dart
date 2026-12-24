/// API for generator authors.
///
/// A generator is a plain Dart class applied by an annotation. regen runs it
/// on the annotated declaration and writes what it returns into a part of
/// the file (`<name>.g.dart`, see [Generator.partExtension]):
///
/// - Any generator can add top-level declarations ([GeneratorOutput.addTopLevel]):
///   plain Dart.
/// - [TypeGenerator] (classes, enums, mixins, extension types) adds members,
///   interfaces and mixins to the type.
/// - [MemberGenerator] (methods, getters, setters, top-level functions and
///   fields) completes a declaration written without a body, and can add
///   members next to it.
///
/// The last two generate augmentations, a Dart experiment, and only work in
/// projects that turn it on (`regen: experiments: [augmentations]` in
/// pubspec.yaml); elsewhere they report an error. A generator can check
/// [Target.augmentationsEnabled] and generate something else instead.
///
/// Targets are built from the syntax (fast, no analysis). A generator that needs
/// types awaits [Target.resolve], which runs the analyzer on the library; the
/// result is then available through [TypeInfo.resolved] and
/// [Target.element]. regen tracks which libraries a generator looked at and
/// regenerates its output when they change.
///
/// Packages make generators available with a `lib/regen_generators.dart` that has
/// a top-level `generators` list.
library;

import 'dart:async';

import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';

// Generators walk the AST (annotation arguments, initializers, bodies) and the
// element model, so both are exported whole.
export 'package:analyzer/dart/ast/ast.dart';
export 'package:analyzer/dart/element/element.dart';
export 'package:analyzer/dart/element/type.dart';

/// A generator, applied by an annotation named [annotation].
abstract class Generator {
  const Generator();

  /// Name of the annotation class, without `@` or a prefix: `'JsonCodable'`
  /// matches `@JsonCodable()` and `@j.JsonCodable()`.
  String get annotation;

  /// Library that declares the annotation, e.g.
  /// `'package:regen_examples/regen_examples.dart'`. When set, a
  /// generator that resolves its target only runs if the annotation really comes
  /// from there; an annotation with the same name from elsewhere is ignored.
  String? get annotationLibrary => null;

  /// Extension of the part this generator writes to, e.g. `'.kfg.dart'` to keep
  /// the parts a package wrote before it had a regen generator. Null (the
  /// default): the project's (`regen: part_extension:`, `.g.dart`).
  ///
  /// Each extension is a part of its own (`user.kfg.dart` next to
  /// `user.g.dart`), so the library needs a `part` directive for each.
  /// The parts share the library's namespace: generators that write to different
  /// parts must not add top-level declarations with the same name.
  String? get partExtension => null;
}

/// Applied to a class, enum, mixin, extension type or (named) extension.
abstract class TypeGenerator extends Generator {
  const TypeGenerator();

  FutureOr<void> buildType(TypeTarget target, TypeBuilder out);
}

/// Applied to a method, getter, setter, field or constructor of a type, an
/// enum value, a top-level function, getter, setter or variable, a typedef,
/// or the library (`@M() library;`). See [MemberKind].
abstract class MemberGenerator extends Generator {
  const MemberGenerator();

  FutureOr<void> buildMember(MemberTarget target, MemberBuilder out);
}

// ---------------------------------------------------------------------------
// Output

enum Severity { error, warning, info }

class Diagnostic {
  final Severity severity;
  final String message;

  /// Source offset and length in the annotated file.
  final int offset;
  final int length;
  final String generator;
  Diagnostic(
    this.severity,
    this.message,
    this.offset,
    this.length,
    this.generator,
  );
}

/// What every generator can produce.
class GeneratorOutput {
  GeneratorOutput(this._generator, this._defaultNode);

  final String _generator;
  final AstNode _defaultNode;

  final List<String> topLevel = [];
  final Map<String, String?> imports = {};
  final List<Diagnostic> diagnostics = [];

  /// Adds a top-level declaration (helper function, extension, type...) to
  /// the generated part. Identical text from several generators in one file is
  /// written once.
  void addTopLevel(String code) => topLevel.add(code);

  /// Generated code uses [uri] (imported with [prefix] if given). A part
  /// can't import, so regen reports an error on the file until it imports
  /// [uri] itself.
  void requireImport(String uri, {String? prefix}) => imports[uri] = prefix;

  /// Diagnostic codes the generated part ignores, e.g. `unused_element` for
  /// helpers not every file uses. Lints are already ignored.
  final Set<String> ignoredDiagnostics = {};
  void ignoreForFile(String code) => ignoredDiagnostics.add(code);

  void error(String message, {AstNode? at}) =>
      _report(Severity.error, message, at);
  void warning(String message, {AstNode? at}) =>
      _report(Severity.warning, message, at);
  void info(String message, {AstNode? at}) =>
      _report(Severity.info, message, at);

  void _report(Severity s, String message, AstNode? at) {
    final node = at ?? _defaultNode;
    diagnostics.add(
      Diagnostic(s, message, node.offset, node.length, _generator),
    );
  }

  bool get hasErrors => diagnostics.any((d) => d.severity == Severity.error);
}

class TypeBuilder extends GeneratorOutput {
  TypeBuilder(super.generator, super.node);

  final List<String> members = [];
  final List<String> interfaces = [];
  final List<String> mixins = [];

  /// Adds a member (method, getter, field, constructor...) to the type.
  void add(String code) => members.add(code);

  /// Adds `implements [type]` (classes, enums, mixins, extension types).
  void addInterface(String type) => interfaces.add(type);

  /// Adds `with [mixin]` (classes and enums).
  void addMixin(String mixin) => mixins.add(mixin);
}

class MemberBuilder extends GeneratorOutput {
  MemberBuilder(super.generator, super.node);

  String? body;
  final List<String> ownerMembers = [];

  /// Provides the body of the target, which must be declared without one:
  /// `{ ... }` or `=> expression;`.
  void complete(String body) => this.body = body;

  /// Adds a member to the type that declares the target (a cache field, a
  /// helper...). For top-level targets use [addTopLevel].
  void addToOwner(String code) => ownerMembers.add(code);
}

// ---------------------------------------------------------------------------
// Targets

/// Resolution service the engine provides to targets.
abstract interface class ResolutionHost {
  /// Resolves the library of the target and returns the element for [node].
  Future<Element?> elementOf(AstNode node);

  /// Records that the output depends on the library declaring [element].
  void dependOn(Element element);

  /// Whether the project allows generated augmentations.
  bool get augmentationsEnabled;
}

abstract class Target {
  Target(this.path, this.source, this.annotation, this._host);

  /// Absolute path of the annotated file.
  final String path;

  /// Text of the annotated file.
  final String source;

  final AnnotationInfo annotation;
  final ResolutionHost _host;
  Element? _element;
  bool _resolved = false;

  AstNode get node;

  /// Analyzer element of the target after [resolve], otherwise null.
  Element? get element => _element;

  bool get isResolved => _resolved;

  /// Whether the project turned on the augmentations experiment
  /// (`regen: experiments: [augmentations]`). Without it, adding members,
  /// interfaces or mixins to a type and completing a declaration report an
  /// error; [GeneratorOutput.addTopLevel] always works.
  bool get augmentationsEnabled => _host.augmentationsEnabled;

  /// Runs the analyzer on the target's library (once per file and change)
  /// and attaches types to the target: [element], [TypeInfo.resolved] of
  /// its fields, parameters and return type.
  Future<void> resolve() async {
    if (_resolved) return;
    _resolved = true;
    _element = await _host.elementOf(node);
    if (_element != null) _attachTypes(_element!);
  }

  void _attachTypes(Element element);

  /// Records that the output depends on [element]'s library, so it is
  /// regenerated when that library changes. [TypeInfo] helpers do this for
  /// the types they inspect.
  void dependOn(Element element) => _host.dependOn(element);
}

enum TypeKind { classType, enumType, mixinType, extensionType, extension }

class TypeTarget extends Target {
  TypeTarget(
    super.path,
    super.source,
    this.node,
    super.annotation,
    super.host, {
    required this.fields,
    required this.constructors,
    required this.members,
    required this.enumValues,
  });

  @override
  final CompilationUnitMember node;

  /// Instance fields in declaration order (primary constructor first).
  final List<FieldInfo> fields;

  /// Names of declared constructors; `''` is the unnamed one.
  final Set<String> constructors;

  /// Names of declared instance and static members.
  final Set<String> members;

  /// Enum values in order (empty for other kinds).
  final List<String> enumValues;

  TypeKind get kind => switch (node) {
    ClassDeclaration() => TypeKind.classType,
    EnumDeclaration() => TypeKind.enumType,
    MixinDeclaration() => TypeKind.mixinType,
    ExtensionDeclaration() => TypeKind.extension,
    _ => TypeKind.extensionType,
  };

  String get name => switch (node) {
    ClassDeclaration(:final namePart) => namePart.typeName.lexeme,
    EnumDeclaration(:final namePart) => namePart.typeName.lexeme,
    MixinDeclaration(:final name) => name.lexeme,
    ExtensionTypeDeclaration(:final namePart) => namePart.typeName.lexeme,
    ExtensionDeclaration(:final name) => name?.lexeme ?? '',
    _ => throw StateError('unexpected ${node.runtimeType}'),
  };

  TypeParameterList? get _typeParameters => switch (node) {
    ClassDeclaration(:final namePart) => namePart.typeParameters,
    EnumDeclaration(:final namePart) => namePart.typeParameters,
    MixinDeclaration(:final typeParameters) => typeParameters,
    ExtensionTypeDeclaration(:final namePart) => namePart.typeParameters,
    ExtensionDeclaration(:final typeParameters) => typeParameters,
    _ => null,
  };

  /// The type an extension is `on`; null for other kinds.
  late final TypeInfo? extendedType = switch (node) {
    ExtensionDeclaration(:final onClause?) => TypeInfo.of(
      onClause.extendedType,
    ),
    _ => null,
  };

  /// Type parameters as declared, e.g. `<T extends Object>`, or `''`.
  String get typeParameters => _typeParameters?.toSource() ?? '';

  /// The type used inside the declaration, e.g. `Box<T>`.
  String get thisType {
    final params = _typeParameters?.typeParameters;
    if (params == null) return name;
    return '$name<${params.map((p) => p.name.lexeme).join(', ')}>';
  }

  bool get isAbstract =>
      node is ClassDeclaration &&
      ((node as ClassDeclaration).abstractKeyword != null ||
          (node as ClassDeclaration).sealedKeyword != null);

  /// Fields a new generative constructor has to set.
  Iterable<FieldInfo> get initializableFields =>
      fields.where((f) => !f.hasInitializer && !f.isLate);

  /// The part of a generative constructor after its parameter list that sets
  /// each field to the expression in [values]: an initializer list, or
  /// `: this(...)` when the class has a primary constructor (other
  /// generative constructors must then redirect to it).
  ///
  /// [superInitializer] (e.g. `super.fromJson(json)`) is appended to an
  /// initializer list.
  String initializerFor(
    Map<String, String> values, {
    String? superInitializer,
  }) {
    final node = this.node;
    final primary = switch (node) {
      ClassDeclaration(:final namePart)
          when namePart is PrimaryConstructorDeclaration =>
        namePart,
      _ => null,
    };
    if (primary == null) {
      final inits = [
        for (final f in initializableFields)
          if (values[f.name] case final v?) '${f.name} = $v',
        ?superInitializer,
      ];
      return inits.isEmpty ? '' : '\n    : ${inits.join(',\n      ')}';
    }
    final positional = <String>[];
    final named = <String>[];
    for (final param in primary.formalParameters.parameters) {
      final name = param.name!.lexeme;
      final value = values[name] ?? (param.isOptional ? null : 'null');
      if (value == null) {
        if (param.isOptionalPositional) break;
        continue;
      }
      param.isNamed ? named.add('$name: $value') : positional.add(value);
    }
    final ctor = primary.constructorName?.name.lexeme;
    return '\n    : this${ctor == null ? '' : '.$ctor'}'
        '(${[...positional, ...named].join(', ')})';
  }

  /// The class in the `extends` clause, if any.
  late final TypeInfo? superclass = switch (node) {
    ClassDeclaration(:final extendsClause?) => TypeInfo.of(
      extendsClause.superclass,
    ),
    _ => null,
  };

  /// The resolved element after [resolve].
  InterfaceElement? get interfaceElement => element as InterfaceElement?;

  @override
  void _attachTypes(Element element) {
    if (element is! InterfaceElement) return;
    if (element.supertype case final s? when superclass != null) {
      superclass!._attach(s, this);
    }
    for (final f in fields) {
      final fe = element.fields.where((e) => e.name == f.name).firstOrNull;
      if (fe != null) f.type._attach(fe.type, this);
    }
  }
}

enum MemberKind {
  method,
  getter,
  setter,
  field,
  function,
  constructor,

  /// A top-level variable.
  variable,
  enumValue,
  typeAlias,

  /// The `library` directive: the generator applies to the whole library.
  library,
}

class MemberTarget extends Target {
  MemberTarget(
    super.path,
    super.source,
    this.node,
    super.annotation,
    super.host, {
    this.owner,
  });

  /// A [MethodDeclaration], [FunctionDeclaration], [FieldDeclaration],
  /// [ConstructorDeclaration], [TopLevelVariableDeclaration],
  /// [EnumConstantDeclaration], [TypeAlias] or [LibraryDirective].
  @override
  final AnnotatedNode node;

  /// The type declaring the member, null for top-level declarations.
  final TypeTarget? owner;

  MemberKind get kind => switch (node) {
    MethodDeclaration(:final isGetter, :final isSetter) =>
      isGetter
          ? MemberKind.getter
          : isSetter
          ? MemberKind.setter
          : MemberKind.method,
    FunctionDeclaration(:final isGetter, :final isSetter) =>
      isGetter
          ? MemberKind.getter
          : isSetter
          ? MemberKind.setter
          : MemberKind.function,
    ConstructorDeclaration() => MemberKind.constructor,
    TopLevelVariableDeclaration() => MemberKind.variable,
    EnumConstantDeclaration() => MemberKind.enumValue,
    TypeAlias() => MemberKind.typeAlias,
    LibraryDirective() => MemberKind.library,
    _ => MemberKind.field,
  };

  String get name => switch (node) {
    MethodDeclaration(:final name) => name.lexeme,
    FunctionDeclaration(:final name) => name.lexeme,
    FieldDeclaration(:final fields) => fields.variables.first.name.lexeme,
    ConstructorDeclaration(:final name) => name?.lexeme ?? '',
    TopLevelVariableDeclaration(:final variables) =>
      variables.variables.first.name.lexeme,
    EnumConstantDeclaration(:final name) => name.lexeme,
    TypeAlias(:final name) => name.lexeme,
    LibraryDirective(:final name) => name?.toSource() ?? '',
    _ => '',
  };

  bool get isStatic => switch (node) {
    MethodDeclaration(:final isStatic) => isStatic,
    FieldDeclaration(:final isStatic) => isStatic,
    ConstructorDeclaration() => false,
    EnumConstantDeclaration() => true,
    _ => owner == null,
  };

  FunctionBody? get _body => switch (node) {
    MethodDeclaration(:final body) => body,
    FunctionDeclaration(:final functionExpression) => functionExpression.body,
    ConstructorDeclaration(:final body) => body,
    _ => null,
  };

  /// Whether the declaration has no body yet, so [MemberBuilder.complete]
  /// can provide one. A constructor without a body is already complete
  /// (`A();`), so one a generator completes is declared `external` and without
  /// initializers; the completion may add both (`: x = 1 { ... }`).
  bool get isIncomplete => switch (node) {
    ConstructorDeclaration(:final externalKeyword, :final initializers) =>
      externalKeyword != null &&
          initializers.isEmpty &&
          _body is EmptyFunctionBody,
    _ => _body is EmptyFunctionBody,
  };

  bool get isExternal => switch (node) {
    MethodDeclaration(:final externalKeyword) => externalKeyword != null,
    FunctionDeclaration(:final externalKeyword) => externalKeyword != null,
    ConstructorDeclaration(:final externalKeyword) => externalKeyword != null,
    _ => false,
  };

  /// The declaration without metadata, doc comment and body, e.g.
  /// `Future<int> load(String id, {bool force = false})`.
  String get header {
    final body = _body;
    if (body == null) return '';
    final start = node.firstTokenAfterCommentAndMetadata.offset;
    // An augmentation repeats the signature without the parameters'
    // metadata. Default values stay: the CFE (3.14) ignores those of the
    // introductory declaration and needs them repeated, which the analyzer
    // reports; generated parts ignore that diagnostic.
    final cuts = <(int, int)>[
      for (final p in _formalParameters)
        if (p.metadata.isNotEmpty)
          (p.metadata.first.offset, p.metadata.last.end),
    ]..sort((a, b) => b.$1.compareTo(a.$1));
    var text = source.substring(start, body.offset);
    for (final (from, to) in cuts) {
      text = text.replaceRange(from - start, to - start, '');
    }
    // `augment` replaces `external`.
    return text.trimRight().replaceFirst(RegExp(r'^external\s+'), '');
  }

  List<FormalParameter> get _formalParameters {
    final list = switch (node) {
      MethodDeclaration(:final parameters) => parameters,
      FunctionDeclaration(:final functionExpression) =>
        functionExpression.parameters,
      ConstructorDeclaration(:final parameters) => parameters,
      _ => null,
    };
    return list?.parameters ?? const [];
  }

  List<ParameterInfo> get parameters {
    return [
      for (final p in _formalParameters)
        ParameterInfo(
          p.name?.lexeme ?? '',
          TypeInfo.of(p.type),
          isNamed: p.isNamed,
          isRequired: p.isRequired,
          defaultValue: p.defaultClause?.value.toSource(),
        ),
    ];
  }

  /// Arguments forwarding every parameter, e.g. `a, b, force: force`.
  String get forwardArguments => parameters
      .map((p) => p.isNamed ? '${p.name}: ${p.name}' : p.name)
      .join(', ');

  late final TypeInfo returnType = TypeInfo.of(switch (node) {
    MethodDeclaration(:final returnType) => returnType,
    FunctionDeclaration(:final returnType) => returnType,
    FieldDeclaration(:final fields) => fields.type,
    TopLevelVariableDeclaration(:final variables) => variables.type,
    _ => null,
  });

  @override
  void _attachTypes(Element element) {
    if (element is ExecutableElement) {
      returnType._attach(element.returnType, this);
    } else if (element is VariableElement) {
      returnType._attach(element.type, this);
    }
  }
}

class ParameterInfo {
  final String name;
  final TypeInfo type;
  final bool isNamed;
  final bool isRequired;
  final String? defaultValue;
  ParameterInfo(
    this.name,
    this.type, {
    required this.isNamed,
    required this.isRequired,
    this.defaultValue,
  });
}

// ---------------------------------------------------------------------------
// Types

/// What a resolved type refers to.
enum TypeDeclarationKind {
  classType,
  enumType,
  mixinType,
  extensionType,
  other,
}

class TypeInfo {
  /// Type as written, without a trailing `?`, e.g. `List<int>`.
  final String source;

  /// Name without type arguments or prefix, e.g. `List`.
  final String name;
  final bool isNullable;
  final List<TypeInfo> arguments;

  /// Whether the type was omitted (`var x`, `final x`).
  final bool isImplicit;

  TypeInfo(
    this.source,
    this.name,
    this.isNullable,
    this.arguments, {
    this.isImplicit = false,
  });

  static TypeInfo get implicit =>
      TypeInfo('dynamic', 'dynamic', true, [], isImplicit: true);

  factory TypeInfo.of(TypeAnnotation? node) {
    if (node == null) return implicit;
    final nullable = node.question != null;
    var source = node.toSource();
    if (nullable) source = source.substring(0, source.length - 1);
    if (node is NamedType) {
      return TypeInfo(source, node.name.lexeme, nullable, [
        for (final a in node.typeArguments?.arguments ?? <TypeAnnotation>[])
          TypeInfo.of(a),
      ]);
    }
    // Function and record types.
    return TypeInfo(source, source, nullable, []);
  }

  /// The type as written, including `?`.
  String get code => isNullable && !isImplicit ? '$source?' : source;

  /// The type as Dart would write it: [code], or for an implicit type
  /// (`final x = 'a'`) the inferred type once the target is resolved.
  String get display => switch (_resolved) {
    final t? when isImplicit => t.getDisplayString(),
    _ => code,
  };

  DartType? _resolved;
  Target? _target;

  /// The analyzer type, after the target was resolved.
  DartType? get resolved => _resolved;

  void _attach(DartType type, Target target) {
    _resolved = type;
    _target = target;
    if (type is InterfaceType) {
      for (final (i, a) in arguments.indexed) {
        if (i < type.typeArguments.length) {
          a._attach(type.typeArguments[i], target);
        }
      }
    }
  }

  /// The declaration the resolved type refers to (class, enum...), recording
  /// the dependency on its library.
  InterfaceElement? get declaration {
    final t = _resolved;
    if (t is! InterfaceType) return null;
    _target?.dependOn(t.element);
    return t.element;
  }

  TypeDeclarationKind? get declarationKind => switch (declaration) {
    null => null,
    EnumElement() => TypeDeclarationKind.enumType,
    MixinElement() => TypeDeclarationKind.mixinType,
    ExtensionTypeElement() => TypeDeclarationKind.extensionType,
    ClassElement() => TypeDeclarationKind.classType,
    _ => TypeDeclarationKind.other,
  };

  bool get isEnum => declarationKind == TypeDeclarationKind.enumType;

  /// Whether the declaration has a constructor or static method [name].
  bool hasConstructorOrStatic(String name) {
    final d = declaration;
    if (d == null) return false;
    return d.getNamedConstructor(name) != null ||
        (d.getMethod(name)?.isStatic ?? false);
  }

  /// The type of the first parameter of the declaration's constructor or
  /// static method [name], as written in Dart (e.g. `Map<String, dynamic>`,
  /// `String?`); null if there is none.
  String? firstParameterTypeOf(String name) {
    final d = declaration;
    if (d == null) return null;
    final ExecutableElement? e =
        d.getNamedConstructor(name) ??
        switch (d.getMethod(name)) {
          final m? when m.isStatic => m,
          _ => null,
        };
    final params = e?.formalParameters;
    if (params == null || params.isEmpty) return null;
    return params.first.type.getDisplayString();
  }

  /// Whether the declaration (or a supertype) has an instance method [name].
  bool hasMethod(String name) {
    final d = declaration;
    if (d == null) return false;
    return d.lookUpMethod(name: name, library: d.library) != null;
  }

  /// Whether the declaration is annotated with [annotation] (by name), e.g.
  /// to accept a class whose `fromJson` is generated by another generator run.
  bool hasAnnotation(String annotation) {
    final d = declaration;
    if (d == null) return false;
    for (final a in d.metadata.annotations) {
      final e = a.element;
      final owner = e is ConstructorElement ? e.enclosingElement.name : e?.name;
      if (owner == annotation) return true;
    }
    return false;
  }

  @override
  String toString() => code;
}

class FieldInfo {
  final String name;
  final TypeInfo type;
  final bool isFinal;
  final bool isLate;
  final bool hasInitializer;

  /// Declared by a primary constructor parameter (`class P(final int x)`).
  final bool fromPrimaryConstructor;

  /// The declaration, for field-level annotations and diagnostics.
  final AstNode node;

  FieldInfo(
    this.name,
    this.type, {
    required this.isFinal,
    required this.isLate,
    required this.hasInitializer,
    required this.node,
    this.fromPrimaryConstructor = false,
  });

  /// Annotations on the field's declaration.
  List<AnnotationInfo> get annotations {
    final decl = node.thisOrAncestorOfType<FieldDeclaration>();
    final param = node is FormalParameter ? node as FormalParameter : null;
    final meta = decl?.metadata ?? param?.metadata ?? const <Annotation>[];
    return [for (final a in meta) AnnotationInfo(a)];
  }

  AnnotationInfo? annotation(String name) =>
      annotations.where((a) => a.name == name).firstOrNull;
}

class AnnotationInfo {
  final Annotation node;
  const AnnotationInfo(this.node);

  /// Annotation class name without prefix.
  String get name => node.name.name.split('.').last;

  /// Source of a named argument, e.g. `named('rename')` on
  /// `@JsonCodable(rename: 'snake')` returns `'snake'` with quotes.
  String? named(String name) {
    for (final a in node.arguments?.arguments ?? <Argument>[]) {
      if (a is NamedArgument && a.name.lexeme == name) {
        return a.argumentExpression.toSource();
      }
    }
    return null;
  }

  /// Source of the positional argument at [index].
  String? positional(int index) {
    final args = [
      for (final a in node.arguments?.arguments ?? <Argument>[])
        if (a is! NamedArgument) a,
    ];
    return index < args.length
        ? args[index].argumentExpression.toSource()
        : null;
  }

  /// A named argument written as a string, bool or int literal.
  Object? literal(String name) {
    for (final a in node.arguments?.arguments ?? <Argument>[]) {
      if (a is NamedArgument && a.name.lexeme == name) {
        return switch (a.argumentExpression) {
          SimpleStringLiteral(:final value) => value,
          BooleanLiteral(:final value) => value,
          IntegerLiteral(:final value) => value,
          _ => null,
        };
      }
    }
    return null;
  }
}
