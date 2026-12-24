/// Runs a set of generators. Projects don't call this directly: regen generates
/// a runner from the `regen_generators.dart` libraries it finds (see
/// `package:regen/starter.dart`).
///
/// - `generate` (default): writes every part once; exit code 1 if a
///   generator reported an error. With `--check` (for CI) nothing is written:
///   exit code 1 when a part is out of date.
/// - `watch`: regenerates on save, including files whose generators looked at
///   the saved file (batching: `src/watch_queue.dart`). It doesn't hot
///   reload: the IDE does on save, `r` does in a terminal.
/// - `serve`: for the analyzer plugin. Reads JSON lines
///   `{"id", "path", "content"}` (an editor buffer) on stdin, regenerates the
///   file and its dependents, and answers
///   `{"id", "results": [{"path", "written", "diagnostics"}]}`.
/// - frontend_server arguments (starting with `-`): runs as the compiler
///   for flutter_tools, regenerating on every compile and hot reload.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'regen.dart';
import 'src/engine.dart';
import 'src/proxy.dart';
import 'src/resolver.dart';
import 'src/watch_queue.dart';

export 'src/resolver.dart' show AnalysisContextsFactory;

/// [analysisContexts] creates the analyzer's contexts: null for the public
/// API, `persistentAnalysisContexts` with the `analyzer_cache` experiment.
Future<void> runGenerators(
  List<String> args,
  List<Generator> generators, {
  AnalysisContextsFactory? analysisContexts,
}) async {
  final command = args.isEmpty ? 'generate' : args.first;
  if (command.startsWith('-')) {
    await runProxy(args, generators, contexts: analysisContexts);
  }

  final root = Directory.current.path;
  final check = command == 'generate' && args.contains('--check');
  final engine = RegenEngine(
    generators,
    root: root,
    write: !check,
    contexts: analysisContexts,
  );
  for (final problem in engine.config.problems) {
    stderr.writeln('regen: $problem');
  }
  switch (command) {
    case 'generate' when check:
      final results = await engine.processAll(sourceDirs);
      _print(results, root, verb: 'out of date:');
      final orphans = engine.orphanParts(sourceDirs);
      for (final o in orphans) {
        print(
          'out of date: ${p.relative(o, from: root)} (its library is gone)',
        );
      }
      final stale = results.where((r) => r.written).length + orphans.length;
      print(
        stale == 0
            ? 'all ${results.length} parts are up to date'
            : '$stale ${stale == 1 ? 'part is' : 'parts are'} out of date: run `dart run regen`',
      );
      if (stale > 0 || results.any((r) => r.hasErrors)) exitCode = 1;
      await engine.dispose();
    case 'generate':
      final sw = Stopwatch()..start();
      final results = await engine.processAll(sourceDirs);
      _print(results, root);
      engine.writeDiagnostics();
      print(
        '${results.length} files with generators, '
        '${results.where((r) => r.written).length} written, '
        '${sw.elapsedMilliseconds}ms',
      );
      if (results.any((r) => r.hasErrors)) exitCode = 1;
      await engine.dispose();
    case 'watch':
      final results = await engine.processAll(sourceDirs);
      _print(results, root);
      engine.writeDiagnostics();
      final dirs = sourceDirs.where((d) => Directory(d).existsSync()).toList();
      print('watching $dirs');
      await _watch(engine, dirs, root, results);
    case 'serve':
      await _serve(engine);
    default:
      stderr.writeln(
        'usage: dart run regen '
        '[init|generate [--check]|watch]',
      );
      exitCode = 64;
  }
}

