// Sits between flutter_tools (or any frontend_server client) and the SDK's
// frontend_server. Before the first compile and before every `recompile`
// (hot reload / hot restart) it runs the generators of the invalidated files, and
// of files whose generators looked at them, and adds the regenerated parts to
// the invalidation list.
//
// flutter_tools starts it with `--frontend-server-starter-path`, which runs
// `<sdk>/bin/dart <starter> <frontend_server args>`.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:package_config/package_config.dart';
import 'package:path/path.dart' as p;

import '../regen.dart';
import 'config.dart' show filePathOf;
import 'engine.dart';
import 'resolver.dart' show AnalysisContextsFactory, dartSdkDir;

const sourceDirs = ['lib', 'bin', 'test', 'integration_test'];

Future<Never> runProxy(
  List<String> args,
  List<Generator> generators, {
  AnalysisContextsFactory? contexts,
}) async {
  final sdk = dartSdkDir();
  final runtime =
      Platform.environment['REGEN_DARTAOTRUNTIME'] ??
      p.join(sdk, 'bin', 'dartaotruntime');
  final snapshot =
      Platform.environment['REGEN_FRONTEND_SERVER'] ??
      p.join(sdk, 'bin', 'snapshots', 'frontend_server_aot.dart.snapshot');

  final uris = await _UriMapper.fromArgs(args);
  final root = uris.projectRoot;
  final log = _Log(root);
  final engine = RegenEngine(generators, root: root, contexts: contexts);

  // In incremental mode (run, test) start the compiler first: its startup
  // overlaps with the initial generation, and the first `compile` waits in
  // stdin meanwhile. In batch mode (release builds) it compiles the file
  // named in the arguments right away, so generate before starting it.
  final incremental = args.contains('--incremental');
  Future<void> initialGenerate() async {
    final sw = Stopwatch()..start();
    final results = await engine.processAll(sourceDirs);
    _report(results, root);
    engine.writeDiagnostics();
    log.write(
      'initial generate in $root: ${results.length} files, '
      '${results.where((r) => r.written).length} written, '
      '${sw.elapsedMilliseconds}ms${incremental ? '' : ' (batch)'}',
    );
  }

  if (!incremental) await initialGenerate();
  final server = await Process.start(runtime, [snapshot, ...args]);
  final stdoutDone = stdout.addStream(server.stdout);
  final stderrDone = stderr.addStream(server.stderr);
  // Watching a signal replaces its default action, so the proxy exits
  // itself; and it exits with the compiler, which flutter_tools may kill or
  // stop without closing our stdin.
  Future<Never> finish(int code) async {
    await Future.wait([stdoutDone, stderrDone])
        .timeout(const Duration(seconds: 2), onTimeout: () => const []);
    log.close();
    exit(code);
  }

  for (final s in [ProcessSignal.sigterm, ProcessSignal.sigint]) {
    s.watch().listen((_) {
      server.kill(s);
      server.exitCode
          .timeout(
            const Duration(seconds: 2),
            onTimeout: () {
              server.kill(ProcessSignal.sigkill);
              return 128 + 15;
            },
          )
          .then(finish);
    });
  }
  unawaited(server.exitCode.then(finish));

  // Run by the AOT starter: if the starter disappears without a signal
  // (SIGKILL), don't outlive it.
  final parent = int.tryParse(Platform.environment['REGEN_PARENT_PID'] ?? '');
  if (parent != null) {
    Timer.periodic(const Duration(seconds: 2), (_) {
      if (!Process.killPid(parent, ProcessSignal.sigcont)) {
        server.kill(ProcessSignal.sigkill);
      }
    });
  }

  if (incremental) await initialGenerate();

  final input = StreamIterator(
    stdin.transform(utf8.decoder).transform(const LineSplitter()),
  );
  // Lines between `<command> <boundary>` and `<boundary>`.
  String? boundary;
  List<String>? recompiled;
  try {
    while (await input.moveNext()) {
      final line = input.current;
      if (boundary != null) {
        if (line == boundary) {
          if (recompiled != null) {
            final extra = await _regenerate(
              recompiled,
              engine,
              uris,
              log,
              root,
            );
            for (final uri in extra) {
              server.stdin.writeln(uri);
            }
            recompiled = null;
          }
          boundary = null;
        } else {
          recompiled?.add(line);
        }
        server.stdin.writeln(line);
        continue;
      }
      final words = line.split(' ');
      switch (words.first) {
        case 'recompile' when words.length >= 2:
          boundary = words.last;
          recompiled = [];
        case 'compile-expression' || 'compile-expression-to-js'
            when words.length == 2:
          boundary = words.last;
      }
      server.stdin.writeln(line);
    }
  } finally {
    await server.stdin.close();
  }

  return finish(await server.exitCode);
}

