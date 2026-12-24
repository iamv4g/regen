import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:regen/src/discovery.dart';
import 'package:regen/src/init.dart';
import 'package:test/test.dart';

const _flutterPubspec = '''
name: app
environment:
  sdk: ^3.14.0
dependencies:
  flutter:
    sdk: flutter
''';

const _starterArg = '--frontend-server-starter-path=tool/regen_starter.dart';

void main() {
  late Directory dir;
  String read(String path) => File(p.join(dir.path, path)).readAsStringSync();
  bool exists(String path) => File(p.join(dir.path, path)).existsSync();
  void write(String path, String text) => File(p.join(dir.path, path))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(text);
  void init([List<String> args = const []]) =>
      expect(runInit(Project(dir.path), args), 0);
  List<Object?> vscodeArgs() =>
      (jsonDecode(read(vscodeSettingsPath))
              as Map)['dart.flutterRunAdditionalArgs']
          as List;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('regen_init_');
    write('pubspec.yaml', _flutterPubspec);
    write('lib/main.dart', 'void main() {}\n');
  });
  tearDown(() => dir.delete(recursive: true));

  test('a Flutter project gets VS Code and IntelliJ run settings', () {
    init();
    expect(vscodeArgs(), [_starterArg]);
    final xml = read(intellijRunPath);
    expect(xml, contains('type="FlutterRunConfigurationType"'));
    expect(xml, contains('name="additionalArgs" value="$_starterArg"'));
    expect(xml, contains(r'value="$PROJECT_DIR$/lib/main.dart"'));
    expect(read('pubspec.yaml'), contains('compiler_starter'));
  });

  test('the augmentations experiment goes to flutter run too', () {
    write(
      'pubspec.yaml',
      '${_flutterPubspec}regen:\n'
          '  experiments: [augmentations, compiler_starter]\n',
    );
    init();
    const both = ['--enable-experiment=augmentations', _starterArg];
    expect(vscodeArgs(), both);
    expect(read(intellijRunPath), contains('value="${both.join(' ')}"'));
  });

  test('existing VS Code settings are kept', () {
    write(
      vscodeSettingsPath,
      jsonEncode({
        'editor.rulers': [80],
        'dart.flutterRunAdditionalArgs': ['--flavor', 'dev'],
      }),
    );
    init();
    final settings = jsonDecode(read(vscodeSettingsPath)) as Map;
    expect(settings['editor.rulers'], [80]);
    expect(vscodeArgs(), ['--flavor', 'dev', _starterArg]);
  });

  test('VS Code settings with comments are left alone', () {
    const jsonc = '{\n  // mine\n  "editor.rulers": [80],\n}\n';
    write(vscodeSettingsPath, jsonc);
    init();
    expect(read(vscodeSettingsPath), jsonc);
  });

  test('a second init changes nothing', () {
    init();
    write(intellijRunPath, '<!-- edited -->');
    final settings = read(vscodeSettingsPath);
    init();
    expect(read(vscodeSettingsPath), settings);
    expect(read(intellijRunPath), '<!-- edited -->');
  });

  test('--no-ide and Dart-only projects get no IDE files', () {
    init(['--no-ide']);
    expect(exists(vscodeSettingsPath), isFalse);
    expect(exists(intellijRunPath), isFalse);

    write('pubspec.yaml', 'name: app\nenvironment:\n  sdk: ^3.14.0\n');
    init();
    expect(exists(vscodeSettingsPath), isFalse);
    expect(exists(intellijRunPath), isFalse);
  });
}
