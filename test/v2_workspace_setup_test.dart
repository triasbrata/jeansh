import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_install.dart';
import 'package:sshbox/src/agent/agent_wake_hooks.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/ui/termul/termul_palette.dart';
import 'package:sshbox/src/ui/termul/termul_theme.dart';
import 'package:sshbox/src/ui/termul/tui_block.dart';
import 'package:sshbox/src/ui/termul/tui_button.dart';
import 'package:sshbox/src/ui/termul/tui_check_row.dart';
import 'package:sshbox/src/ui/termul/tui_field.dart';
import 'package:sshbox/src/ui/termul/tui_filter_chip.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/tui.dart' show jeanshTheme;
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';

import 'fake_agent_host.dart';
import 'support/dialog_frame.dart';

/// S13: the card that sets a host up for Agent mode and makes its first
/// workspace and project, with its install scripted from the card's side.

const _box = HostProfile(
  id: 'box',
  label: 'dev-box',
  host: '10.0.0.5',
  username: 'me',
  agentMode: true,
);
const _staging = HostProfile(
  id: 'staging',
  label: 'bastion-staging',
  host: '10.0.0.9',
  username: 'me',
);

/// Folders in a map: `/home/me` holds svc-auth, svc-order and a hidden one.
class _Folders implements FileBrowser {
  final listed = <String>[];

  static RemoteEntry _dir(String path) => RemoteEntry(
    name: path.split('/').last,
    path: path,
    kind: RemoteEntryKind.directory,
  );

  @override
  Future<String> resolveHome() async => '/home/me';

