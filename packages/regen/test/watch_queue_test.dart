import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:regen/src/watch_queue.dart';
import 'package:test/test.dart';

const ms = Duration(milliseconds: 1);

/// A queue whose generations take [work]; records the batches.
class Recorder {
  final batches = <Set<String>>[];
  final events = <String>[];
  late final WatchQueue queue;

  Recorder({Duration work = Duration.zero, String? gitDir, bool fail = false}) {
    queue = WatchQueue(
      quick: ms * 10,
      quiet: ms * 60,
      maxDelay: ms * 300,
      gitDir: gitDir,
      generate: (batch) async {
        batches.add(batch);
        events.add('generate ${(batch.toList()..sort()).join(',')}');
        await Future<void>.delayed(work);
        if (fail) throw StateError('generator crashed');
      },
    );
  }
}

Future<void> wait(int n) => Future<void>.delayed(ms * n);

void main() {
  test('one save: one generation', () async {
    final r = Recorder();
    r.queue.add('a');
    r.queue.add('a'); // the same save's second event
    await wait(40);
    await r.queue.idle;
    expect(r.events, ['generate a']);
  });

  test('files changing together wait for the quiet period', () async {
    final r = Recorder();
    r.queue.add('a');
    await wait(5);
    r.queue.add('b'); // a second file: wait for quiet
    await wait(40); // longer than quick, shorter than quiet
    r.queue.add('c');
    await wait(30);
    expect(r.events, isEmpty);
    await wait(80);
    await r.queue.idle;
    expect(r.events, ['generate a,b,c']);
  });

  test('saves during a generation end in one more generation', () async {
    final r = Recorder(work: ms * 50);
    r.queue.add('a');
    await wait(15); // generating
    for (var i = 0; i < 5; i++) {
      r.queue.add('a');
      await wait(12);
    }
    await wait(200);
    await r.queue.idle;
    expect(r.batches.length, 2);
  });

  test('a burst that never pauses still generates every maxDelay', () async {
    final r = Recorder();
    final stop = DateTime.now().add(const Duration(milliseconds: 800));
    var i = 0;
    while (DateTime.now().isBefore(stop)) {
      r.queue.add('f${i++ % 3}');
      await wait(20);
    }
    expect(r.batches.length, greaterThanOrEqualTo(1));
    await wait(150);
    await r.queue.idle;
  });

  test('waits while git holds its index lock', () async {
    final dir = Directory.systemTemp.createTempSync('regen_git');
    addTearDown(() => dir.deleteSync(recursive: true));
    final git = Directory(p.join(dir.path, '.git'))..createSync();
    final lock = File(p.join(git.path, 'index.lock'))..createSync();
    expect(findGitDir(p.join(dir.path)), git.path);

    final r = Recorder(gitDir: git.path);
    r.queue.add('a');
    await wait(150);
    r.queue.add('b');
    await wait(150);
    expect(r.events, isEmpty);
    lock.deleteSync();
    await wait(150);
    await r.queue.idle;
    expect(r.events, ['generate a,b']);
  });

  test('a generation that throws still lets the next one run', () async {
    final r = Recorder(fail: true);
    r.queue.add('a');
    await wait(40);
    await r.queue.idle;
    r.queue.add('b');
    await wait(150);
    await r.queue.idle;
    expect(r.events, ['generate a', 'generate b']);
  });

  test('finds the git directory of a worktree', () {
    final dir = Directory.systemTemp.createTempSync('regen_git');
    addTearDown(() => dir.deleteSync(recursive: true));
    final pkg = Directory(p.join(dir.path, 'wt', 'pkg'))
      ..createSync(recursive: true);
    File(p.join(dir.path, 'wt', '.git'))
        .writeAsStringSync('gitdir: ../main/.git/worktrees/wt\n');
    expect(
      findGitDir(pkg.path),
      p.join(dir.path, 'main', '.git', 'worktrees', 'wt'),
    );
  });
}
