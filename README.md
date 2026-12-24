# regen

Code generation for Dart and Flutter that runs as you type, without
build_runner. Annotate a declaration and its generated code is in a part
of the file before you save: in an IDE the analysis server writes it from
the editor's buffer, so the hot reload on save already sees it.

```dart
import 'package:regen_examples/regen_examples.dart';
part 'user.g.dart';

@JsonCodable(fieldRename: 'snake')
@Data()
class User {
  final String firstName;
  User({required this.firstName});
}
// User.fromJson, toJson, copyWith, ==, hashCode, toString: in user.g.dart
```

Generators are plain Dart classes on the analyzer's AST and element model,
in the spirit of source_gen; they are not Dart macros. regen needs Dart
3.14 / Flutter 3.50 or later.

| Package | |
|---|---|
| [`packages/regen`](packages/regen) | the engine: generator API, CLI (`generate`, `watch`, `init`), compiler starter. Setup and docs are in its README |
| [`packages/regen_plugin`](packages/regen_plugin) | analyzer plugin: generates as you type in VS Code, IntelliJ / Android Studio and any editor with the Dart LSP |
| [`packages/regen_examples`](packages/regen_examples) | example generators: `@JsonCodable`, `@Data`, `@Memoize`, `@EnumHelpers` |
| [`tests/json_conformance`](tests/json_conformance) | the Dart team's `package:json` test suite, run on the example generators |
| [`tests/plugin_e2e`](tests/plugin_e2e) | drives `dart language-server` with the plugin |
| [`tests/flutter_reload`](tests/flutter_reload) | `flutter run` through regen's starter on the flutter-tester device, with hot reloads |

regen is experimental (0.0.1) and not on pub.dev yet; depend on it from
git (see [Setup](packages/regen#setup)).

## Development

```sh
cd packages/regen && dart pub get && dart test
cd tests/json_conformance && dart pub get && dart run regen generate --check \
  && dart test --enable-experiment=augmentations
cd tests/plugin_e2e && dart pub get && python3 lsp_e2e.py
cd tests/flutter_reload && flutter pub get && python3 tool/reload_test.py
```

## License

Apache License 2.0, see [LICENSE](LICENSE). The code regen and its example
generators write into your project is yours, under any license you choose.
`tests/json_conformance` is the Dart project's code under its BSD license.
