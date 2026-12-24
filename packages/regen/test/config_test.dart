import 'package:regen/src/config.dart';
import 'package:test/test.dart';

void main() {
  RegenConfig parse(String section) => RegenConfig.parse(
    'name: app\nenvironment:\n  sdk: ^3.14.0\n$section'
    'dependencies:\n  regen: ^0.0.1\n',
  );

  test('no section: defaults, every experiment off', () {
    final c = parse('');
    expect(c.partExtension, '.g.dart');
    expect(c.experiments, isEmpty);
    expect(c.problems, isEmpty);
  });

  test('block list, quotes, comments', () {
    final c = parse('''
regen:
  # the parts build_runner used to write
  part_extension: '.regen.dart'   # quoted
  experiments:
    - augmentations
    - "analyzer_cache"

''');
    expect(c.partExtension, '.regen.dart');
    expect(c.experiments, {Experiment.augmentations, Experiment.analyzerCache});
    expect(c.problems, isEmpty);
  });

  test('flow list, and a list at the same indentation as its key', () {
    expect(
      parse('regen:\n  experiments: [compiler_starter, augmentations]\n')
          .experiments,
      {Experiment.compilerStarter, Experiment.augmentations},
    );
    expect(parse('regen:\n  experiments:\n  - analyzer_cache\n').experiments, {
      Experiment.analyzerCache,
    });
  });

  test('mistakes are reported and keep the defaults', () {
    final c = parse('''
regen:
  part_extension: g.dart
  experiments: [augmentation]
  partExtension: .x.dart
''');
    expect(c.partExtension, '.g.dart');
    expect(c.experiments, isEmpty);
    expect(c.problems, hasLength(3));
    expect(c.problems[0], contains('`g.dart` is not a part extension'));
    expect(c.problems[1], contains('unknown experiment `augmentation`'));
    expect(c.problems[2], contains('unknown setting `partExtension`'));
    expect(parse('regen: {part_extension: .g.dart}\n').problems, hasLength(1));
  });

  test('part extensions', () {
    for (final ok in [
      '.g.dart',
      '.macro.dart',
      '.schema.g.dart',
      '.kfg.dart',
    ]) {
      expect(RegenConfig.checkPartExtension(ok), isNull, reason: ok);
    }
    for (final bad in [
      '.dart',
      'g.dart',
      '.g',
      '.g dart',
      '..dart',
      '.g.dart/',
    ]) {
      expect(RegenConfig.checkPartExtension(bad), isNotNull, reason: bad);
    }
  });
}
