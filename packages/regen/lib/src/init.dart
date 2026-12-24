// `dart run regen init`: wires a project up once. Idempotent.
//
// - tool/regen_starter.dart: what flutter_tools starts as the compiler.
// - pubspec.yaml: the compiler_starter experiment, when there is no
//   `regen:` section yet (otherwise it asks for it).
// - analysis_options.yaml: the augmentations experiment for the analyzer,
//   when the project turned it on for regen.
// - android/gradle.properties, ios and macos xcconfigs: point release and
//   debug builds started by Gradle/Xcode at the starter.
// - .vscode/settings.json and .run/regen_main.run.xml (Flutter projects,
//   unless --no-ide): pass the starter to the IDE's `flutter run`, so hot
//   reload goes through it too. Neither IDE reads gradle.properties or the
//   xcconfigs for `flutter run`.

import 'dart:convert';
import 'dart:io';

import 'config.dart';
import 'discovery.dart';

const starterPath = 'tool/regen_starter.dart';
const _marker = 'regen';

int runInit(Project project, List<String> args) {
  final root = project.root;
  final changed = <String>[];

  final starter = File('$root/$starterPath');
  if (!starter.existsSync()) {
    starter
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('''
// Started by flutter_tools in place of the Dart compiler (see regen init).
// Regenerates the generated parts before every compile and hot reload.
import 'package:regen/starter.dart' as regen;

Future<void> main(List<String> args) => regen.main(args);
''');
    changed.add(starterPath);
  }

  final config = RegenConfig.load(root);
  String? todo;
  if (!config.has(Experiment.compilerStarter)) {
    final pubspec = File('$root/pubspec.yaml');
    final text = pubspec.readAsStringSync();
    if (RegExp(r'^regen\s*:', multiLine: true).hasMatch(text)) {
      todo =
          'Add compiler_starter to `regen: experiments:` in pubspec.yaml; '
          'until then the starter compiles without running generators.';
    } else {
      pubspec.writeAsStringSync(
        '${text.endsWith('\n') ? text : '$text\n'}\n'
        'regen:\n  experiments:\n    - compiler_starter\n',
      );
      changed.add('pubspec.yaml');
    }
  }

  final augmentations = config.has(Experiment.augmentations);
  if (augmentations && _enableExperiment(File('$root/analysis_options.yaml'))) {
    changed.add('analysis_options.yaml');
  }

  final gradle = File('$root/android/gradle.properties');
  if (gradle.existsSync() &&
      !gradle.readAsStringSync().contains('frontend-server-starter-path')) {
    gradle.writeAsStringSync(
      '\n# $_marker: run generators as part of the Dart compile.\n'
      'frontend-server-starter-path=$starterPath\n',
      mode: FileMode.append,
    );
    changed.add('android/gradle.properties');
  }

  for (final xc in [
    'ios/Flutter/Debug.xcconfig',
    'ios/Flutter/Release.xcconfig',
    'macos/Flutter/Flutter-Debug.xcconfig',
    'macos/Flutter/Flutter-Release.xcconfig',
  ]) {
    final f = File('$root/$xc');
    if (!f.existsSync() ||
        f.readAsStringSync().contains('FRONTEND_SERVER_STARTER_PATH')) {
      continue;
    }
    f.writeAsStringSync(
      '\n// $_marker: run generators as part of the Dart compile.\n'
      'FRONTEND_SERVER_STARTER_PATH=\$(SRCROOT)/../$starterPath\n',
      mode: FileMode.append,
    );
    changed.add(xc);
  }

  final runArgs = [
    if (augmentations) '--enable-experiment=augmentations',
    '--frontend-server-starter-path=$starterPath',
  ];
  final notes = [?todo];
  final ide = !args.contains('--no-ide') && _isFlutter(root);
  if (ide) {
    final vscode = _vscodeSettings(root, runArgs);
    if (vscode == _Write.changed) changed.add(vscodeSettingsPath);
    if (vscode == _Write.unreadable) {
      notes.add(
        '$vscodeSettingsPath has comments or trailing commas, so it was left '
        'alone. Add to it:\n  "$_vscodeKey": ${jsonEncode(runArgs)}',
      );
    }
    if (_intellijRunConfig(root, runArgs)) changed.add(intellijRunPath);
  }

  for (final c in changed) {
    print('updated $c');
  }
  print(changed.isEmpty ? 'regen: already set up' : 'regen: set up');
  notes.forEach(print);
  final exp = augmentations ? ' --enable-experiment=augmentations' : '';
  print('''

Run and build with${ide ? ' (VS Code and IntelliJ already pass these)' : ''}:
  flutter run  $exp --frontend-server-starter-path=$starterPath
  flutter test $exp --frontend-server-starter-path=$starterPath
  flutter build <target>$exp
Without Flutter: dart run regen [generate|watch]''');
  return 0;
}

