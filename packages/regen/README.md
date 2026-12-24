# regen

Code generation for Dart 3.14 / Flutter 3.50 that runs as you type:
annotate a declaration and its generated code is in a part of the file
before you save. No build_runner, no SDK fork, and in an IDE no command to
run. It is not Dart macros (no hidden augmentation, no phases), so the
classes that write the code are called generators, as in source_gen.

A generator is a plain Dart class run on an annotated declaration. What it
returns is written into a part of the file (`<file>.g.dart` by default),
as plain declarations or, with the augmentations experiment, as
augmentations: the shape the cancelled macros feature produced. In an IDE,
generation runs in the analysis server as you type, as the cancelled macros
did, so the editor's hot reload on save already sees current code. `regen
watch` generates on save without an IDE, and the starter generates inside
the compile for release builds. regen never hot reloads by itself: like
build_runner and the cancelled macros, it leaves that to whoever runs the
app (the IDE on save, `r` in a terminal).

regen is only the engine: it ships no annotations and no generators, the
way source_gen ships no `@JsonSerializable`. With the example generators
([`regen_examples`](../regen_examples)):

```dart
import 'package:regen_examples/regen_examples.dart';
part 'models.g.dart';

@JsonCodable(fieldRename: 'snake')
@Data()
class User {
  final String firstName;
  final Role role;               // enum: found through the analyzer
  User({required this.firstName, required this.role});
}
// User.fromJson(...), toJson(), copyWith(...), ==, hashCode, toString