  @override
  Future<List<RemoteEntry>> list(String path) async {
    listed.add(path);
    return switch (path) {
      '/home/me' => [
        _dir('/home/me/edot'),
        _dir('/home/me/.cache'),
        const RemoteEntry(
          name: 'notes.txt',
          path: '/home/me/notes.txt',
          kind: RemoteEntryKind.file,
        ),
      ],
      '/home/me/edot' => [
        _dir('/home/me/edot/svc-auth'),
        _dir('/home/me/edot/svc-order'),
      ],
      _ => const [],
    };
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// What the install does when the card connects a host.
enum _Install { none, ok, fails }

class _Rig {
  _Rig({this.how = _Install.ok});

  _Install how;
  final agents = <String, FakeAgentHost>{
    'box': FakeAgentHost()..hooksInstalled = false,
    'staging': FakeAgentHost()..hooksInstalled = false,
  };
  final browser = _Folders();
  final connects = <String>[];
  final uiConnects = <String>[];
  final cleaned = <String>[];

  /// Held while "downloading", so the card can be looked at then.
  Completer<void>? hold;
  AgentInstallUi? seen;
  int attempts = 0;
  bool asked = false;
  bool installed = false;

  /// The hosts whose plain terminal was asked for.
  final terminals = <String>[];

  /// What opening a terminal does to the screen, as the app's sheet would.
  void Function()? onTerminal;

  HomeLink _link(HostProfile host) {
    final agent = agents[host.id]!;
    return HomeLink(
      run: agent.run,
      changes: ValueNotifier(0),
      isConnected: () => true,
      close: () {},
      device: 'here',
      browser: browser,
    );
  }

  late final store = HomeStore(
    openTerminal: (host) {
      terminals.add(host.id);
      onTerminal?.call();
    },
    connect: (context, host) async {
      connects.add(host.id);
      return _link(host);
    },
    connectUi: (context, host, ui) async {
      uiConnects.add(host.id);
      seen = ui;
      attempts++;
      if (how != _Install.none) {
        asked = true;
        final yes = await ui.ask(
          hostName: host.displayName,
          target: AgentTarget.linuxAmd64,
          size: 9 * 1024 * 1024,
        );
        if (!yes) return null;
        ui.step(
          AgentStep.download,
          done: 4 * 1024 * 1024,
          total: 9 * 1024 * 1024,
        );
        if (hold != null) await hold!.future;
        if (ui.cancel.cancelled) {
          cleaned.add(host.id);
          return null;
        }
        if (how == _Install.fails && attempts == 1) {
          ui.failed(
            "${host.displayName} can't download from github.com "
            '(no internet connection).',
          );
          return null;
        }
        ui.step(AgentStep.verify);
        ui.step(AgentStep.install);
        ui.step(AgentStep.start);
        installed = true;
        await agentConsent.record(host.id, '1.2.3');
      }
      return _link(host);
    },
  );
}

Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is TuiButton && w.label == label,
  description: 'button $label',
);

Finder _field(String label) => find.byWidgetPredicate(
  (w) => w is TuiField && w.label == label,
  description: 'field $label',
);

Finder _text(String text) => find.textContaining(text, findRichText: true);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

/// Opens the card for [host] over a page with one button, as the sidebar
/// does; [wide] sizes the window as a desktop or a phone.
Future<_Rig> _open(
  WidgetTester tester, {
  HostProfile host = _box,
  _Install how = _Install.ok,
  bool wide = true,
  bool onlyIfNone = false,
  Map<String, String> records = const {},
  void Function(_Rig rig)? before,
  TermulPalette? theme,
}) async {
  tester.view.physicalSize = wide
      ? const Size(1200, 1000)
      : const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  await agentConsent.load();
  for (final e in records.entries) {
    await agentConsent.record(e.key, e.value);
  }
  addTearDown(() => agentConsent.record('box', null));
  addTearDown(() => agentConsent.record('staging', null));
  final rig = _current = _Rig(how: how);
  rig.store.show('p', const [_box, _staging]);
  before?.call(rig);
  late BuildContext context;
  await tester.pumpWidget(
    MaterialApp(
      theme: theme == null ? null : jeanshTheme(theme),
      home: Scaffold(
        body: Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      ),
    ),
  );
  unawaited(
    rig.store.createWorkspaceFor(context, host, onlyIfNone: onlyIfNone),
  );
  await _settle(tester);
  return rig;
}

_Rig? _current;

/// A test whose window is taken down at its end, with the store and its
/// timer.
void _test(String name, Future<void> Function(WidgetTester tester) body) =>
    testWidgets(name, (tester) async {
      await body(tester);
      await tester.pumpWidget(const SizedBox());
      _current?.store.dispose();
      _current = null;
      await tester.pump(const Duration(seconds: 6));
    });

void main() {
  _test('a host with no agent is offered the setup, and Cancel does '
      'nothing', (tester) async {
    final rig = await _open(tester);
    expect(_text('Set up dev-box for Agent mode'), findsOneWidget);
    expect(
      _text(
        'Wren needs to install jeansh-agent once, then create your '
        'first workspace and project.',
      ),
      findsOneWidget,
    );
    await _tap(tester, _button('Cancel'));
    expect(_text('Set up dev-box'), findsNothing);
    expect(rig.connects, isEmpty);
    expect(rig.uiConnects, isEmpty);
    expect(rig.agents['box']!.files, isEmpty);
  });

  // #1339: Agent mode is on for a new host, so the card must not be a wall
  // between the user and a shell.
  for (final wide in [true, false]) {
    _test('the first card opens the plain terminal in one press, on a '
        '${wide ? 'desktop' : 'phone'}, with nothing connected or installed', (
      tester,
    ) async {
      final rig = await _open(tester, wide: wide);
      await _tap(tester, _button('Open terminal'));
      expect(_text('Set up dev-box'), findsNothing);
      expect(rig.terminals, ['box']);
      expect(rig.uiConnects, isEmpty);
      expect(rig.connects, isEmpty);
      expect(rig.installed, isFalse);
    });
  }

  _test('Open terminal on the install question answers it no, and what the '
      'terminal opens stays up', (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _button('Set up'));
    rig.onTerminal = () => unawaited(
      showDialog<void>(
        context: tester.element(find.byType(Scaffold).first),
        builder: (_) => const Text('the connect sheet'),
      ),
    );
    await _tap(tester, _button('Open terminal'));
    await _settle(tester);
    expect(rig.terminals, ['box']);
    expect(_text('Install jeansh-agent'), findsNothing);
    expect(_text('the connect sheet'), findsOneWidget);
    expect(rig.asked, isTrue);
    expect(rig.installed, isFalse);
    expect(rig.agents['box']!.files, isEmpty);
    expect(rig.agents['box']!.hooksInstalled, isFalse);
  });

  _test('a failed install offers the plain terminal', (tester) async {
    final rig = await _open(tester, how: _Install.fails);
    await _tap(tester, _button('Set up'));
    await _tap(tester, _button('Install'));
    expect(_text("Couldn't install jeansh-agent"), findsOneWidget);
    await _tap(tester, _button('Open terminal'));
    expect(_text("Couldn't install"), findsNothing);
    expect(rig.terminals, ['box']);
    expect(rig.installed, isFalse);
  });

