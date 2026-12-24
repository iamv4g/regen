/// Analyzer plugin for regen.
///
/// Enable it in the app's analysis_options.yaml:
///
/// ```yaml
/// plugins:
///   regen_plugin:
///     git: {url: https://github.com/iamv4g/regen, path: packages/regen_plugin}
/// ```
///
/// For each analyzed file of a project that depends on regen, the plugin
/// sends the editor's content to the project's generator runner (regen's
/// `lib/starter.dart serve`, one process per project; nothing has to be set
/// up in the project). The runner regenerates the file's parts
/// and the parts of files that depend on it, while you type and before you
/// save, so the editor's reload on save already compiles the new part. The
/// analysis server notices the changed part and analyzes again. This time
/// the plugin reports the generator diagnostics for that content, so they show
/// up in the Problems view.
///
/// With `REGEN_TRACE=<file>` in the analysis server's environment, the
/// plugin and the runner append the time of each request and generation to
/// that file (`tests/plugin_e2e/lsp_latency.py`).
///
/// Analysis rules run synchronously and the runner answers asynchronously.
/// A new content is therefore reported on the next analysis, which the
/// regenerated part triggers. With no fresh answer yet (`dart analyze`),
/// the diagnostics the last compile or `dart run regen` stored in
/// `.dart_tool/regen/diagnostics.json` are reported when the file is
/// unchanged since then.
///
/// The request carries what the rule showed for the content meanwhile. If
/// the answer differs and the runner had no part to write (the part was
/// already current, as when a project is opened with no stored
/// diagnostics), the runner writes the part again unchanged, so the analysis
/// server still analyzes the library again and the answer shows up.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:analysis_server_plugin/plugin.dart';
import 'package:analysis_server_plugin/registry.dart';
import 'package:analyzer/analysis_rule/analysis_rule.dart';
import 'package:analyzer/analysis_rule/rule_context.dart';
import 'package:analyzer/analysis_rule/rule_visitor_registry.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:analyzer/error/error.dart';

final plugin = RegenPlugin();

class RegenPlugin extends Plugin {
  final _daemons = <String, _Daemon>{};

  @override
  String get name => 'regen';

  @override
  void register(PluginRegistry registry) {
    registry.registerWarningRule(RegenDiagnosticsRule(this));
  }

  @override
  Future<void> shutDown() async {
    for (final d in _daemons.values) {
      d.close();
    }
    _daemons.clear();
  }

  _Daemon _daemonFor(_Project project) =>
      _daemons[project.root] ??= _Daemon(project.root, project.starter);
}

class RegenDiagnosticsRule extends MultiAnalysisRule {
  static const error = LintCode(
    'regen_error',
    '{0}',
    severity: DiagnosticSeverity.ERROR,
  );
  static const warning = LintCode(
    'regen_warning',
    '{0}',
    severity: DiagnosticSeverity.WARNING,
  );
  static const info = LintCode(
    'regen_info',
    '{0}',
    severity: DiagnosticSeverity.INFO,
  );

  final RegenPlugin plugin;

  RegenDiagnosticsRule(this.plugin)
    : super(
        name: 'regen',
        description:
            'Runs regen generators on the editor content and '
            'reports their diagnostics.',
      );

  @override
  List<DiagnosticCode> get diagnosticCodes => const [error, warning, info];

  @override
  void registerNodeProcessors(
    RuleVisitorRegistry registry,
    RuleContext context,
  ) {
    registry.addCompilationUnit(this, _Visitor(this, context));
  }
}

class _Visitor extends SimpleAstVisitor<void> {
  final RegenDiagnosticsRule rule;
  final RuleContext context;
  _Visitor(this.rule, this.context);

  @override
  void visitCompilationUnit(CompilationUnit node) {
    final unit = context.currentUnit;
    if (unit == null) return;
    final path = unit.file.path;
    // Parts with another name (`regen: part_extension:`, a generator's own)
    // reach the runner, which ignores them.
    if (!path.endsWith('.dart') || path.endsWith('.g.dart')) return;
    final project = _projectOf(path);
    if (project == null) return;
    final root = project.root;

    final content = unit.content;
    final hash = fnv(content);
    final daemon = rule.plugin._daemonFor(project);
    final known = daemon.results[path];
    List<Map<String, Object?>>? diagnostics;
    if (known != null && known.hash == hash) {
      diagnostics = known.diagnostics;
    } else {
      diagnostics = _stored(root, path, content);
      daemon.request(path, content, hash, diagnostics ?? const []);
    }
    for (final d in diagnostics ?? const <Map<String, Object?>>[]) {
      final offset = d['offset'] as int;
      final length = d['length'] as int;
      if (offset + length > content.length) continue;
      rule.reportAtOffset(
        offset,
        length == 0 ? 1 : length,
        diagnosticCode: switch (d['severity']) {
          'error' => RegenDiagnosticsRule.error,
          'warning' => RegenDiagnosticsRule.warning,
          _ => RegenDiagnosticsRule.info,
        },
        arguments: ['[${d['generator']}] ${d['message']}'],
      );
    }
  }

  /// Diagnostics from the last compile, if [path] still has that content.
  List<Map<String, Object?>>? _stored(
    String root,
    String path,
    String content,
  ) {
    final file = File('$root/.dart_tool/regen/diagnostics.json');
    try {
      if (File(path).readAsStringSync() != content || !file.existsSync()) {
        return null;
      }
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      return (json[path] as List?)?.cast<Map<String, Object?>>();
    } catch (_) {
      return null;
    }
  }
}