Future<void> _watch(
  RegenEngine engine,
  List<String> dirs,
  String root,
  List<FileResult> initial,
) async {
  // File system events come about 100ms after a save on macOS (FSEvents
  // latency). Files with generators are also polled, so their parts follow a
  // save sooner; other files still wait for the event.
  final polled = <String, String>{};
  String stamp(String path) {
    final s = File(path).statSync(); // type notFound for a deleted file
    return '${s.type} ${s.modified.microsecondsSinceEpoch} ${s.size}';
  }

  void poll(Iterable<FileResult> results) {
    for (final r in results) {
      polled.putIfAbsent(r.source, () => stamp(r.source));
    }
  }

  final queue = WatchQueue(
    gitDir: findGitDir(root),
    generate: (changed) async {
      final sw = Stopwatch()..start();
      final results = <FileResult>[];
      for (final path in engine.affectedBy(changed)) {
        final r = await engine.process(path);
        if (r != null) results.add(r);
      }
      _print(results, root, timing: sw.elapsedMilliseconds);
      engine.writeDiagnostics();
      poll(results);
    },
  );

  poll(initial);
  final poller = Timer.periodic(const Duration(milliseconds: 20), (_) {
    for (final e in polled.entries) {
      final now = stamp(e.key);
      if (now == e.value) continue;
      polled[e.key] = now;
      queue.add(e.key);
    }
  });

  final subs = [
    for (final d in dirs)
      Directory(d).watch(recursive: true).listen((e) {
        final path = p.normalize(p.absolute(e.path));
        if (!path.endsWith('.dart') || engine.isGeneratedPath(path)) return;
        final known = polled[path];
        if (known != null) {
          // Already seen by the poller, unless it was deleted or replaced.
          if (!File(path).existsSync()) {
            polled.remove(path);
          } else if (known == stamp(path)) {
            return;
          }
        }
        queue.add(path);
      }),
  ];
  await ProcessSignal.sigint.watch().first;
  poller.cancel();
  for (final s in subs) {
    await s.cancel();
  }
  await queue.idle.timeout(const Duration(seconds: 5), onTimeout: () {});
  queue.close();
  await engine.dispose();
}

void _print(
  List<FileResult> results,
  String root, {
  int? timing,
  String verb = 'wrote',
}) {
  for (final r in results) {
    for (final d in r.diagnostics) {
      stderr.writeln(d.format(root));
    }
    for (final part in r.writtenParts) {
      print(
        '$verb ${p.relative(part, from: root)}'
        '${timing == null ? '' : ' (${timing}ms)'}',
      );
    }
  }
}

Future<void> _serve(RegenEngine engine) async {
  final trace = Platform.environment['REGEN_TRACE'];
  final traceSink = trace == null
      ? null
      : File(trace).openWrite(mode: FileMode.append);
  final lines = stdin.transform(utf8.decoder).transform(const LineSplitter());
  await for (final line in lines) {
    final t0 = DateTime.now();
    final Object? id;
    final List<Map<String, Object?>> results;
    try {
      final request = jsonDecode(line) as Map<String, Object?>;
      id = request['id'];
      final path = p.normalize(request['path'] as String);
      final content = request['content'] as String?;
      // What the plugin showed for this content while it had no answer.
      final shown = request['shown'];
      results = [];
      // The plugin sees parts as files like any other. Their content is
      // ours: the analyzer must keep reading what regen writes.
      if (engine.isGeneratedPath(path)) {
        stdout.writeln(jsonEncode({'id': id, 'results': results}));
        continue;
      }
      engine.resolver.overlay(path, content);
      for (final f in engine.affectedBy([path])) {
        final r = await engine.process(
          f,
          content: f == path ? content : engine.resolver.overlayOf(f),
        );
        if (r == null) continue;
        final diagnostics = [for (final d in r.diagnostics) d.toJson()];
        if (f == path &&
            shown != null &&
            !r.written &&
            jsonEncode(shown) != jsonEncode(diagnostics)) {
          engine.rewriteParts(path);
        }
        results.add({
          'path': r.source,
          'written': r.written,
          'diagnostics': diagnostics,
        });
      }
    } catch (e, st) {
      stderr.writeln('regen serve: $e\n$st');
      continue;
    }
    final t1 = DateTime.now();
    engine.writeDiagnostics();
    stdout.writeln(jsonEncode({'id': id, 'results': results}));
    traceSink?.writeln(
      '${t0.microsecondsSinceEpoch} ${t1.difference(t0).inMicroseconds} '
      '${results.where((r) => r['written'] == true).length}',
    );
  }
  await traceSink?.close();
  await engine.dispose();
}