  // #1161: the setup is the shared card on the theme's scrim.
  for (final MapEntry(key: theme, value: palette) in dialogPalettes.entries) {
    _test('the setup card, $theme: the card on the scrim; its title and '
        'buttons stay in a short window', (tester) async {
      await _open(tester, theme: palette);
      expectDialogCard(tester, palette);
      await _tap(tester, _button('Set up'));
      tester.view.physicalSize = const Size(1200, 360);
      await _settle(tester);
      await expectBodyScrolls(tester, [
        _text('Install jeansh-agent on dev-box?'),
        find.bySemanticsLabel('Install'),
        find.bySemanticsLabel('Cancel'),
      ]);
    });
  }

  _test('the other machines are chips, and one with the agent says so', (
    tester,
  ) async {
    await _open(tester, records: {'staging': '1.2.3'});
    expect(_text('Or use another machine'), findsOneWidget);
    final chip = find.byWidgetPredicate(
      (w) =>
          w is TuiFilterChip && w.label == 'bastion-staging · agent installed',
    );
    expect(chip, findsOneWidget);
    // This machine is for a desktop, not a phone.
    expect(_text('This machine'), findsNothing);
    await _tap(tester, chip);
    expect(_text('bastion-staging has no workspace yet'), findsOneWidget);
  });