/// A project that uses regen, and the starter its runner is launched with.
class _Project {
  final String root;
  final String starter;
  _Project(this.root, this.starter);
}

final _projects = <String, (_Project?, DateTime)>{};

/// The project of [path]: the nearest directory above it with pubspec.yaml,
/// if its package_config lists `regen`. Nothing has to be written into the
/// project: the runner is started from the regen package itself. A project
/// without regen is looked at again after a while, for a `pub get` that
/// adds it.
_Project? _projectOf(String path) {
  var dir = File(path).parent;
  while (!File('${dir.path}/pubspec.yaml').existsSync()) {
    if (dir.parent.path == dir.path) return null;
    dir = dir.parent;
  }
  final root = dir.path;
  final now = DateTime.now();
  final known = _projects[root];
  if (known != null &&
      (known.$1 != null || now.difference(known.$2) < _recheck)) {
    return known.$1;
  }
  final project = _readProject(root);
  _projects[root] = (project, now);
  return project;
}

const _recheck = Duration(seconds: 10);

_Project? _readProject(String root) {
  final config = File('$root/.dart_tool/package_config.json');
  try {
    final json = jsonDecode(config.readAsStringSync()) as Map<String, Object?>;
    for (final pkg in (json['packages'] as List).cast<Map<String, Object?>>()) {
      if (pkg['name'] != 'regen') continue;
      var rootUri = pkg['rootUri'] as String;
      if (!rootUri.endsWith('/')) rootUri += '/';
      final starter = config.uri.resolve(rootUri).resolve('lib/starter.dart');
      final file = File.fromUri(starter);
      return file.existsSync() ? _Project(root, file.path) : null;
    }
  } catch (_) {}
  return null;
}

class _Result {
  final int hash;
  final List<Map<String, Object?>> diagnostics;
  _Result(this.hash, this.diagnostics);
}

/// The project's runner in serve mode.
class _Daemon {
  _Daemon(this.root, this.starter);

  final String root;
  final String starter;
  final results = <String, _Result>{};
  final _pending = <int, (String, int)>{};
  final _inFlight = <String, int>{};
  Process? _process;
  int _id = 0;
  bool _failed = false;

  void request(
    String path,
    String content,
    int hash,
    List<Map<String, Object?>> shown,
  ) {
    if (_failed || _inFlight[path] == hash) return;
    _trace('request');
    final id = ++_id;
    _pending[id] = (path, hash);
    _inFlight[path] = hash;
    final message = jsonEncode({
      'id': id,
      'path': path,
      'content': content,
      'shown': shown,
    });
    final process = _process;
    if (process != null) {
      process.stdin.writeln(message);
    } else {
      _queue.add(message);
      _starting ??= _start();
    }
  }

  final _queue = <String>[];
  Future<void>? _starting;

  Future<void> _start() async {
    final bin = File(Platform.resolvedExecutable).parent.path;
    final dart = '$bin${Platform.pathSeparator}dart';
    try {
      final p = await Process.start(dart, [
        '--packages=$root/.dart_tool/package_config.json',
        starter,
        'serve',
      ], workingDirectory: root);
      _process = p;
      _starting = null;
      p.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_onLine);
      p.stderr.drain<void>();
      unawaited(
        p.exitCode.then((_) {
          if (_process == p) _process = null;
          _pending.clear();
          _inFlight.clear();
        }),
      );
      for (final m in _queue) {
        p.stdin.writeln(m);
      }
      _queue.clear();
    } catch (_) {
      _failed = true;
    }
  }

  void _onLine(String line) {
    if (!line.startsWith('{')) return; // Starter logs.
    final Map<String, Object?> json;
    try {
      json = jsonDecode(line) as Map<String, Object?>;
    } catch (_) {
      return;
    }
    final request = _pending.remove(json['id']);
    if (request == null) return;
    final (path, hash) = request;
    if (_inFlight[path] == hash) _inFlight.remove(path);
    var found = false;
    for (final r in (json['results'] as List).cast<Map<String, Object?>>()) {
      final diagnostics = (r['diagnostics'] as List)
          .cast<Map<String, Object?>>();
      if (r['path'] == path) {
        results[path] = _Result(hash, diagnostics);
        found = true;
      } else {
        // A dependent, regenerated from the disk or its own buffer; its
        // next analysis asks again if the content differs.
        results.remove(r['path']);
      }
    }
    if (!found) results[path] = _Result(hash, const []);
  }

  void close() {
    _process?.stdin.close();
    _process?.kill();
  }
}

final _traceFile = Platform.environment['REGEN_TRACE'];
void _trace(String what) {
  final f = _traceFile;
  if (f == null) return;
  File(f).writeAsStringSync(
    'plugin ${DateTime.now().microsecondsSinceEpoch} $what\n',
    mode: FileMode.append,
  );
}

// FNV-1a over UTF-16 code units, 32 bit.
int fnv(String s) {
  var h = 0x811c9dc5;
  for (var i = 0; i < s.length; i++) {
    h ^= s.codeUnitAt(i);
    h = (h * 0x01000193) & 0xFFFFFFFF;
  }
  return h;
}
