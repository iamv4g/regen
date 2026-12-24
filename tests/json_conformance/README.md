# json_conformance

The test suite of `package:json` 0.20.4, the Dart team's `@JsonCodable`
macro, run against regen's example generators. Three mechanical edits:
- the import becomes `package:regen_examples`
- a `part '<file>.g.dart';` line is added
- `@JsonCodable()` / `@JsonEncodable()` get `includeIfNull: false`:
  package:json always omits null fields; regen writes them unless told
  not to, like json_serializable.

11/11 pass, and `dart analyze` is clean. These files keep the Dart
project's BSD license (`LICENSE` here).

```sh
dart pub get
dart run regen generate --check
dart test --enable-experiment=augmentations
```
