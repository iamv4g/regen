// A project's regen settings: the `regen:` section of its pubspec.yaml.
//
//   regen:
//     part_extension: .regen.dart # default .g.dart, like build_runner
//     experiments:                # all off by default
//       - augmentations
//       - analyzer_cache
//       - compiler_starter
//
// Everything regen does by default rests on stable APIs: the analyzer's
// public API, plain Dart in the generated parts, the analyzer plugin API.
// What rests on something that may change without notice is an experiment,
// off unless listed here (see [Experiment]).
//
// The starter reads this file too, so this library only uses dart: (no
// package:yaml). It reads the subset of YAML above: `key: value`, flow lists
// (`[a, b]`), block lists, quotes and comments. Anything else is reported in
// [RegenConfig.problems] and left at its default.

import 'dart:io';

/// What regen can do on top of stable APIs, if a project opts in.
enum Experiment {
  /// Generators that add members to a type, complete a declaration written
  /// without a body, or add interfaces and mixins generate `augment`
  /// declarations: Dart's augmentations experiment. The project also has to
  /// enable it for the Dart tools (analysis_options.yaml `enable-experiment`,
  /// `--enable-experiment=augmentations`). Off: those generators report an error
  /// and only plain declarations (`addTopLevel`) are generated.
  augmentations('augmentations'),

  /// Keeps the analyzer's summaries in `.dart_tool/regen/analyzer`, so a
  /// new process resolves types without analyzing the dependencies again.
  /// Only the analyzer's implementation classes take a cache
  /// (`package:analyzer/src/...`, which may change in any release); with
  /// this off the runner doesn't even import them, and the cache is kept in
  /// memory for the life of the process.
  analyzerCache('analyzer_cache'),

  /// regen as Flutter's compiler (`dart run regen init`, flutter_tools'
  /// `--frontend-server-starter-path` and the frontend_server protocol):
  /// parts regenerated before every compile and hot reload, without an
  /// editor. Off: the starter passes everything to the SDK's compiler
  /// unchanged.
  compilerStarter('compiler_starter');

  const Experiment(this.key);

  /// The name in `regen: experiments:`.
  final String key;

  static Experiment? byKey(String key) {
    for (final e in values) {
      if (e.key == key) return e;
    }
    return null;
  }
}

class RegenConfig {
  RegenConfig({
    this.partExtension = defaultPartExtension,
    this.experiments = const {},
    this.problems = const [],
  });

  static const defaultPartExtension = '.g.dart';

  /// Extension of the part each library's generators are written to
  /// (`user.dart` -> `user.g.dart`), for generators that don't name their
  /// own ([Generator.partExtension]).
  final String partExtension;

  final Set<Experiment> experiments;

  /// What could not be read; the setting keeps its default.
  final List<String> problems;

  bool has(Experiment e) => experiments.contains(e);

  /// Null when [ext] can be a part extension (`.g.dart`, `.schema.dart`),
  /// otherwise why not.
  static String? checkPartExtension(String ext) =>
      RegExp(r'^(\.[A-Za-z0-9_-]+)+\.dart$').hasMatch(ext)
      ? null
      : '`$ext` is not a part extension: it starts with a dot and '
            'ends with `.<name>.dart`, like `.g.dart`';

  /// The settings in `<root>/pubspec.yaml`.
  static RegenConfig load(String root) {
    final file = File('$root${Platform.pathSeparator}pubspec.yaml');
    try {
      return parse(file.readAsStringSync());
    } on FileSystemException {
      return RegenConfig();
    }
  }

