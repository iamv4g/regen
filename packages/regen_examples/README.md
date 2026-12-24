# regen_examples

Example generators for [regen](../regen): annotate a declaration and its
code is in `<file>.g.dart` as you type. They use only regen's public API
(`package:regen/regen.dart`), so read them as a reference for writing
generators; regen's own tests and benchmarks run them too.

```yaml
# pubspec.yaml
dependencies:
  regen_examples:       # brings regen with it
    git: {url: https://github.com/iamv4g/regen, path: packages/regen_examples}
regen:
  experiments: [augmentations]
```

```dart
import 'package:regen_examples/regen_examples.dart';
part 'models.g.dart';

@JsonCodable(fieldRename: 'snake')
@Data()
class User {
  final String firstName;
  User({required this.firstName});
}
```

- `lib/regen_examples.dart`: the annotations. It imports nothing, so app
  code can use it.
- `lib/regen_generators.dart`: the `generators` list regen finds through
  the package_config; the generators are in `lib/src/`.

One package keeps the example simple. A generator package meant for
others would split the two (annotations in `foo`, generators in
`foo_regen`, a dev dependency), so that an app's dependencies don't bring
in regen and the analyzer. See regen's README for the analysis_options.yaml
and IDE setup.

## Generators


| Annotation | On | Adds |
|---|---|---|
| `@JsonCodable({fieldRename, includeIfNull})` | class | `fromJson` constructor, `toJson()` |
| `@JsonKey({name, ignore, defaultValue, includeIfNull})` | field | per-field options |
| `@Data()` | class | `toString`, `==` / `hashCode` (collections by content), `copyWith` |
| `@JsonEncodable()` / `@JsonDecodable()` | class | only `toJson` / only `fromJson` |
| `@Memoize({impl})` | method, getter, top-level function without a body | caches results of `_name` (or `impl`) per instance, keyed by all arguments |
| `@EnumHelpers()` | enum | `isX` getters, `tryParse`, exhaustive `when` |

All of them add members, so they need the `augmentations` experiment.

JsonCodable handles these types:
- `String`, `bool`, `int`, `double`, `num`, `Object`/`dynamic`
- `DateTime`, `Uri`, `Duration` (µs), `BigInt`
- enums (by name)
- any class with `fromJson`/`toJson`
- `List`/`Set`/`Iterable`/`Map<String, T>` of the above, nullable or not

It reports an error, with file:line:col, when a field's class has no
`fromJson`. Subclasses of JSON-serializable classes call
`super.fromJson(json)` and extend `super.toJson()`. A hand-written `fromJson`
can take any JSON value.

The Dart team's own `package:json` test suite passes 11/11 on regen, with
only the import, the part line and `includeIfNull: false` changed. See
[`tests/json_conformance`](../../tests/json_conformance).
