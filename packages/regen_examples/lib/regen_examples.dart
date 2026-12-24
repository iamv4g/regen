/// Annotations for the example generators. This library imports nothing,
/// so app code can use it; the generators that read the annotations are in
/// `regen_generators.dart` and only run at build time, in regen's runner.
library;

/// Adds `Name.fromJson(Map<String, Object?> json)` and
/// `Map<String, Object?> toJson()`.
///
/// Supported field types: `String`, `bool`, `int`, `double`, `num`,
/// `Object`/`dynamic`, `DateTime` (ISO 8601), `Uri`, `Duration`
/// (microseconds), `BigInt` (string), enums (by name), classes with a
/// `fromJson` constructor and a `toJson` method (or annotated with
/// `@JsonCodable`), and `List`, `Set`, `Iterable` and `Map<String, T>` of
/// those, all nullable or not.
///
/// A class that extends a JSON-serializable class (one with `fromJson` /
/// `toJson`, or annotated) calls `super.fromJson(json)` and starts its map
/// from `super.toJson()`. A hand-written `fromJson` may take any JSON value
/// (`String`, `Map<String, dynamic>`...).
class JsonCodable {
  /// How field names become keys: `'snake'` (`firstName` -> `first_name`),
  /// `'kebab'` (`first-name`), `'pascal'` (`FirstName`) or `'none'`.
  final String? fieldRename;

  /// Whether `toJson` writes keys whose value is null (default true).
  final bool includeIfNull;

  const JsonCodable({this.fieldRename, this.includeIfNull = true});
}

/// Only the `toJson` half of [JsonCodable].
class JsonEncodable {
  final String? fieldRename;
  final bool includeIfNull;
  const JsonEncodable({this.fieldRename, this.includeIfNull = true});
}

/// Only the `fromJson` half of [JsonCodable].
class JsonDecodable {
  final String? fieldRename;
  const JsonDecodable({this.fieldRename});
}

/// Per-field options for [JsonCodable].
class JsonKey {
  /// Key in the JSON map, instead of the (renamed) field name.
  final String? name;

  /// Leaves the field out of `toJson` and `fromJson`; it needs an initializer
  /// or a nullable type.
  final bool ignore;

  /// Used by `fromJson` when the key is missing or null. Any constant.
  final Object? defaultValue;

  /// Overrides [JsonCodable.includeIfNull] for this field.
  final bool? includeIfNull;

  const JsonKey({
    this.name,
    this.ignore = false,
    this.defaultValue,
    this.includeIfNull,
  });
}

/// Adds `toString`, `==` (collections compared by content), `hashCode` and
/// `copyWith`.
class Data {
  const Data();
}

/// Caches the results of a method, getter or top-level function declared
/// without a body. The implementation is the private member of the same
/// name (`_fib` for `fib`), or [impl]:
///
/// ```dart
/// @Memoize()
/// int fib(int n);
/// int _fib(int n) => n < 2 ? n : fib(n - 1) + fib(n - 2);
/// ```
///
/// Results are cached per instance (per isolate for static and top-level
/// members), keyed by all arguments.
class Memoize {
  final String? impl;
  const Memoize({this.impl});
}

/// Adds to an enum: `isValue` getters for every value, `tryParse(String)`
/// and an exhaustive `when` with one callback per value.
class EnumHelpers {
  const EnumHelpers();
}