const vscodeSettingsPath = '.vscode/settings.json';
const intellijRunPath = '.run/regen_main.run.xml';

/// Dart-Code passes it to `flutter run` only; `dart.flutterAdditionalArgs`
/// would also reach `flutter pub get`, which rejects the starter flag.
const _vscodeKey = 'dart.flutterRunAdditionalArgs';

enum _Write { changed, unchanged, unreadable }

bool _isFlutter(String root) => RegExp(
  r'^\s+flutter:\s*\n\s+sdk:\s*flutter\b',
  multiLine: true,
).hasMatch(File('$root/pubspec.yaml').readAsStringSync());

/// Adds [args] to `dart.flutterRunAdditionalArgs`, keeping what is there.
/// A settings file that isn't plain JSON (VS Code allows comments) is left
/// alone rather than rewritten without them.
_Write _vscodeSettings(String root, List<String> args) {
  final file = File('$root/$vscodeSettingsPath');
  Map<String, Object?> settings = {};
  if (file.existsSync()) {
    final text = file.readAsStringSync();
    if (text.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(text);
        if (decoded is! Map<String, Object?>) return _Write.unreadable;
        settings = decoded;
      } on FormatException {
        return _Write.unreadable;
      }
    }
  }
  final current = settings[_vscodeKey];
  if (current != null && current is! List) return _Write.unreadable;
  final list = [...?(current as List?)?.map((e) => '$e')];
  final missing = args.where((a) => !list.contains(a)).toList();
  if (missing.isEmpty) return _Write.unchanged;
  settings[_vscodeKey] = [...list, ...missing];
  file
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(settings)}\n',
    );
  return _Write.changed;
}

/// A shared IntelliJ / Android Studio run configuration for lib/main.dart
/// with the starter in *Additional run args*. Written once: after that it
/// belongs to the project.
bool _intellijRunConfig(String root, List<String> args) {
  final file = File('$root/$intellijRunPath');
  if (file.existsSync() || !File('$root/lib/main.dart').existsSync()) {
    return false;
  }
  String attr(String v) => v
      .replaceAll('&', '&amp;')
      .replaceAll('"', '&quot;')
      .replaceAll('<', '&lt;');
  file
    ..parent.createSync(recursive: true)
    ..writeAsStringSync('''
<component name="ProjectRunConfigurationManager">
  <configuration default="false" name="main.dart (regen)" type="FlutterRunConfigurationType" factoryName="Flutter">
    <option name="additionalArgs" value="${attr(args.join(' '))}" />
    <option name="filePath" value="\$PROJECT_DIR\$/lib/main.dart" />
    <method v="2" />
  </configuration>
</component>
''');
  return true;
}

/// Adds `augmentations` to analyzer.enable-experiment.
bool _enableExperiment(File options) {
  if (!options.existsSync()) {
    options.writeAsStringSync(
      'analyzer:\n  enable-experiment:\n    - augmentations\n',
    );
    return true;
  }
  final text = options.readAsStringSync();
  if (RegExp(r'^\s*-?\s*augmentations\b', multiLine: true).hasMatch(text)) {
    return false;
  }
  final lines = text.split('\n');
  final analyzer = lines.indexWhere((l) => l.trimRight() == 'analyzer:');
  if (analyzer < 0) {
    options.writeAsStringSync(
      '${text.endsWith('\n') ? text : '$text\n'}\n'
      'analyzer:\n  enable-experiment:\n    - augmentations\n',
    );
    return true;
  }
  final experiments = lines.indexWhere(
    (l) => l.trim() == 'enable-experiment:',
    analyzer,
  );
  if (experiments > analyzer) {
    lines.insert(experiments + 1, '    - augmentations');
  } else {
    lines.insertAll(analyzer + 1, [
      '  enable-experiment:',
      '    - augmentations',
    ]);
  }
  options.writeAsStringSync(lines.join('\n'));
  return true;
}
