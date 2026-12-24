/// The `analyzer_cache` experiment (see `regen: experiments:` in the
/// README): analyzer summaries kept on disk, in
/// `.dart_tool/regen/analyzer`, so a new regen process resolves types
/// without analyzing the dependencies again.
///
/// No public analyzer API takes a cache; the implementation class does. This
/// is the only library of regen that imports `package:analyzer/src/`. The
/// generator runner imports it only when the experiment is on, so with it off an
/// analyzer release that changes these classes can't break the runner.
library;

import 'dart:io';

import 'package:analyzer/dart/analysis/analysis_context_collection.dart';
import 'package:analyzer/file_system/file_system.dart' show ResourceProvider;
// ignore: implementation_imports
import 'package:analyzer/src/dart/analysis/analysis_context_collection.dart';
// ignore: implementation_imports
import 'package:analyzer/src/dart/analysis/byte_store.dart';
// ignore: implementation_imports
import 'package:analyzer/src/dart/analysis/file_byte_store.dart';
import 'package:path/path.dart' as p;

/// An `AnalysisContextsFactory` (`package:regen/runner.dart`).
AnalysisContextCollection persistentAnalysisContexts({
  required String root,
  required ResourceProvider resourceProvider,
  required String sdkPath,
}) {
  final cache = Directory(p.join(root, '.dart_tool', 'regen', 'analyzer'))
    ..createSync(recursive: true);
  return AnalysisContextCollectionImpl(
    includedPaths: [root],
    resourceProvider: resourceProvider,
    sdkPath: sdkPath,
    byteStore: MemoryCachingByteStore(
      EvictingFileByteStore(cache.path, 256 << 20),
      64 << 20,
    ),
  );
}
