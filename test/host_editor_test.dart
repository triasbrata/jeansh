import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/models/profile.dart';
import 'package:sshbox/src/net/wol.dart';
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'tui_finders.dart';

const _box = HostProfile(
  id: 'box',
  label: 'box',
  host: '10.0.0.5',
  username: 'me',
);

/// What the editor was closed with, and what it saved.
class _Rig {
  final secrets = InMemorySecretStore();
  late final repository = HostRepository(secrets);
  final saves = <HostProfile>[];
  HostProfile? result;
  bool closed = false;

  Future<HostProfile> get only async => (await repository.load()).single;
}

/// Opens the editor from a button, as the app does, on a phone when [narrow].
Future<_Rig> _open(
  WidgetTester tester, {
  bool narrow = false,
  HostProfile? existing,
  bool connects = false,
  Future<bool> Function()? onDelete,
  WakeHooks wake = const WakeHooks(),
  Map<String, String> secrets = const {},
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.physicalSize = narrow
      ? const Size(412, 915)
      : const Size(1000, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final rig = _Rig();
  if (existing != null) await rig.repository.upsert(existing);
  for (final MapEntry(:key, :value) in secrets.entries) {
    await rig.secrets.write(key, value);
  }
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              rig.result = await showHostEditor(
                context,
                HostEditPage(
                  repository: rig.repository,
                  secrets: rig.secrets,
                  existing: existing,
                  connects: connects,
                  onDelete: onDelete,
                  onSaved: rig.saves.add,
                  wake: wake,
                ),
              );
              rig.closed = true;
            },
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return rig;
}

Future<void> _tap(WidgetTester tester, Finder found) async {
  await tester.ensureVisible(found);
  await tester.pumpAndSettle();
  await tester.tap(found);
  await tester.pumpAndSettle();
}

Future<void> _press(WidgetTester tester, String label) =>
    _tap(tester, find.bySemanticsLabel(label));

/// A toast is up a couple of frames and its slide-in later, and settling
/// would wait it out.
Future<void> _toast(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

String _text(WidgetTester tester, String field) =>
    tester.widget<TextField>(findTuiField(field)).controller!.text;

Finder _keySelector() => find.bySemanticsLabel(RegExp('^Key: '));

void main() {
  testWidgets('a wide window has a dialog with the parts as tabs', (
    tester,
  ) async {
    await _open(tester);

    expect(find.byType(Dialog), findsOneWidget);
    for (final tab in [
      'General',
      'Sign-in',
      'Connection',
      'Session',
      'Wake-on-LAN',
    ]) {
      expect(find.bySemanticsLabel('$tab tab'), findsOneWidget);
    }
    expect(find.text('Host options'), findsNothing);
    // General's fields alone: the others are not on show.
    expect(findTuiField('Host'), findsOneWidget);
    expect(findTuiField('Username'), findsNothing);
    await openHostTab(tester, 'Connection');
    expect(findTuiField('Username'), findsOneWidget);
    expect(findTuiField('Host'), findsNothing);
  });

  testWidgets('a phone has a sheet: Host options, then a page of its own, and '
      'back goes up a level before it closes', (tester) async {
    final rig = await _open(tester, narrow: true, existing: _box);

    expect(find.byType(Dialog), findsNothing);
    expect(find.bySemanticsLabel('General tab'), findsNothing);
    expect(find.text('Edit host · box'), findsOneWidget);
    await _tap(tester, find.text('Host options'));
    // What each page holds, said on its row.
    expect(find.text('Port 22 · no jump host · Tailscale off'), findsOneWidget);
    expect(find.text('tmux off · Agent mode off'), findsOneWidget);
    expect(find.text('Auto discovery'), findsOneWidget);
    await _tap(tester, find.text('Connection'));
    expect(find.text('Connection'), findsOneWidget);
    expect(findTuiField('Port'), findsOneWidget);
    await _press(tester, 'Back');
    await _tap(tester, find.text('Session'));

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('tmux off · Agent mode off'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Edit host · box'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(rig.closed, isTrue);
    expect(rig.result, isNull);
  });

  testWidgets('a pasted ssh line fills the host, user and port; typed, it '
      'waits for the field to be left', (tester) async {
    await _open(tester);

    await tester.enterText(findTuiField('Host'), 'ssh -p 2222 dev@10.0.0.12');
    await tester.pump();
    expect(_text(tester, 'Host'), '10.0.0.12');
    await openHostTab(tester, 'Connection');
    expect(_text(tester, 'Username'), 'dev');
    expect(_text(tester, 'Port'), '2222');
    await openHostTab(tester, 'General');

    // A letter at a time: left as typed until focus goes.
    await tester.enterText(findTuiField('Host'), '');
    var typed = '';
    for (final letter in 'me@nas'.split('')) {
      typed += letter;
      await tester.enterText(findTuiField('Host'), typed);
    }
    expect(_text(tester, 'Host'), 'me@nas');
    await openHostTab(tester, 'Connection');
    expect(_text(tester, 'Username'), 'me');
    await openHostTab(tester, 'General');
    expect(_text(tester, 'Host'), 'nas');
  });

  TuiSwitch agentSwitch(WidgetTester tester) =>
      tester.widget<TuiSwitch>(findTuiSwitch('Agent mode'));

  for (final off in [false, true]) {
    testWidgets('a new host has Agent mode ticked, and saves '
        '${off ? 'off once turned off' : 'on'}', (tester) async {
      final rig = await _open(tester);
      await openHostTab(tester, 'Session');
      expect(agentSwitch(tester).value, isTrue);
      if (off) {
        await _tap(tester, findTuiSwitchTrack('Agent mode'));
        expect(agentSwitch(tester).value, isFalse);
      }
      await openHostTab(tester, 'General');
      await tester.enterText(findTuiField('Host'), 'me@nas');
      await _press(tester, 'Save host');

      expect((await rig.only).agentMode, !off);
    });
  }

  testWidgets('a new host on a phone says Agent mode on', (tester) async {
    await _open(tester, narrow: true);
    await _tap(tester, find.text('Host options'));
    expect(find.text('tmux off · Agent mode on'), findsOneWidget);
  });

  testWidgets('a saved host with Agent mode off shows it off, and a save '
      'keeps it off', (tester) async {
    final rig = await _open(tester, existing: _box);
    await openHostTab(tester, 'Session');
    expect(agentSwitch(tester).value, isFalse);
    await _press(tester, 'Save');

    expect((await rig.only).agentMode, isFalse);
  });

  testWidgets('a save with a field missing shows the tab that has it', (
    tester,
  ) async {
    final rig = await _open(tester);
    await tester.enterText(findTuiField('Host'), 'nas');
    await _press(tester, 'Save host');

    expect(find.text('A username is required'), findsOneWidget);
    expect(findTuiField('Username'), findsOneWidget);
    expect(rig.closed, isFalse);
    expect(await rig.repository.load(), isEmpty);
  });

  testWidgets('a new host is Dev and purple unless picked otherwise', (
    tester,
  ) async {
    final rig = await _open(tester);
    await tester.enterText(findTuiField('Host'), 'me@nas');
    await _press(tester, 'Save host');

    final saved = await rig.only;
    expect(
      (saved.environment, saved.spaceColour),
      (HostEnvironment.dev, ProfileColour.purple),
    );
    expect(rig.result?.id, saved.id);
  });

  testWidgets('the environment and the colour picked are saved', (
    tester,
  ) async {
    final rig = await _open(tester);
    await tester.enterText(findTuiField('Host'), 'me@nas');
    await tester.tap(find.byType(TuiDropdown<HostEnvironment>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Production').last);
    await tester.pumpAndSettle();
    await _press(tester, 'Green');
    await _press(tester, 'Save host');

    final saved = await rig.only;
    expect(
      (saved.environment, saved.spaceColour),
      (HostEnvironment.production, ProfileColour.green),
    );
  });

  testWidgets('a phone picks the environment from buttons, and the one picked '
      'tapped again is none', (tester) async {
    final rig = await _open(tester, narrow: true);
    await tester.enterText(findTuiField('Host'), 'me@nas');
    await _tap(tester, findTuiButton('Staging'));
    await _tap(tester, findTuiButton('Staging'));
    await _press(tester, 'Save host');

    expect((await rig.only).environment, isNull);
  });

  testWidgets('a saved host keeps having neither, and Save says so with an '
      'Undo that puts the old host and password back', (tester) async {
    final password = SecretKeys.password('box');
    final rig = await _open(tester, existing: _box, secrets: {password: 'old'});
    await tester.enterText(findTuiField('Name'), 'renamed');
    await openHostTab(tester, 'Sign-in');
    await tester.enterText(findTuiField('Password'), 'new');
    await tester.tap(find.bySemanticsLabel('Save'));
    await _toast(tester);

    var saved = await rig.only;
    expect(
      (saved.label, saved.environment, saved.spaceColour),
      ('renamed', null, null),
    );
    expect(await rig.secrets.read(password), 'new');
    expect(find.text('Saved renamed'), findsOneWidget);
    expect(rig.saves.single.label, 'renamed');

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    saved = await rig.only;
    expect(saved.label, 'box');
    expect(await rig.secrets.read(password), 'old');
    expect(rig.saves.last.label, 'box');
  });

  testWidgets('a host being added writes its secrets and saves nothing', (
    tester,
  ) async {
    final rig = await _open(tester, connects: true);
    await tester.enterText(findTuiField('Host'), 'me@nas');
    await openHostTab(tester, 'Sign-in');
    await tester.enterText(findTuiField('Password'), 'pw');
    await _press(tester, 'Add & connect');

    expect(await rig.repository.load(), isEmpty);
    expect(await rig.secrets.read(SecretKeys.password(rig.result!.id)), 'pw');
  });

  testWidgets('Delete host closes the editor only when it went', (
    tester,
  ) async {
    var answer = false;
    final rig = await _open(
      tester,
      existing: _box,
      onDelete: () async => answer,
    );
    await _press(tester, 'Delete host…');
    expect(rig.closed, isFalse);
    answer = true;
    await _press(tester, 'Delete host…');
    expect(rig.closed, isTrue);
  });

  testWidgets('a phone has Delete host under the button', (tester) async {
    final rig = await _open(
      tester,
      narrow: true,
      existing: _box,
      onDelete: () async => true,
    );
    await _press(tester, 'Delete host…');
    expect(rig.closed, isTrue);
  });

  testWidgets('the key menu switches to a password and back to a pasted key', (
    tester,
  ) async {
    final rig = await _open(tester);
    expect(find.text('Password'), findsOneWidget);
    await _tap(tester, _keySelector());
    // Already a password: nothing to switch to.
    expect(find.text('Password instead'), findsNothing);
    await _tap(tester, find.text('Paste a key…'));
    expect(
      tester
          .widget<TextField>(findTuiField('Private key (OpenSSH or PEM)'))
          .focusNode!
          .hasFocus,
      isTrue,
    );
    await tester.enterText(
      findTuiField('Private key (OpenSSH or PEM)'),
      'not yet a key',
    );
    await tester.pumpAndSettle();
    await openHostTab(tester, 'General');
    expect(find.text('Pasted key'), findsOneWidget);
    await _tap(tester, _keySelector());
    await _tap(tester, find.text('Password instead'));
    expect(find.text('Password'), findsOneWidget);
    expect(rig.closed, isFalse);
  });

  testWidgets('a phone\'s key menu marks the key in use and reaches the '
      'generator', (tester) async {
    await _open(
      tester,
      narrow: true,
      existing: _box.copyWith(authMethod: SshAuthMethod.privateKey),
      secrets: {SecretKeys.privateKey('box'): 'encrypted'},
    );
    expect(find.text('Saved key'), findsOneWidget);
    await _tap(tester, _keySelector());
    expect(find.text('✓'), findsOneWidget);
    await _tap(tester, find.text('Generate key…'));
    expect(findTuiButton('Generate'), findsOneWidget);
    await _tap(tester, findTuiButton('Cancel').last);
    await _tap(tester, _keySelector());
    await tester.tap(find.text("Use another host's key…"));
    await _toast(tester);
    expect(find.text('No other host has a key saved'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });

  testWidgets('a phone picks how to sign in on the Sign-in page', (
    tester,
  ) async {
    await _open(tester, narrow: true);
    await _tap(tester, find.text('Host options'));
    await _tap(tester, find.text('Sign-in'));
    expect(findTuiField('Password'), findsOneWidget);
    await _tap(tester, findTuiButton('Key'));
    expect(findTuiField('Private key (OpenSSH or PEM)'), findsOneWidget);
    expect(findTuiField('Password'), findsNothing);
  });

  testWidgets('Tailscale SSH is a switch, and off goes back to what was', (
    tester,
  ) async {
    final rig = await _open(
      tester,
      existing: _box.copyWith(authMethod: SshAuthMethod.privateKey),
    );
    await openHostTab(tester, 'Connection');
    await _tap(tester, findTuiSwitchTrack('Tailscale SSH'));
    await openHostTab(tester, 'Sign-in');
    expect(findTuiField('Password'), findsNothing);
    expect(findTuiField('Private key (OpenSSH or PEM)'), findsNothing);
    await openHostTab(tester, 'General');
    expect(find.text('Tailscale SSH, no key'), findsOneWidget);
    await openHostTab(tester, 'Connection');
    await _tap(tester, findTuiSwitchTrack('Tailscale SSH'));
    await tester.tap(find.bySemanticsLabel('Save'));
    await _toast(tester);
    expect((await rig.only).authMethod, SshAuthMethod.privateKey);
  });

  testWidgets('Send magic packet waits for a MAC, then sends to it', (
    tester,
  ) async {
    final sent = <String>[];
    await _open(
      tester,
      existing: _box,
      wake: WakeHooks(
        onLan: () async => true,
        send: (mac) async => sent.add(mac),
      ),
    );
    await openHostTab(tester, 'Wake-on-LAN');
    final button = findTuiButton('Send magic packet');
    expect(tester.widget<TuiButton>(button).onPressed, isNull);
    await _tap(tester, find.text('Manual', findRichText: true));
    await tester.enterText(findTuiField('MAC address'), 'a8-bb-cc-dd-ee-f0');
    await tester.pumpAndSettle();
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await _toast(tester);

    expect(sent, ['a8:bb:cc:dd:ee:f0']);
    expect(find.textContaining('Wake packet sent to box'), findsOneWidget);
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
  });
}