/// Regenerates parts affected by the invalidated [uris] and returns the
/// URIs to add to the invalidation list.
Future<List<String>> _regenerate(
  List<String> uris,
  RegenEngine engine,
  _UriMapper mapper,
  _Log log,
  String root,
) async {
  final sw = Stopwatch()..start();
  final listed = uris.toSet();
  final uriOfPath = <String, String>{};
  for (final uri in uris) {
    final path = mapper.toPath(uri);
    if (path != null) uriOfPath[p.normalize(path)] = uri;
  }
  final affected = engine.affectedBy(uriOfPath.keys);
  final extra = <String>[];
  final results = <FileResult>[];
  for (final path in affected) {
    final r = await engine.process(path);
    if (r == null) continue;
    results.add(r);
    if (!r.written) continue;
    // Spell new URIs like flutter_tools does; reuse its spelling when the
    // library itself was listed.
    final libUri = uriOfPath[path] ?? mapper.toUri(path);
    for (final part in r.writtenParts) {
      final ext = engine.parts.extensionOf(part)!;
      final partUri = engine.parts.partOf(libUri, ext);
      if (!listed.contains(partUri)) extra.add(partUri);
    }
    if (!listed.contains(libUri)) extra.add(libUri);
  }
  _report(results, root);
  engine.writeDiagnostics();
  log.write(
    'recompile: ${uris.length} invalidated, ${affected.length} '
    'affected, ${results.length} with generators, +${extra.length} uris, '
    '${sw.elapsedMilliseconds}ms',
  );
  return extra;
}

void _report(List<FileResult> results, String root) {
  for (final r in results) {
    for (final d in r.diagnostics) {
      stderr.writeln(d.format(root));
    }
  }
}

/// Maps between file paths and the URIs flutter_tools sends (file:,
/// package:, or a custom --filesystem-scheme).
final _drivePath = RegExp(r'^[A-Za-z]:[\\/]');

class _UriMapper {
  final PackageConfig? packages;
  final String? scheme;
  final List<String> roots;

  /// The app's directory. Gradle and Xcode builds don't start the compiler
  /// there, so it comes from `--packages <root>/.dart_tool/package_config.json`.
  final String projectRoot;
  _UriMapper(this.packages, this.scheme, this.roots, this.projectRoot);

  static Future<_UriMapper> fromArgs(List<String> args) async {
    String? packagesPath, scheme;
    final roots = <String>[];
    for (var i = 0; i < args.length; i++) {
      String? value(String name) {
        if (args[i] == name && i + 1 < args.length) return args[++i];
        if (args[i].startsWith('$name=')) {
          return args[i].substring(name.length + 1);
        }
        return null;
      }

      packagesPath ??= value('--packages');
      scheme ??= value('--filesystem-scheme');
      final root = value('--filesystem-root');
      if (root != null) roots.add(root);
    }
    PackageConfig? config;
    var root = Directory.current.path;
    if (packagesPath != null) {
      final path = p.normalize(filePathOf(packagesPath));
      config = await loadPackageConfigUri(Uri.file(path));
      final dartTool = p.dirname(path);
      if (p.basename(dartTool) == '.dart_tool') root = p.dirname(dartTool);
    }
    return _UriMapper(config, scheme, roots, p.normalize(root));
  }

  String? toPath(String text) {
    // `D:\a\b.dart` would parse as a URI with scheme `d`.
    if (Platform.isWindows && _drivePath.hasMatch(text))
      return p.absolute(text);
    final uri = Uri.tryParse(text);
    if (uri == null) return null;
    if (uri.scheme == 'file') return uri.toFilePath();
    if (uri.scheme == 'package') return packages?.resolve(uri)?.toFilePath();
    if (uri.scheme == scheme) {
      for (final root in roots) {
        final path = p.join(root, p.joinAll(uri.pathSegments));
        if (File(path).existsSync()) return path;
      }
    }
    if (uri.scheme.isEmpty) return p.absolute(text);
    return null;
  }

  /// flutter_tools' ResidentCompiler._mapFileUri.
  String toUri(String path) {
    final scheme = this.scheme;
    if (scheme != null) {
      for (final root in roots) {
        if (p.isWithin(root, path)) {
          return '$scheme:///${p.posix.joinAll(p.split(p.relative(path, from: root)))}';
        }
      }
    }
    return (packages?.toPackageUri(Uri.file(path)) ?? Uri.file(path))
        .toString();
  }
}

/// Timing log in `.dart_tool/regen/proxy.log`; stdout belongs to
/// flutter_tools and stderr is shown to the user as errors.
class _Log {
  final IOSink? _sink;
  _Log(String root) : _sink = _open(root);

  static IOSink? _open(String root) {
    try {
      final dir = Directory(p.join(root, '.dart_tool', 'regen'))
        ..createSync(recursive: true);
      return File(p.join(dir.path, 'proxy.log'))
          .openWrite(mode: FileMode.append);
    } catch (_) {
      return null;
    }
  }

  void write(String message) =>
      _sink?.writeln('${DateTime.now().toIso8601String()} $message');

  void close() => _sink?.close();
}
