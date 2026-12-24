import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:regen/regen.dart' show Generator;
import 'package:regen_examples/regen_generators.dart';
import 'package:regen/src/engine.dart';
import 'package:regen/src/resolver.dart';

// `dart test` runs in the package root; regen_examples is next to it.
final _examples = p.normalize(
  p.join(Directory.current.path, '..', 'regen_examples'),
);

final dart = Platform.resolvedExecutable;

/// A throwaway package `fx` that depends on regen_examples.
class Fixture {
  Fixture._(this.root, this._generators, this._contexts);
  final String root;
  final List<Generator> _generators;
  final AnalysisContextsFactory? _contexts;
  late final RegenEngine engine = RegenEngine(
    _generators,
    root: root,
    contexts: _contexts,
  );

  /// [regen] is the pubspec's `regen:` section (default: the
  /// augmentations experiment on).
  static Future<Fixture> create(
    Map<String, String> files, {
    List<Generator>? with_,
    AnalysisContextsFactory? contexts,
    String regen = 'regen:\n  experiments: [augmentations]\n',
  }) async {
    final dir = await Directory.systemTemp.createTemp('regen_test_');
    final f = Fixture._(
      p.normalize(dir.resolveSymbolicLinksSync()),
      with_ ?? generators,
      contexts,
    );
    f.write('pubspec.yaml', 'name: fx\nenvironment:\n  sdk: ^3.14.0\n$regen');
    f.write(
      'analysis_options.yaml',
      'analyzer:\n  enable-experiment:\n    - augmentations\n',
    );
    f.write(
      '.dart_tool/package_config.json',
      jsonEncode({
        'configVersion': 2,
        'packages': [
          {
            'name': 'fx',
            'rootUri': '../',
            'packageUri': 'lib/',
            'languageVersion': '3.14',
          },
          {
            'name': 'regen_examples',
            'rootUri': Uri.directory(_examples).toString(),
            'packageUri': 'lib/',
            'languageVersion': '3.14',
          },
        ],
      }),
    );
    files.forEach(f.write);
    return f;
  }

  /// [relative] is written with `/`; the result uses the platform's separator.
  String path(String relative) => p.normalize(p.join(root, relative));

  void write(String relative, String content) {
    final file = File(path(relative));
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(content);
  }

  String read(String relative) => File(path(relative)).readAsStringSync();

  Future<List<FileResult>> generate() => engine.processAll(['lib', 'bin']);

  /// Regenerates what [changed] files affect, like watch and the proxy do.
  Future<List<FileResult>> changed(List<String> relative) async {
    final results = <FileResult>[];
    for (final f in engine.affectedBy(relative.map(path))) {
      final r = await engine.process(f);
      if (r != null) results.add(r);
    }
    return results;
  }

  /// Runs `bin/main.dart` on the VM and returns its stdout.
  Future<String> run({bool augmentations = true}) async {
    final r = await Process.run(dart, [
      if (augmentations) '--enable-experiment=augmentations',
      '--packages=${path('.dart_tool/package_config.json')}',
      path('bin/main.dart'),
    ]);
    if (r.exitCode != 0) {
      throw StateError('run failed (${r.exitCode}):\n${r.stdout}\n${r.stderr}');
    }
    return (r.stdout as String).replaceAll('\r\n', '\n').trim();
  }

  /// `dart analyze` errors and warnings.
  Future<List<String>> analyze() async {
    final r = await Process.run(dart, ['analyze', '--format=machine', root]);
    return [
      for (final line in (r.stderr as String).split('\n'))
        if (line.startsWith('ERROR') || line.startsWith('WARNING')) line,
    ];
  }

  Future<void> dispose() async {
    await engine.dispose();
    // The analyzer's byte store may still be flushing.
    for (var i = 0; ; i++) {
      try {
        await Directory(root).delete(recursive: true);
        return;
      } on FileSystemException {
        if (i == 10) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  }
}
