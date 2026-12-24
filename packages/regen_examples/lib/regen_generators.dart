/// The example generators. This file is what makes a package a generator
/// package: a `lib/regen_generators.dart` with a top-level `generators` list.
/// regen finds these files through the project's package_config, so using a
/// generator package only takes adding it to pubspec.yaml.
library;

import 'package:regen/regen.dart';

import 'src/data.dart';
import 'src/enum_helpers.dart';
import 'src/json_codable.dart';
import 'src/memoize.dart';

export 'src/data.dart';
export 'src/enum_helpers.dart';
export 'src/json_codable.dart';
export 'src/memoize.dart';

const List<Generator> generators = [
  JsonCodableGenerator(),
  JsonEncodableGenerator(),
  JsonDecodableGenerator(),
  DataGenerator(),
  MemoizeGenerator(),
  EnumHelpersGenerator(),
];
