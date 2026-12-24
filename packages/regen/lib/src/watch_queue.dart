import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

/// Turns file changes into generations for `regen watch`:
///
/// - One save is one batch: changes are collected for [quick] after the last
///   one. When several files change together (a git checkout, a rename
///   across files, `dart format .`), the batch waits until no change came for
///   [quiet], so parts aren't generated from half of them. A batch waits as
///   long as git holds its index lock (checkout, rebase, stash).
/// - One generation runs at a time; changes during it form the next batch.
///   Changes that come while a generation runs, or within [quiet] after
///   one, or while a batch already waits for [quiet], wait for [quiet] too:
///   saves are coming in a row. A burst that never pauses is still
///   generated every [maxDelay].
///
/// `watch` doesn't hot reload: like build_runner and the cancelled macros,
/// it leaves that to whoever runs the app (the IDE on save, `r` in a
/// terminal).
class WatchQueue {
  WatchQueue({
    required this.generate,
    this.quick = const Duration(milliseconds: 15),
    this.quiet = const Duration(milliseconds: 200),
    this.maxDelay = const Duration(seconds: 1),
    this.gitDir,
  });

  /// Regenerates for a batch of changed paths.
  final Future<void> Function(Set<String> changed) generate;
  final Duration quick, quiet, maxDelay;

  /// The repository's git directory, whose `index.lock` holds batches back.
  final String? gitDir;

  final _pending = <String>{};
  final _clock = Stopwatch()..start();
  Duration? _firstPending;
  Timer? _timer;
  bool _timerIsQuiet = false;
  Duration _lastBusy = Duration(days: -1);
  bool _running = false;
  Completer<void>? _idle;

  void add(String path) {
    final now = _clock.elapsed;
    _firstPending ??= now;
    _pending.add(path);
    // A burst that never pauses still runs every maxDelay.
    if (_timer != null && now - _firstPending! > maxDelay) return;
    _timer?.cancel();
    final burst =
        _pending.length > 1 ||
        _running ||
        _timerIsQuiet ||
        now - _lastBusy < quiet;
    _timerIsQuiet = burst;
    _timer = Timer(burst ? quiet : quick, _due);
  }

  bool get _gitBusy =>
      gitDir != null && File(p.join(gitDir!, 'index.lock')).existsSync();

  void _due() {
    if (_gitBusy) {
      _timer = Timer(quiet, _due);
      _timerIsQuiet = true;
      return;
    }
    _timer = null;
    _timerIsQuiet = false;
    unawaited(_drain());
  }

  Future<void> _drain() async {
    if (_running) return; // the running drain picks the batch up
    _running = true;
    try {
      // More changes are coming while a timer is set.
      while (_timer == null && _pending.isNotEmpty) {
        final batch = {..._pending};
        _pending.clear();
        _firstPending = null;
        try {
          await generate(batch);
        } catch (e, st) {
          // The next change tries again.
          stderr.writeln('regen watch: $e\n$st');
        }
      }
    } finally {
      _running = false;
      _lastBusy = _clock.elapsed;
    }
    _checkIdle();
  }

  bool get _isIdle => !_running && _timer == null && _pending.isEmpty;

  void _checkIdle() {
    if (_isIdle) {
      _idle?.complete();
      _idle = null;
    }
  }

  /// Completes when nothing is pending or running (for tests and shutdown).
  Future<void> get idle =>
      _isIdle ? Future.value() : (_idle ??= Completer()).future;

  void close() {
    _timer?.cancel();
    _timer = null;
    _timerIsQuiet = false;
    _pending.clear();
    _firstPending = null;
    _idle?.complete();
    _idle = null;
  }
}

/// The git directory of the repository [root] is in, if any (`.git` may be
/// a file pointing elsewhere, in worktrees and submodules).
String? findGitDir(String root) {
  var dir = p.normalize(p.absolute(root));
  while (true) {
    final git = p.join(dir, '.git');
    if (Directory(git).existsSync()) return git;
    final file = File(git);
    if (file.existsSync()) {
      final m = RegExp(
        r'^gitdir:\s*(.+)$',
        multiLine: true,
      ).firstMatch(file.readAsStringSync());
      if (m != null) return p.normalize(p.join(dir, m.group(1)!.trim()));
    }
    final parent = p.dirname(dir);
    if (parent == dir) return null;
    dir = parent;
  }
}