  _test('a desktop also offers this machine', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await _open(tester);
      await _tap(tester, _text('This machine'));
      expect(_text('Set up This machine for Agent mode'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  _test('Set up asks what will be installed, and nothing is before '
      'Install', (tester) async {
    final rig = await _open(tester);
    await _tap(tester, _button('Set up'));
    expect(_text('Install jeansh-agent on dev-box?'), findsOneWidget);
    // The stepper is one node a step, so the word Install is the button's alone.
    expect(
      find.bySemanticsLabel('Step 1 of 3, Install, current step'),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('Install'), findsOneWidget);
    expect(
      _text(
        'A small program that keeps Claude Code agents alive on the '
        'server and stores your workspaces, search index and pictures.',
      ),
      findsOneWidget,
    );
    for (final line in [
      '~/.local/share/jeansh/ in your home folder',
      'about 9.0 MB',
      'github.com/triasbrata/sshbox/releases',
      'SHA-256 checked in the app and on the server',
      '0700 · no sudo · your account only',
      'Adds a small hook to ~/.claude/settings.json for permission requests '
          'and status. Remove it in Settings › Agents or the workspace menu.',
    ]) {
      expect(_text(line), findsOneWidget, reason: line);
    }
    expect(_text('alarm button'), findsNothing);
    expect(rig.installed, isFalse);
    expect(rig.agents['box']!.hooksInstalled, isFalse);
    await _tap(tester, _button('Cancel'));
    expect(_text('Install jeansh-agent'), findsNothing);
    expect(rig.installed, isFalse);
    expect(rig.agents['box']!.files, isEmpty);
    expect(agentConsent.installedVersion('box'), isNull);
  });

  _test('Install shows the steps, then goes to the name by itself, with '
      'the hook added after the agent started', (tester) async {
    final hold = Completer<void>();
    final rig = await _open(tester, before: (r) => r.hold = hold);
    await _tap(tester, _button('Set up'));
    await _tap(tester, _button('Install'));
    expect(_text('Installing jeansh-agent on dev-box...'), findsOneWidget);
    expect(find.byType(TuiCheckRow), findsNWidgets(4));
    expect(_text('Downloading jeansh-agent · 4.0 / 9.0 MB'), findsOneWidget);
    expect(_text('Checking SHA-256 · app and server'), findsOneWidget);
    expect(_text('Starting jeansh-agent'), findsOneWidget);
    expect(_text('Install'), findsWidgets);
    expect(rig.agents['box']!.hooksInstalled, isFalse);
    hold.complete();
    await _settle(tester);
    expect(_text('Name your workspace'), findsOneWidget);
    expect(rig.agents['box']!.hooksInstalled, isTrue);
    expect(await AgentWakeHooks.answer('box'), 'installed');
  });

  _test('when adding the wake hook after install fails, the toast names '
      'Settings › Agents and the workspace menu', (tester) async {
    shownToasts.clear();
    await _open(
      tester,
      before: (r) =>
          r.agents['box']!.hookInstallError = 'hook install: permission denied',
    );
    await _tap(tester, _button('Set up'));
    await _tap(tester, _button('Install'));
    expect(_text('Name your workspace'), findsOneWidget);
    expect(
      shownToasts,
      contains(
        'The wake hooks could not be added on dev-box. '
        'Add them in Settings › Agents or the workspace menu.',
      ),
    );
    expect(shownToasts.join('\n'), isNot(contains('alarm button')));
  });

  _test('a failed install says why, in one sentence, and Retry goes '
      'on', (tester) async {
    final rig = await _open(tester, how: _Install.fails);
    await _tap(tester, _button('Set up'));
    await _tap(tester, _button('Install'));
    expect(_text("Couldn't install jeansh-agent"), findsOneWidget);
    expect(
      _text("dev-box can't download from github.com (no internet connection)."),
      findsOneWidget,
    );
    expect(
      find.ancestor(
        of: _text('Unsupported system · disk full · ~/.local not writable'),
        matching: find.byType(TuiBlock),
      ),
      findsOneWidget,
    );
    final showDetails = _button('Show details ›');
    expect(showDetails, findsOneWidget);
    expect(
      tester.widget<TuiButton>(showDetails).variant,
      TuiButtonVariant.link,
    );
    await _tap(tester, showDetails);
    final hideDetails = _button('Hide details ‹');
    expect(hideDetails, findsOneWidget);
    expect(
      tester.widget<TuiButton>(hideDetails).variant,
      TuiButtonVariant.link,
    );
    final logText = find.byType(SelectableText);
    expect(
      find.ancestor(of: logText, matching: find.byType(TuiBlock)),
      findsOneWidget,
    );
    expect(
      tester.widget<SelectableText>(logText).style?.fontFamily,
      TermulFonts.mono,
    );
    expect(rig.agents['box']!.hooksInstalled, isFalse);
    await _tap(tester, _button('Retry'));
    await _tap(tester, _button('Install'));
    expect(_text('Name your workspace'), findsOneWidget);
  });

  _test('Cancel while it installs stops it and changes nothing', (
    tester,
  ) async {
    final hold = Completer<void>();
    final rig = await _open(tester, before: (r) => r.hold = hold);
    await _tap(tester, _button('Set up'));
    await _tap(tester, _button('Install'));
    await _tap(tester, _button('Cancel'));
    expect(rig.seen!.cancel.cancelled, isTrue);
    hold.complete();
    await _settle(tester);
    expect(_text('Installing jeansh-agent'), findsNothing);
    expect(rig.cleaned, ['box']);
    expect(rig.agents['box']!.files, isEmpty);
    expect(rig.agents['box']!.hooksInstalled, isFalse);
  });

  _test('a host that has the agent skips the install', (tester) async {
    final rig = await _open(
      tester,
      how: _Install.none,
      records: {'box': '1.2.3'},
    );
    expect(_text('dev-box has no workspace yet'), findsOneWidget);
    expect(
      _text(
        'jeansh-agent is already installed. You only need to create '
        'your first workspace and project.',
      ),
      findsOneWidget,
    );
    expect(_text('Or use another machine'), findsNothing);
    await _tap(tester, _button('Continue'));
    expect(_text('Name your workspace'), findsOneWidget);
    expect(rig.asked, isFalse, reason: 'no install question');
    expect(rig.agents['box']!.hooksInstalled, isFalse);
  });

  _test('the name starts as the host and cannot be empty', (tester) async {
    final rig = await _open(
      tester,
      how: _Install.none,
      records: {'box': '1.2.3'},
    );
    await _tap(tester, _button('Continue'));
    final name = tester.widget<TuiField>(_field('Workspace name'));
    expect(name.controller.text, 'dev-box');
    expect(
      _text(
        'A workspace groups projects and agents. Usually one per team or '
        'organisation.',
      ),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField), '  ');
    await _settle(tester);
    expect(tester.widget<TuiButton>(_button('Continue')).onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'edot');
    await _settle(tester);
    expect(tester.widget<TuiButton>(_button('Continue')).onPressed, isNotNull);
    await _tap(tester, _button('Cancel'));
    expect(rig.agents['box']!.files, isEmpty, reason: 'nothing is made yet');
  });

  _test('the project is a folder picked from the host, and Create '
      'project makes the workspace with it as the default', (tester) async {
    final rig = await _open(
      tester,
      how: _Install.none,
      records: {'box': '1.2.3'},
    );
    await _tap(tester, _button('Continue'));
    await tester.enterText(find.byType(TextField), 'edot');
    await _settle(tester);
    await _tap(tester, _button('Continue'));
    expect(_text('Create your first project'), findsOneWidget);
    expect(
      tester.widget<TuiField>(_field('Folder on the host')).controller.text,
      '/home/me',
    );
    expect(
      find.ancestor(
        of: find.byWidgetPredicate((w) => w is SidebarRow && w.label == 'edot'),
        matching: find.byType(TuiBlock),
      ),
      findsOneWidget,
    );
    expect(find.text('edot'), findsOneWidget);
    expect(find.text('.cache'), findsNothing, reason: 'hidden folders');
    expect(find.text('notes.txt'), findsNothing, reason: 'folders only');
    await _tap(tester, find.text('edot'));
    expect(
      tester.widget<TuiField>(_field('Folder on the host')).controller.text,
      '/home/me/edot',
    );
    expect(find.text('svc-auth'), findsOneWidget);
    await _tap(tester, find.text('.. up'));
    expect(
      find.ancestor(
        of: find.byWidgetPredicate((w) => w is SidebarRow && w.label == 'edot'),
        matching: find.byType(TuiBlock),
      ),
      findsOneWidget,
    );
    expect(find.text('edot'), findsOneWidget);
    await _tap(tester, find.text('edot'));
    await _tap(tester, find.text('svc-auth'));
    expect(
      tester.widget<TuiField>(_field('Project name')).controller.text,
      'svc-auth',
    );
    expect(rig.agents['box']!.files, isEmpty, reason: 'still nothing made');
    await _tap(tester, _button('Create project'));
    final made = rig.agents['box']!.files.values.single;
    expect(made['name'], 'edot');
    final project = (made['projects'] as List).single as Map;
    expect(project['name'], 'svc-auth');
    expect(project['path'], '/home/me/edot/svc-auth');
    expect(project['tabs'] ?? const [], isEmpty, reason: 'no agent yet');
    expect((rig.agents['box']!.prefs['default'] as Map)['edot'], 'svc-auth');
    expect(shownToasts, contains('Default set: edot / svc-auth'));
    expect(_text('Create your first project'), findsNothing);
    expect(rig.store.workspace?.name, 'edot');
    expect(rig.store.project?.name, 'svc-auth');
  });

  _test('with onlyIfNone a host that has a workspace shows nothing', (
    tester,
  ) async {
    final rig = await _open(
      tester,
      onlyIfNone: true,
      how: _Install.none,
      records: {'box': '1.2.3'},
      before: (r) => r.agents['box']!.files['edot'] = {
        'v': 2,
        'id': 'edot',
        'name': 'edot',
        'projects': <Object>[],
        'updated': 'u0',
        'by': 'x',
      },
    );
    expect(rig.connects, ['box']);
    expect(_text('has no workspace yet'), findsNothing);
    expect(_text('Name your workspace'), findsNothing);
  });

  _test('on a phone every step is a sheet, the main button full width '
      'with Cancel under it, and a swipe down is Cancel', (tester) async {
    final rig = await _open(tester, wide: false);
    expect(find.byType(BottomSheet), findsOneWidget);
    final up = tester.getRect(_button('Set up'));
    final cancel = tester.getRect(_button('Cancel'));
    expect(up.width, greaterThan(300));
    expect(cancel.top, greaterThan(up.bottom));
    await _tap(tester, _button('Set up'));
    expect(_text('Install jeansh-agent on dev-box?'), findsOneWidget);
    await tester.drag(
      find.text('Install jeansh-agent on dev-box?'),
      const Offset(0, 700),
    );
    await _settle(tester);
    expect(find.byType(BottomSheet), findsNothing);
    expect(rig.installed, isFalse);
    expect(rig.seen!.cancel.cancelled, isTrue);
    expect(rig.agents['box']!.files, isEmpty);
  });

  _test('on a phone a host that has the agent is "No workspace on <host>", '
      'with Continue straight to the name', (tester) async {
    await _open(
      tester,
      wide: false,
      how: _Install.none,
      records: {'box': '1.2.3'},
    );
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(_text('No workspace on dev-box'), findsOneWidget);
    expect(_text('dev-box has no workspace yet'), findsNothing);
    await _tap(tester, _button('Continue'));
    expect(_text('Name your workspace'), findsOneWidget);
    expect(find.byType(BottomSheet), findsOneWidget);
  });

  _test(
    'on a short phone with the keyboard up the sheet scrolls and its buttons '
    'can be reached',
    (tester) async {
      await _open(
        tester,
        wide: false,
        how: _Install.none,
        records: {'box': '1.2.3'},
      );
      await _tap(tester, _button('Continue'));
      expect(_text('Name your workspace'), findsOneWidget);
      // Nothing focuses the field by itself on a phone.
      expect(
        tester.widget<TuiField>(_field('Workspace name')).autofocus,
        isFalse,
      );
      tester.view.physicalSize = const Size(320, 640);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await _settle(tester);
      await _tap(tester, _button('Continue'));
      expect(_text('Create your first project'), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'no overflow');
      await tester.ensureVisible(_button('Create project'));
      expect(tester.getRect(_button('Create project')).bottom, lessThan(340));
    },
  );
}
