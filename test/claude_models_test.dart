import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/chat/claude_chat.dart';

/// A row as Claude Code 2.1.358 lists it in its `initialize` answer.
Map<String, Object?> _row(
  String value,
  String resolved,
  String display, {
  bool effort = true,
}) => {
  'value': value,
  'resolvedModel': resolved,
  'displayName': display,
  'description': '$display · for complex work',
  if (effort) 'supportsEffort': true,
  if (effort)
    'supportedEffortLevels': ['low', 'medium', 'high', 'xhigh', 'max'],
};

final _listed = [
  _row('default', 'claude-opus-5-6', 'Default (recommended)'),
  _row('opus', 'claude-opus-5-6', 'Opus'),
  _row('fable', 'claude-fable-5-2', 'Fable'),
  _row('sonnet', 'claude-sonnet-5-6', 'Sonnet'),
  _row('haiku', 'claude-haiku-5-5', 'Haiku'),
  // Where claude was started with an older model, it lists it too.
  _row('claude-opus-4-8', 'claude-opus-4-8', 'Opus 4.8'),
];

void main() {
  test('the CLI\'s list, with the default row as a mark on its twin', () {
    final catalog = ModelCatalog.parse(_listed)!;
    expect(catalog.reported, isTrue);
    expect(catalog.models.map((m) => m.value), [
      'opus',
      'fable',
      'sonnet',
      'haiku',
      'claude-opus-4-8',
    ]);
    expect(catalog.models.map((m) => m.name), [
      'Opus 5.6',
      'Fable 5.2',
      'Sonnet 5.6',
      'Haiku 5.5',
      'Opus 4.8',
    ]);
    expect(catalog.defaultValue, 'opus');
    expect(catalog.of('default')?.value, 'opus');
    expect(catalog.of('claude-fable-5-2')?.value, 'fable');
    expect(catalog.of('sonnet')?.effortLevels, ChatEffort.levels);
    expect(catalog.of('gpt'), isNull);
    expect(catalog.of(null), isNull);
  });

  test('a default that is no other row is kept, first', () {
    final catalog = ModelCatalog.parse([
      _row('sonnet', 'claude-sonnet-5-6', 'Sonnet'),
      _row('default', 'claude-opus-5-6', 'Default (recommended)'),
    ])!;
    expect(catalog.models.map((m) => m.value), ['default', 'sonnet']);
    expect(catalog.models.first.name, 'Opus 5.6');
    expect(catalog.defaultValue, 'default');
  });

  test('a 1M window is in the name, and marks the default of its own', () {
    final catalog = ModelCatalog.parse([
      _row('default', 'claude-opus-5-6[1m]', 'Default (recommended)'),
      _row('opus', 'claude-opus-5-6', 'Opus'),
      _row('opus[1m]', 'claude-opus-5-6', 'Opus (1M context)'),
      _row('fable[1m]', 'claude-fable-5-2[1m]', 'Fable'),
      _row('custom[1m]', 'my-gateway', 'Mine, 1M'),
    ])!;
    // `claude-opus-5-6[1m]` has no twin of the same id, so it stays itself,
    // first.
    expect(catalog.models.map((m) => m.name), [
      'Opus 5.6 · 1M',
      'Opus 5.6',
      'Opus 5.6 · 1M',
      'Fable 5.2 · 1M',
      'Mine, 1M',
    ]);
    expect(catalog.defaultValue, 'default');
    final same = ModelCatalog.parse([
      _row('default', 'claude-opus-5-6', 'Default (recommended)'),
      _row('opus[1m]', 'claude-opus-5-6', 'Opus'),
      _row('opus', 'claude-opus-5-6', 'Opus'),
    ])!;
    expect(same.defaultValue, 'opus');
  });

  test('a model with no effort, and the relay\'s own field', () {
    expect(
      ModelCatalog.parse([
        _row('haiku', 'claude-haiku-5-5', 'Haiku', effort: false),
      ])!.models.single.effortLevels,
      isEmpty,
    );
    final relayed = ModelCatalog.parse([
      {
        'value': 'opus',
        'resolvedModel': 'claude-opus-5-6',
        'effortLevels': ['max', 'low', 'turbo'],
      },
      {'value': 'haiku', 'effortLevels': <String>[]},
    ])!;
    expect(relayed.models[0].effortLevels, ['low', 'max']);
    expect(relayed.models[1].effortLevels, isEmpty);
  });

  test('an older CLI lists none', () {
    for (final models in [
      null,
      'opus',
      <Object>[],
      {'value': 'opus'},
    ]) {
      expect(ModelCatalog.parse(models), isNull, reason: '$models');
    }
  });

  test('junk and over-long values are dropped or cut', () {
    final catalog = ModelCatalog.parse([
      'opus',
      {'value': 7},
      {'value': 'opus; rm -rf ~'},
      {'value': '-x'},
      {'value': 'm' * 129},
      {
        'value': 'plain',
        'resolvedModel': 'a;b',
        'displayName': 'Pl\u001b[2Jain${'x' * 100}',
      },
      {'value': 'plain'},
      for (var i = 0; i < 50; i++) {'value': 'm$i'},
    ])!;
    expect(catalog.models, hasLength(32));
    final first = catalog.models.first;
    expect(first.value, 'plain');
    expect(first.resolvedModel, isNull);
    expect(first.name, startsWith('Pl[2Jain'));
    expect(first.name, hasLength(64));
    expect(catalog.models[1].name, 'm0');
  });

  test('without a report: the four aliases, no version, no default', () {
    const fallback = ModelCatalog.fallback;
    expect(fallback.reported, isFalse);
    expect(fallback.defaultValue, isNull);
    expect(fallback.models.map((m) => m.name), [
      'Opus',
      'Fable',
      'Sonnet',
      'Haiku',
    ]);
    expect(fallback.of('default'), isNull);
    expect(fallback.of('opus')?.effortLevels, ChatEffort.levels);
  });
}
