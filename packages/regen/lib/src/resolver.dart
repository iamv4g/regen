// Semantic analysis on demand. Created the first time a generator calls
// `resolve()`, then kept for the life of the process (proxy, watch, serve), so
// later resolutions after an edit cost tens of milliseconds. Only the
// analyzer's public API is used here; the `analyzer_cache` experiment
// (`package:regen/unstable/analyzer_cache.dart`) passes a factory that also
// keeps summaries on disk, so a new process starts warm.

import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/dart/analysis/results.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/file_system/file_system.dart' show ResourceProvider;
import 'package:analyzer/file_system/overlay_file_system.dart';
import 'package:analyzer/file_system/physical_file_system.dart';
import 'package:path/path.dart' as p;

/// Creates the analysis contexts for a project.
typedef AnalysisContextsFactory = AnalysisContextCollection Function({
  required String root,
  required ResourceProvider resourceProvider,
  required String sdkPath,
});

AnalysisContextCollection _publicContexts({
  required String root,
  required ResourceProvider resourceProvider,
  required String sdkPath,
}) => AnalysisContextCollection(
  includedPaths: [root],
  resourceProvider: resourceProvider,
  sdkPath: sdkPath,
);

class Resolver {
  Resolver(this.root, {AnalysisContextsFactory? contexts})
    : _createContexts = contexts ?? _publicContexts;

  final String root;
  final AnalysisContextsFactory _createContexts;
  AnalysisContextCollection? _collection;
  final Set<String> _pending = {};
  final Map<String, LibraryElement> _libraries = {};

  /// Unsaved editor content (serve mode) layered over the disk.
  final OverlayResourceProvider files = OverlayResourceProvider(
    PhysicalResourceProvider.INSTANCE,
  );
  int _stamp = 0;

  /// The unsaved content of [path], if any.
  String? overlayOf(String path) {
    path = p.normalize(path);
    return files.hasOverlay(path)
        ? files.getFile(path).readAsStringSync()
        : null;
  }

  /// Makes the analyzer see [content] for [path] (null: the file on disk).
  void overlay(String path, String? content) {
    path = p.normalize(path);
    if (content == null) {
      if (!files.removeOverlay(path)) return;
    } else {
      files.setOverlay(path, content: content, modificationStamp: ++_stamp);
    }
    changed([path]);
  }

  AnalysisContextCollection get _contexts => _collection ??= _createContexts(
    root: root,
    resourceProvider: files,
    sdkPath: dartSdkDir(),
  );

  bool get isStarted => _collection != null;

  /// Tells the analyzer that [paths] changed on disk.
  void changed(Iterable<String> paths) {
    if (_collection == null) return;
    for (final path in paths) {
      if (path.endsWith('.dart')) _pending.add(p.normalize(path));
    }
    if (_pending.isNotEmpty) _libraries.clear();
  }

  /// The element model of the library containing [path]. Declarations are
  /// typed, function bodies are not analyzed: much cheaper than resolving.
  Future<LibraryElement?> library(String path) async {
    path = p.normalize(path);
    final cached = _libraries[path];
    if (cached != null) return cached;
    final context = _contexts.contextFor(path);
    if (_pending.isNotEmpty) {
      for (final f in _pending) {
        context.changeFile(f);
      }
      _pending.clear();
      await context.applyPendingFileChanges();
    }
    final result = await context.currentSession.getUnitElement(path);
    if (result is! UnitElementResult) return null;
    return _libraries[path] = result.fragment.element;
  }

  /// The element declared by [node] (a type, member or top-level function
  /// of [path]).
  Future<Element?> elementOf(String path, AstNode node) async {
    final lib = await library(path);
    if (lib == null) return null;
    InstanceElement? type(AstNode? decl) => switch (decl) {
      ClassDeclaration(:final namePart) => lib.getClass(
        namePart.typeName.lexeme,
      ),
      EnumDeclaration(:final namePart) => lib.getEnum(namePart.typeName.lexeme),
      MixinDeclaration(:final name) => lib.getMixin(name.lexeme),
      ExtensionTypeDeclaration(:final namePart) => lib.getExtensionType(
        namePart.typeName.lexeme,
      ),
      ExtensionDeclaration(name: final name?) => lib.getExtension(name.lexeme),
      _ => null,
    };
    switch (node) {
      case MethodDeclaration(:final name, :final isGetter, :final isSetter):
        final owner = type(node.parent?.parent);
        if (owner == null) return null;
        if (isGetter) return owner.getGetter(name.lexeme);
        if (isSetter) return owner.getSetter(name.lexeme);
        return owner.getMethod(name.lexeme);
      case FieldDeclaration(:final fields):
        return type(node.parent?.parent)
            ?.getField(fields.variables.first.name.lexeme);
      case FunctionDeclaration(:final name, :final isGetter, :final isSetter):
        if (isGetter) return lib.getGetter(name.lexeme);
        if (isSetter) return lib.getSetter(name.lexeme);
        return lib.getTopLevelFunction(name.lexeme);
      case ConstructorDeclaration(:final name):
        final owner = type(node.parent?.parent);
        if (owner is! InterfaceElement) return null;
        return owner.getNamedConstructor(name?.lexeme ?? 'new');
      case EnumConstantDeclaration(:final name):
        return type(node.parent?.parent)?.getField(name.lexeme);
      case TopLevelVariableDeclaration(:final variables):
        return lib.getTopLevelVariable(variables.variables.first.name.lexeme);
      case TypeAlias(:final name):
        return lib.getTypeAlias(name.lexeme);
      case LibraryDirective():
        return lib;
      default:
        return type(node);
    }
  }

  Future<void> dispose() async {
    await _collection?.dispose();
    _collection = null;
  }
}

/// Path of the library that declares [element], or null for SDK elements.
String? libraryPathOf(Element element) {
  final source = element.library?.firstFragment.source;
  if (source == null || source.uri.scheme == 'dart') return null;
  return source.fullName;
}

/// The Dart SDK directory: the one running us (dart, dartaotruntime), else
/// REGEN_DART_SDK, DART_SDK or Flutter's bundled SDK.
String dartSdkDir() {
  bool isSdk(String? dir) =>
      dir != null &&
      File(p.join(dir, 'version')).existsSync() &&
      Directory(p.join(dir, 'lib', '_internal')).existsSync();
  final env = Platform.environment;
  final candidates = [
    p.dirname(p.dirname(Platform.resolvedExecutable)),
    env['REGEN_DART_SDK'],
    env['DART_SDK'],
    if (env['FLUTTER_ROOT'] case final f?)
      p.join(f, 'bin', 'cache', 'dart-sdk'),
  ];
  for (final c in candidates) {
    if (isSdk(c)) return c!;
  }
  throw StateError('regen: Dart SDK not found; set REGEN_DART_SDK');
}