class Prices {
  @Memoize()
  Future<double> quote(String sku);          // completed by the generator
  Future<double> _quote(String sku) async => ...;
}
```

## Setup

regen is not on pub.dev yet; depend on it from git. With a generator
package, regen comes with it (`dart run regen` works as well):

```yaml
# pubspec.yaml
dependencies:
  regen_examples:       # a generator package: its annotations and lib/regen_generators.dart
    git: {url: https://github.com/iamv4g/regen, path: packages/regen_examples}
```

With only your own generators (an app-local `tool/regen_generators.dart`,
see [Generator packages](#generator-packages)):

```yaml
dev_dependencies:
  regen:
    git: {url: https://github.com/iamv4g/regen, path: packages/regen}
```

Until regen is on pub.dev, pub can't unify git dependencies on regen that
name different refs: a direct dependency on regen next to a generator
package that brings its own needs the same commit on both (`ref: <sha>`).
A generator package whose annotations live in another package (annotations
in `foo`, generators in `foo_regen`) is a dev dependency.

```yaml
# analysis_options.yaml
plugins:
  regen_plugin:
    git: {url: https://github.com/iamv4g/regen, path: packages/regen_plugin}
```

That is all for working in an IDE (VS Code, IntelliJ / Android Studio):
there is no command to run, not once per project and not every session.
The IDE's analysis server starts the plugin whenever the project is opened,
the way the cancelled macros ran in the analyzer. The plugin starts
regen's runner from the package itself (one process per project) and
regenerates parts **from the editor's buffer, while you type**: an edit is
in its part on disk about 20ms later. By the time you save, the part is
there, so the editor's own reload-on-save compiles both in **one** reload.
(A save in the same instant as the edit can beat the part in IntelliJ,
about 1 in 20; running with regen's compiler closes that, see
[Saved the instant it was edited](#saved-the-instant-it-was-edited).)
Nothing else reloads, so nothing can overlap with the editor's reload, and
nothing has to guess how long the editor takes. Generator diagnostics show
up in the Problems view. Details and measurements:
[IDE: the analyzer plugin](#ide-the-analyzer-plugin).

By default regen rests only on stable APIs. Generators that only add
top-level declarations (`addTopLevel`) write plain Dart and need nothing
else. Generators that add members to a type or complete a declaration (all
the example ones) write `augment` declarations, a Dart experiment: turn on
`augmentations` in pubspec.yaml (see
[Configuration](#configuration-part-names-and-experiments)), then
`enable-experiment: [augmentations]` under `analyzer:` in
analysis_options.yaml and `--enable-experiment=augmentations` for
`flutter run` / `test` / `build` (`dart run regen init` adds it to the
IDE's run settings).

Without an IDE, and for CI and release builds:

```sh
dart run regen watch      # no editor with the Dart analysis server: regenerate on save
dart run regen            # generate once: before `flutter build` / `flutter test` in CI
dart run regen generate --check   # CI with committed parts: exit 1 if one is out of date
dart run regen init       # optional: wire the starter into flutter_tools, Gradle, Xcode and the IDE
```

`init` writes `tool/regen_starter.dart`, turns on the `compiler_starter`
experiment in pubspec.yaml, enables `augmentations` in
`analysis_options.yaml` if the project uses it, and points Gradle and Xcode
at the starter (see the table below), so release builds generate by
themselves. In a Flutter project it also passes the starter (and
`--enable-experiment=augmentations`, if used) to the IDE's `flutter run`:
`dart.flutterRunAdditionalArgs` in `.vscode/settings.json` (added to what
is there; a file with comments is left alone and init prints the line to
add) and a shared run configuration `main.dart (regen)` in
`.run/regen_main.run.xml` for IntelliJ / Android Studio. `--no-ide` skips
both. The plugin doesn't need any of it.

### Without an IDE: `regen watch`

`watch` is only needed when no editor with the Dart analysis server has
the project open (an editor without Dart LSP). With VS Code, IntelliJ, or
Neovim / Zed / Helix with the Dart LSP, the plugin already writes the
parts, also for a `flutter run` in a terminal.

`watch` regenerates on save, including files whose generators looked at the
saved file. Files with generators are polled every 20ms because macOS
reports a save about 100ms late (FSEvents). Events of one save are batched
for 15ms; several files changing together (a rename across files, `dart
format .`) wait until 200ms pass with no change, and batches wait while git
holds `index.lock`. One generation runs at a time. Generated parts are
committed, or generated in CI, just as with build_runner.

`watch` doesn't hot reload: press `r`, or let the IDE reload on save. An
IDE that reloads the instant the file is saved can be faster than `watch`
(1 of 5 such reloads ran the old class; build_runner: 3 of 3). Reload
again, or enable the plugin, which writes the part before the save.

**Inside the compiler (strict):** the starter regenerates inside every
compile, so a reload can never see stale parts:

```sh
flutter run  --frontend-server-starter-path=tool/regen_starter.dart
flutter test --frontend-server-starter-path=tool/regen_starter.dart
flutter build apk           # Gradle/Xcode read the starter path written by init
```

Measured on a Flutter form app whose schema classes are generated
(flutter-tester unless noted):

| save → the app runs the new class (median) | |
|---|---|
| build_runner watch, then reload | 524ms |
| `regen watch`, then reload | 155ms |
| the plugin, reload on save (Galaxy S8: 560–616ms) | 148–212ms |
| starter | 132–134ms |

### IDE: the analyzer plugin

The plugin ([`regen_plugin`](../regen_plugin)) is registered in
analysis_options.yaml (see Setup). For each file the analysis server
analyzes, it sends the editor's content to the project's runner (regen's
`lib/starter.dart serve`, found through `.dart_tool/package_config.json`;
nothing has to be written into the project). The runner regenerates the
file's part and the parts of files that depend on it, and the analysis
server then shows the generator diagnostics. A project is one with
pubspec.yaml whose package_config lists `regen`; one without it is looked
at again 10s later, after a `pub get` that adds it. `dart analyze` /
`flutter analyze` report the diagnostics of the last generation.

[`tests/plugin_e2e/lsp_e2e.py`](../../tests/plugin_e2e) drives `dart
language-server`, in a project without `tool/regen_starter.dart`:
- open a file: the generator error is shown after 0.7s
- edit it without saving: the part is regenerated from the buffer, and the
  error gone, after 0.4s
- undo: back after 0.1s
- changed on disk while closed in the editor (git checkout, another tool):
  the part follows after 0.14s

`tests/plugin_e2e/lsp_latency.py`: an unsaved edit is in the part on disk
20–24ms later (median of 7). The first edit after the runner starts waits
for it: about 3s, and the IDE's first analysis of the project starts it
right away, long before a first save. The plugin itself is compiled by the
analysis server the first time it is enabled (~20s, once).

**Reload-on-save with the plugin instead of `watch`:** `dart
language-server` with the plugin plus `flutter run --machine` on the form
app, no `watch`. Saves are played like Dart-Code 3.148: the file is
written, and 10ms later `app.restart {debounce: true}` is sent unless the
file has an error diagnostic.

| | flutter-tester | Galaxy S8 (Android 10) |
|---|---|---|
| edit, save 0ms later (part not yet written at save) | 0 stale of 4 | 0 stale of 4 |
| edit, save 30 / 100 / 300ms later | 0 stale of 12 | 0 stale of 12 |
| typed in 9 keystrokes 70ms apart, saved right after | 0 stale of 6 | 0 stale of 6 |
| 3 schemas edited, saved within 60ms | 0 stale of 4 | 0 stale of 4 |
| reloads per save | 1.00 | 1.00 |
| save → new code (median) | 148–212ms | 560–616ms |

**In VS Code itself** (VS Code 1.151, Dart-Code 3.148, a profile of its
own): an extension test starts the app with Dart-Code's debugger, edits the
schema in the editor and saves it with the editor's save, and Dart-Code's
reload-on-save does the rest, with default settings.

| | flutter-tester | Galaxy S8 |
|---|---|---|
| stale, 16 saves (save 0 / 100 / 300ms after the edit, typed in 70ms chunks) | 0 | 0 |
| reloads per save | 1.00 | 1.00 |
| save → new code (median) | 187–240ms | 627–692ms |

In the Problems view the generator error is there 0.8s after opening the
file, gone 20–40ms after an unsaved fix, back 20ms after undoing it.

**In IntelliJ IDEA itself** (2026.1.5, Dart 512 and Flutter 99 plugins from
the Marketplace, a profile of its own): an IDE startup script starts the
app with the Flutter plugin's debugger, edits the schema in the editor and
saves with `SaveAll` (Cmd+S). IntelliJ doesn't offer flutter-tester, so
only the phone was measured: 1 stale of 32 saves (one made 0ms after the
edit, see below), one reload per save, 506–775ms save → new code.
Generator errors are among the editor's highlights 0.7–1.4s after opening
the file, gone 28–35ms after an unsaved fix, back 64–97ms after undoing it.

IntelliJ's Flutter plugin skips a reload on save while one is still
running, and when the file has a syntax error. That holds for any code,
not only parts, and the plugin's parts are written before the save, so it
doesn't make them stale.

#### Saved the instant it was edited

With the plugin alone, the part is written from the buffer, so a save
made in the same instant as the edit races it. IntelliJ reloads the moment
the file is saved, and now and then the reload compiles before the part
lands: the app runs the old class until the next save (Galaxy S8, saves
0ms after the edit: 1 stale of 20). Dart-Code waits about 10ms and asks
flutter_tools for a debounced reload, which is enough: 0 of 20 on
flutter-tester. A person typing and then pressing Cmd+S is never that fast
(typed edits: 0 stale in every run).

To close the race, let regen be the compiler for `flutter run` (the
`compiler_starter` experiment). Before every compile it regenerates the
parts of the files flutter_tools invalidated, from disk, so the compile
never sees an old part, whoever wrote it first. In the IDE, pass the
starter to `flutter run`; `dart run regen init` does both of these:

- VS Code: `"dart.flutterRunAdditionalArgs":
  ["--frontend-server-starter-path=tool/regen_starter.dart"]` in
  `.vscode/settings.json` (not `dart.flutterAdditionalArgs`, which goes to
  every flutter command, `pub get` included).
- IntelliJ / Android Studio: the run configuration's *Additional run args*:
  `--frontend-server-starter-path=tool/regen_starter.dart` (init: the
  shared configuration `main.dart (regen)` in `.run/`).

| saves 0ms after the edit | plugin alone | plugin + starter |
|---|---|---|
| IntelliJ, Galaxy S8 | 1 stale of 20 | **0 of 20** |
| VS Code, flutter-tester | 0 of 20 | 0 of 20 |
| save → new code (median) | 565ms / 269ms | 536–565ms / 234–255ms |

With nothing but what `init` wrote, IntelliJ ran `main.dart (regen)` from
`.run/` and VS Code took the setting from the workspace's
`.vscode/settings.json`. The starter logs every reload in
`.dart_tool/regen/proxy.log`.

The plugin still shows diagnostics and keeps parts current while you type;
the starter only makes sure of them at compile time.

What the plugin doesn't do: it never reloads. A change that no save
follows (a git checkout, a file written by another tool) gets its part
regenerated, but the app reloads only when you save or press reload, as
for any code without generators.

Don't enable `enhanced-parts`. It rejects `part of <name>;`, which packages
such as material_ui still use.

### How each command picks it up

| Command | Wiring | Checked on Flutter 3.50.3 |
|---|---|---|
| `flutter run`, hot reload / restart | `--frontend-server-starter-path=tool/regen_starter.dart` | yes (flutter-tester) |
| `flutter test` | same flag | yes |
| `flutter build apk/appbundle` | `frontend-server-starter-path=tool/regen_starter.dart` in `android/gradle.properties` | yes, release APK run on a phone |
| `flutter build ios` / `macos` | `FRONTEND_SERVER_STARTER_PATH=$(SRCROOT)/../tool/regen_starter.dart` in the Flutter xcconfigs | yes (`--no-codesign` for ios) |
| Dart packages, CI, web | `dart run regen` before compiling | generation yes, web not tried |

`flutter build` itself rejects `--frontend-server-starter-path` (only `run`
and `test` accept it), which is why builds go through Gradle and Xcode.

### Build hooks are not a replacement

A root-package `hook/build.dart` that runs `regen generate` looks like
wiring that comes for free. On Flutter 3.50.3, starting from a changed
source and a missing part:

| | |
|---|---|
| `flutter run` startup | fails: the first compile runs in parallel with the hooks |
| hot reload from `flutter run` in a terminal | works, +~400ms per reload (the hook process) |
| hot reload from an IDE (`flutter run --machine`) | stale: the daemon's HotRunner has no hook runner |
| `flutter test` | works |
| `flutter build` | fails: `kernel_snapshot_program` doesn't depend on `build_hooks` |

Hooks are also cached on the files they declare, so a deleted part isn't
regenerated until a source changes.

## Configuration: part names and experiments

```yaml
# pubspec.yaml
regen:
  part_extension: .regen.dart  # default .g.dart, like build_runner
  experiments:                 # all off by default
    - augmentations
    - analyzer_cache
    - compiler_starter
```

Without this section regen uses only APIs that Dart and Flutter keep
stable: the analyzer's public API, the analysis server's plugin API, and
plain Dart in the generated parts. Everything that rests on an API that
may change without notice is an experiment, off unless listed. An
experiment that is off isn't just skipped at run time: the code that uses
the unstable API is not compiled into the runner, so a Dart or Flutter
release that changes that API can't break a project that doesn't use it.

| Experiment | What it gives | What may change | When off |
|---|---|---|---|
| `augmentations` | generators that add members, interfaces or mixins to a type, or complete a declaration written without a body (every example generator) | Dart's augmentations experiment, not a shipped language feature. Enable it for the Dart tools too (Setup) | those generators report an error on their annotation; `addTopLevel` output is plain Dart and needs no flag. A generator can check `Target.augmentationsEnabled` and generate something else |
| `analyzer_cache` | analyzer summaries kept in `.dart_tool/regen/analyzer`: a new process resolves types 110–200ms sooner (335–430ms instead of 450–620ms per `generate`; the first run, which writes the cache, ~1.1s) | the analyzer's implementation classes (`package:analyzer/src/`), which change in any release. Only `lib/unstable/analyzer_cache.dart` imports them | the runner doesn't import them; the analyzer keeps its summaries in memory for the life of the process (the plugin's runner, `watch`, the starter) |
| `compiler_starter` | parts regenerated inside every compile and hot reload, with no editor (`dart run regen init`) | flutter_tools' `--frontend-server-starter-path` and the frontend_server protocol | the starter hands everything to the SDK's compiler unchanged, so the wiring `init` wrote can stay |

regen processes read the section when they start. A running one (the
plugin's runner, `watch`) picks up a change of `part_extension` or
`augmentations` at its next generation; `analyzer_cache` rebuilds the
runner the next time one starts. Unknown settings and experiments are
printed on stderr and ignored.

**Part names.** `part_extension` names the part for generators that don't
name their own. A generator package can name its own
(`Generator.partExtension`), e.g. `.kfg.dart` to keep the name a
build_runner generator used, so a project moving over keeps its `part`
directives. A library then has one part per extension its generators use,
each with its own `part` directive. The parts share the library's
namespace, so generators writing to different parts must not add top-level
declarations with the same name.

The default, `.g.dart`, is build_runner's, so code moving from
build_runner (json_serializable and other `source_gen` shared parts) keeps
its `part` directives. The two can share a project but not a library: a
library that still uses a build_runner generator writing `x.g.dart` needs
its regen generators in another part (`part_extension`, or the generator's
own).

regen only rewrites or deletes files that start with its
`// GENERATED BY regen` line. A part with the same name written by
another generator (build_runner's `.g.dart`) is left alone; if regen has
something to write there, it reports "`x.g.dart` was not written by regen;
delete it so regen can write it."

## Writing generators

```dart
import 'package:regen/regen.dart';

class ToMapGenerator extends TypeGenerator {
  const ToMapGenerator();
  @override String get annotation => 'ToMap';
  @override String? get annotationLibrary => 'package:my_annotations/my_annotations.dart';

  @override
  Future<void> buildType(TypeTarget t, TypeBuilder out) async {
    await t.resolve();                       // only if types are needed
    final entries = [
      for (final f in t.fields)
        if (f.type.isEnum) "'${f.name}': ${f.name}.name"
        else "'${f.name}': ${f.name}",
    ];
    out.add('Map<String, Object?> toMap() => {${entries.join(', ')}};');
  }
}
```

The [example generators](../regen_examples/lib/src) are complete ones,
written against this API only.

- `TypeGenerator` works on classes, enums, mixins, extension types and
  named extensions. It can call `add` (members), `addInterface`,
  `addMixin` and `addTopLevel`.
- `MemberGenerator` works on:
  - methods, getters, setters, fields and constructors of a type
  - enum values
  - top-level functions, getters, setters and variables
  - typedefs
  - the library (`@M() library;`)

  It can call `complete(body)` for a declaration written without a body,
  and `addToOwner` / `addTopLevel`. A constructor to complete is written
  `external A.named(int x);`. Its completion may add initializers and a
  body: `: x = x * 10 { ... }`.

  These are the declaration kinds the Dart team's macro executor tests
  apply their SimpleMacro to (`test/declaration_kinds_test.dart`).
- `TypeInfo.display` gives an implicit type's inferred type (`final x =
  'a'` is `String`) once the target is resolved.
- The syntax is available right away: fields, constructors, members,
  annotations, parameters, the header.
- `await target.resolve()` attaches analyzer types and elements:
  - `TypeInfo.resolved`, `declaration`, `isEnum`
  - `hasConstructorOrStatic`, `hasMethod`, `hasAnnotation`
  - `Target.element`

  It uses the analyzer's element model, which doesn't analyze function
  bodies, kept warm across compiles. Libraries a generator looks at become
  dependencies: when one changes, the files that depend on it are
  regenerated.
- `out.error/warning/info(message, at: node)` print in compiler format, so
  IDEs and flutter_tools turn them into links. They also go to
  `.dart_tool/regen/diagnostics.json`.
- `out.requireImport(uri)` reports an error until the file imports what the
  generated code uses, because a part can't import.
- `out.ignoreForFile(code)` adds a diagnostic code to the part's
  `ignore_for_file` line, e.g. `unused_element` for shared helpers. Lints
  are always ignored.
- The analyzer AST and element APIs are re-exported. A generator that only
  emits new top-level declarations (`addTopLevel`) produces plain Dart that
  needs no experiment flag; a build_runner generator built on the analyzer
  can be run that way.
- An annotation is found by its name as written: the last identifier of
  `@JsonCodable()` or `@j.JsonCodable()`. Files that mention no annotation
  name are not parsed.
- With `annotationLibrary` set, an annotation of the same name from another
  library is ignored. A direct import of that library is accepted without
  analysis; anything else is resolved to check.
- An exception thrown by a generator becomes a diagnostic. Other generators
  still run.
- `Generator.partExtension` (e.g. `'.kfg.dart'`) sends the generator's
  output to a part of its own instead of the project's (`.g.dart`).
- Adding members, interfaces or mixins (`TypeBuilder`), completing a
  declaration and `addToOwner` need the `augmentations` experiment; without
  it they report an error. `addTopLevel` always works.
  `Target.augmentationsEnabled` tells which applies.

### Generator packages

A package makes its generators available with a `lib/regen_generators.dart`:

```dart
const List<Generator> generators = [ToMapGenerator()];
```

Add the package to `pubspec.yaml` and nothing else. regen finds every
`lib/regen_generators.dart` through the project's package_config, plus an
app-local `tool/regen_generators.dart`. It compiles them into one runner in
`.dart_tool/regen/` and recompiles it when a generator package changes.

Only the generators import regen. An annotation is a plain Dart class, and
`annotationLibrary` names the library that declares it: a package of your
own, or an existing one whose annotations your generators read. A library
that wants regen has two layouts:

- **One package** (like [regen_examples](../regen_examples)): the
  annotations in a library that imports nothing, the generators next to
  it, and `regen` as a dependency. Apps add one dependency. regen and the
  analyzer are then among the app's dependencies, though app code only
  imports the annotations, so none of it is compiled into the app.
- **Two packages**, like `json_annotation` and `json_serializable`:
  `foo_annotations` with no dependencies, and `foo_regen` with the
  generators, depending on `regen` and `foo_annotations`. Apps put
  `foo_annotations` in `dependencies` and `foo_regen` in
  `dev_dependencies`. `dart run regen` still finds regen through
  `foo_regen`, and the app's runtime dependencies are only
  `foo_annotations`.

## How it runs

```
flutter_tools ──stdin/stdout──▶ dart tool/regen_starter.dart
                                   │ finds generator packages, checks the runner stamp
                                   ▼
                     runner (AOT snapshot, or JIT kernel while the AOT
                     build runs in the background)
                         │ generates all parts, then before every
                         │ `recompile` regenerates the invalidated files
                         │ (and their dependents) and adds changed parts
                         ▼
                     SDK frontend_server (the real compiler)
```

- The first run compiles the runner to kernel (~2.5s). Then it builds an
  AOT snapshot in a detached background process (~15s, once per change of
  generators or SDK). Later runs use the snapshot: generating 500 classes
  takes ~10ms. `REGEN_JIT=1` forces the kernel runner.
- The compiler starts before the initial generation, so the two overlap.
- The proxy exits with the compiler and on SIGTERM/SIGINT. The AOT runner
  also exits if the starter that launched it disappears.
- A generated part is rewritten only when its text changed.
- Logs go to `.dart_tool/regen/proxy.log`.

## Performance

Apple Silicon, Dart 3.14.3 / Flutter 3.50.3, with the example
`@JsonCodable`. The 3.6.2 numbers are the Dart team's `@JsonCodable` macro
(`package:json`) on the last SDK that shipped macros, measured in the same
session.

Hot reload step 1 (frontend_server `recompile`, 500 classes, median of 5):

| Edit | plain 3.14 (no codegen) | **regen** | build_runner + json_serializable 3.14 | macros 3.6.2 |
|---|---|---|---|---|
| Rename a field of 1 class | 37ms | **114ms** (generators 8-11ms) | 867ms | 1611ms |
| Change a function body in the models file | 36ms | **111ms** | 125ms* | 1597ms |
| Change another file | 1ms | **1ms** | 1ms | 1ms |

\* without waiting for build_runner. Most of regen's time is the CFE
compiling the 260KB generated part.

CLI, one file of N `@JsonCodable` classes (median of 5):

| N | regen generate (CLI) | regen generate + `dart compile kernel` | macros 3.6.2 `compile kernel` | regen edit + regenerate + `dart analyze` | macros 3.6.2 edit + `dart analyze` |
|---|---|---|---|---|---|
| 50 | 321ms | 667ms | 799ms | 969ms | 791ms |
| 200 | 327ms | 695ms | 1186ms | 970ms | 1259ms |
| 500 | 332ms | 742ms | 2025ms | 993ms | 2093ms |

Most of the CLI generate time is process startup (`dart run` plus the
starter). The generation itself takes 10ms for 500 classes.

## Limitations

- Generators that write `augment` need the augmentations experiment, in
  regen and for Dart (`--enable-experiment=augmentations`, Dart 3.14). It
  is not shipped as a stable language feature yet.
- The analyzer plugin rests on `analysis_server_plugin` 0.3, the analysis
  server's supported plugin API but not at 1.0 yet; it is opt-in by
  registering it in analysis_options.yaml. The generator API exposes the
  analyzer's public AST and element model, so generator packages follow
  the analyzer's major versions (14 now).
- CFE 3.14 ignores default values of an introductory declaration that an
  augmentation completes. The analyzer reports the repeated default.
  Generated parts therefore repeat defaults and ignore
  `default_value_already_specified_in_augmentation_chain`.
- The plugin: a pub workspace (package_config at the workspace root) is
  not found yet.
- Analysis rules are synchronous, so the plugin shows a new content's
  generator diagnostics on the analysis that follows the regenerated part.
  If an edit changes only the diagnostics and not the generated code, they
  update on the next edit.
- AOT runner: not on Windows (uses `sh`), where the kernel runner is used.
- Generator authors work on analyzer 14 AST and element types, not the old
  `package:macros` API.
- There are no separate types / declarations / definitions phases. A
  generator sees the source as written plus resolved elements, but not what
  other generators add in the same run. So one generator can't introspect
  members that another generator generates.
- Annotations are matched by name before anything is resolved, so one
  written through a constant is not seen: after
  `const json = JsonCodable();`, `@json` applies no generator. Write
  `@JsonCodable()` (or with an import prefix).
- Completing an `external` declaration makes the analyzer report
  `declaration_already_complete`. The CFE accepts it, and generated parts
  ignore it.
- The plugin was checked in VS Code and IntelliJ IDEA themselves (both
  with a Galaxy S8, VS Code also on flutter-tester). Android Studio was
  not tried; it uses the same Dart and Flutter plugins as IntelliJ.
- **A flutter_tools hazard on a device, not caused by regen:** two
  overlapping hot reloads can hang flutter_tools' HTTP DevFS writer on an
  Android phone. When the IDE's reload is the one that hangs, the daemon's
  queue blocks every later IDE reload until the app is restarted. Anything
  that reloads through the VM service next to an IDE can trigger it, e.g.
  the Dart MCP server's `hot_reload` tool.

## Tests

`dart test` runs fixtures through the engine, with the example generators.
It analyzes the output and runs it on the VM. Covered:
- round trips
- dependency regeneration
- diagnostics with locations
- annotation origin
- Memoize and EnumHelpers
- every declaration kind of the Dart team's macro executor tests
- generator exceptions
- `generate --check`, and a library saved again during its own run
- the `regen:` settings; part extensions (the project's, a generator's own,
  a part another generator wrote); generators with augmentations off; the
  analyzer cache only with its experiment
- `watch` batching: bursts, saves during a generation, git's index lock,
  the 1s cap, a generation that throws
- `init`: the IDE run settings it writes