  static RegenConfig parse(String pubspec) {
    final problems = <String>[];
    final lines = pubspec.split(RegExp(r'\r?\n'));
    final start = lines.indexWhere((l) => RegExp(r'^regen\s*:').hasMatch(l));
    if (start < 0) return RegenConfig();
    final head = _value(lines[start].substring(lines[start].indexOf(':') + 1));
    if (head.isNotEmpty) {
      return RegenConfig(
        problems: [
          'pubspec.yaml: write the regen settings as an indented block '
              'under `regen:`',
        ],
      );
    }

    // The section: indented lines until the next top-level key.
    final entries = <(String, String, List<String>)>[]; // key, value, items
    int? indent;
    for (final line in lines.skip(start + 1)) {
      final text = _stripComment(line);
      if (text.trim().isEmpty) continue;
      if (!line.startsWith(' ')) break;
      final depth = text.length - text.trimLeft().length;
      final body = text.trim();
      indent ??= depth;
      if (depth > indent || (depth == indent && body.startsWith('- '))) {
        if (entries.isNotEmpty && body.startsWith('-')) {
          entries.last.$3.add(_unquote(body.substring(1).trim()));
        } else {
          problems.add('pubspec.yaml: regen: could not read `$body`');
        }
        continue;
      }
      final colon = body.indexOf(':');
      if (depth < indent || colon < 0) {
        problems.add('pubspec.yaml: regen: could not read `$body`');
        continue;
      }
      entries.add((
        body.substring(0, colon).trim(),
        _value(body.substring(colon + 1)),
        [],
      ));
    }

    var partExtension = defaultPartExtension;
    final experiments = <Experiment>{};
    for (final (key, value, items) in entries) {
      switch (key) {
        case 'part_extension':
          final ext = _unquote(value);
          final problem = checkPartExtension(ext);
          if (problem == null) {
            partExtension = ext;
          } else {
            problems.add('pubspec.yaml: regen: part_extension: $problem');
          }
        case 'experiments':
          final names = [
            ...items,
            if (value.startsWith('[') && value.endsWith(']'))
              for (final n in value.substring(1, value.length - 1).split(','))
                if (n.trim().isNotEmpty)
                  _unquote(n.trim())
                else if (value.isNotEmpty)
                  _unquote(value),
          ];
          for (final n in names) {
            final e = Experiment.byKey(n);
            if (e != null) {
              experiments.add(e);
            } else {
              problems.add(
                'pubspec.yaml: regen: unknown experiment `$n` '
                '(${Experiment.values.map((e) => e.key).join(', ')})',
              );
            }
          }
        default:
          problems.add(
            'pubspec.yaml: regen: unknown setting `$key` '
            '(part_extension, experiments)',
          );
      }
    }
    return RegenConfig(
      partExtension: partExtension,
      experiments: experiments,
      problems: problems,
    );
  }

  static String _value(String s) => _stripComment(s).trim();

  /// Drops a ` # comment` (a `#` at the start or after a space, outside
  /// quotes).
  static String _stripComment(String line) {
    String? quote;
    for (var i = 0; i < line.length; i++) {
      final c = line[i];
      if (quote != null) {
        if (c == quote) quote = null;
      } else if (c == '"' || c == "'") {
        quote = c;
      } else if (c == '#' && (i == 0 || line[i - 1] == ' ')) {
        return line.substring(0, i).trimRight();
      }
    }
    return line;
  }

  static String _unquote(String s) {
    if (s.length >= 2 &&
        (s.startsWith('"') && s.endsWith('"') ||
            s.startsWith("'") && s.endsWith("'"))) {
      return s.substring(1, s.length - 1);
    }
    return s;
  }
}

/// A path flutter_tools passes (`--packages`), which is a file path, or a
/// `file:` URI. A Windows path such as `D:\a\b` is not a URI with scheme
/// `d`.
String filePathOf(String value) => value.startsWith('file:')
    ? Uri.parse(value).toFilePath()
    : File(value).absolute.path;

/// The signals that stop a process and that it can watch here: Windows
/// supports watching SIGINT only.
List<ProcessSignal> get stopSignals => [
  if (!Platform.isWindows) ProcessSignal.sigterm,
  ProcessSignal.sigint,
];

/// Renames [from] over [to]. On Windows that fails while another process
/// (an antivirus, an IDE, the analyzer) has [to] open, usually only for a
/// moment: retried for up to 2 seconds.
void replaceFile(String from, String to) {
  for (var i = 0; ; i++) {
    try {
      File(from).renameSync(to);
      return;
    } on FileSystemException {
      if (!Platform.isWindows || i == 20) rethrow;
      sleep(const Duration(milliseconds: 100));
    }
  }
}
