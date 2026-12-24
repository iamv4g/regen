/// Launcher used both as `dart run regen <command>` and as the frontend
/// server starter (`tool/regen_starter.dart`, written by `regen init`).
///
/// It finds the project, makes sure the compiled generator runner is current
/// (rebuilding it when generator packages change) and runs it in an isolate with
/// the same arguments. It only depends on dart: libraries so that compiling it
/// from source when flutter_tools starts it stays fast.
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'src/config.dart';
import 'src/discovery.dart';
import 'src/init.dart';

Future<void> main(List<String> args) async {
  final proxy = args.isNotEmpty && args.first.startsWith('-');
  final project = proxy ? _projectFromArgs(args) : Project.find('.');
  if (project == null) {
    stderr.writeln('regen: no pubspec.yaml found');
    exit(2);
  }
  if (!proxy && args.isNotEmpty && args.first == 'init') {
    exit(runInit(project, args.skip(1).toList()));
  }
  if (proxy &&
      !RegenConfig.load(project.root).has(Experiment.compilerStarter)) {
    stderr.writeln(
      'regen: the compiler_starter experiment is off in '
      'pubspec.yaml; compiling without running generators.',
    );
    exit(await _runCompiler(args));
  }

  final Duration took;
  final bool compiled;
  final String stamp;
  try {
    (took, compiled, stamp) = await project.ensureRunner(
      // stdout belongs to flutter_tools in proxy mode.
      log: proxy ? null : print,
    );
  } on StateError catch (e) {
    stderr.writeln(e.message);
    exit(1);
  }
  if (compiled && !proxy) {
    print('regen: generator runner ready (${took.inMilliseconds}ms)');
  }

  final useAot = Platform.environment['REGEN_JIT'] == null;
  final aot = useAot ? project.currentAot(stamp) : null;
  if (aot != null) exit(await _runAot(aot, args));
  if (useAot) project.startAotBuild(stamp);

  final exitPort = ReceivePort();
  final errorPort = ReceivePort();
  errorPort.listen((e) {
    final [message, stack] = e as List;
    stderr.writeln('regen: $message\n$stack');
    exitCode = 1;
  });
  await Isolate.spawnUri(
    Uri.file(project.runnerDill),
    args,
    null,
    onExit: exitPort.sendPort,
    onError: errorPort.sendPort,
  );
  await exitPort.first;
  errorPort.close();
  // Let a running stdin subscription in the runner not keep us alive.
  exit(exitCode);
}

/// Runs the AOT runner sharing our stdin, stdout and stderr, so nothing is
/// copied in between (in proxy mode flutter_tools talks to it directly).
Future<int> _runAot(String aot, List<String> args) async {
  final runtime =
      '${File(Platform.resolvedExecutable).parent.path}'
      '${Platform.pathSeparator}dartaotruntime';
  final process = await Process.start(
    runtime,
    [aot, ...args],
    mode: ProcessStartMode.inheritStdio,
    environment: {'REGEN_PARENT_PID': '$pid'},
  );
  for (final s in [ProcessSignal.sigterm, ProcessSignal.sigint]) {
    s.watch().listen((_) => process.kill(s));
  }
  return process.exitCode;
}

/// The SDK's frontend_server, as flutter_tools would start it without a
/// starter.
Future<int> _runCompiler(List<String> args) async {
  final sdk = File(Platform.resolvedExecutable).parent.parent.path;
  final env = Platform.environment;
  final sep = Platform.pathSeparator;
  final process = await Process.start(
    env['REGEN_DARTAOTRUNTIME'] ?? '$sdk${sep}bin${sep}dartaotruntime',
    [
      env['REGEN_FRONTEND_SERVER'] ??
          '$sdk${sep}bin${sep}snapshots${sep}frontend_server_aot.dart.snapshot',
      ...args,
    ],
    mode: ProcessStartMode.inheritStdio,
  );
  for (final s in [ProcessSignal.sigterm, ProcessSignal.sigint]) {
    s.watch().listen((_) => process.kill(s));
  }
  return process.exitCode;
}

/// In proxy mode the project is the one whose package_config flutter_tools
/// passes; Gradle and Xcode don't start the compiler in the project.
Project? _projectFromArgs(List<String> args) {
  for (var i = 0; i < args.length; i++) {
    String? packages;
    if (args[i] == '--packages' && i + 1 < args.length) packages = args[i + 1];
    if (args[i].startsWith('--packages=')) packages = args[i].substring(11);
    if (packages == null) continue;
    final path = Uri.base.resolve(packages).toFilePath();
    final dartTool = File(path).parent;
    if (dartTool.path.endsWith('.dart_tool')) {
      return Project(dartTool.parent.path);
    }
  }
  return Project.find('.');
}
