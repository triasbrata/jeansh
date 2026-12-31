// An unsigned macOS build (no MACOS_KEYCHAIN_GROUP) and what a signed one may
// have left behind: a secret moved to the signed build's keychain, which this
// build cannot reach, says so once and never loops; with nothing moved it
// says nothing. Against the job's own sshd (e2e.yml), on the real macOS app.
//
// A relaunch is the app started again in the same process: this build is one
// binary with one keychain ACL entry, and a second ad-hoc build of it is a
// program the keychain does not know, which asks and, on CI, waits for ever.
// A real relaunch into another binary is exactly what a Developer ID
// signature fixes, and cannot be driven here. So each phase is a test of its
// own, in order, on the same data (preferences, hosts and keychain), and starts
// by forgetting what a process remembers: the secrets kept for the run, the
// notices already said, the notifier and the preferences read from disk.
//
//   add               a host with a password is saved and connected: the saved
//                     password authenticates, no notice
//   relaunch          started again, it connects with the saved password, no
//                     notice
//   rollback          a host whose key is noted as moved, with no keychain
//                     item: the connect asks for the password (#1253), one
//                     notice and one toast, none on two more tries. Cancel and
//                     a password the server refuses write nothing and keep the
//                     note; the right one typed and saved clears the note
//   rollback-relaunch started again, it connects, no notice, the note gone
//   none              a host with no note and no item: no notice, no toast,
//                     the usual question for the password

import 'dart:io';

import 'package:flutter/material.dart' show Tooltip;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/main.dart' as app;
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/ui/secret_prompt.dart' show SecretPrompt;
import 'package:sshbox/src/ui/termul/tui_toast.dart' show TuiToastCard;
import 'package:xterm2/xterm.dart';

import 'login_shell.dart';
import 'shell_finders.dart';

/// The phase under way, set by main() before each test.
var _phase = '';
const _movedKey = 'sshbox.secrets.movedToDataProtectionKeychain';

final _user = Platform.environment['SSH_USER'] ?? '';
final _password = Platform.environment['SSH_PASSWORD'] ?? '';
final _port = int.tryParse(Platform.environment['SSH_PORT'] ?? '') ?? 22;

String? get _skip => !Platform.isMacOS
    ? 'the unsigned macOS build'
    : macosKeychainGroup.isNotEmpty
    ? 'this build is signed with a keychain group'
    : Platform.environment['CI'] != 'true'
    ? "needs the job's own sshd and its throwaway user"
    : null;

/// On CI a missing sshd is a failure, not a skip: a skip hid a job whose setup
/// never ran.
String? get _noSshd {
  final missing = [
    if (_user.isEmpty) 'SSH_USER',
    if (_password.isEmpty) 'SSH_PASSWORD',
    if (_port == 22) 'SSH_PORT',
  ];
  return missing.isEmpty ? null : missing.join(', ');
}

const _movedText =
    "This secret was moved to the signed build's keychain; enter it again, "
    'or install the signed build.';
const _notMovedText =
    "A saved secret could not be moved to this build's keychain. The old "
    'copy is kept and used, and moving it is tried again next run.';
const _refusedByServer = 'The server did not accept what was typed.';

Future<void> _until(
  WidgetTester tester,
  bool Function() done,
  String what, {
  Duration timeout = const Duration(seconds: 40),
}) async {
  final end = DateTime.now().add(timeout);
  while (!done()) {
    if (DateTime.now().isAfter(end)) {
      fail('Gave up waiting for $what\n${await _seen()}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
    await tester.pump();
  }
}

/// What is on screen and what the sshd said, for a failure to name.
Future<String> _seen() async {
  String words<T extends Widget>(String? Function(T) of) => find
      .byType(T)
      .evaluate()
      .map((e) => of(e.widget as T))
      .whereType<String>()
      .take(80)
      .join(' | ');
  final log = await Process.run('sudo', [
    'tail',
    '-n',
    '30',
    '/private/tmp/e2e_sshd/sshd.log',
  ]);
  return 'On screen: ${words<Text>((t) => t.data ?? t.textSpan?.toPlainText())}\n'
      'Buttons: ${words<Tooltip>((t) => t.message)}\n'
      'sshd log:\n${log.stdout}';
}

/// What the throwaway user runs now: each process's terminal and name.
Future<String> _theirs() async {
  final done = await Process.run('ps', ['-u', _user, '-o', 'tty=,comm=']);
  return '${done.stdout}';
}

Finder _toast(String text) => find.descendant(
  of: find.byType(TuiToastCard),
  matching: find.textContaining(text, findRichText: true),
);

Future<List<String>> _noted() async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  return prefs.getStringList(_movedKey) ?? const [];
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  for (final phase in [
    'add',
    'relaunch',
    'rollback',
    'rollback-relaunch',
    'none',
  ]) {
    testWidgets(
      'a secret moved away, on an unsigned build ($phase)',
      skip: _skip != null,
      (tester) async {
        _phase = phase;
        await _body(tester);
      },
    );
  }
}

Future<void> _body(WidgetTester tester) async {
  {
    {
      // A relaunch forgets what a process remembers.
      KeystoreSecretStore().forgetKept();
      secretNotice.value = null;
      await (await SharedPreferences.getInstance()).reload();
      final missing = _noSshd;
      if (missing != null) {
        fail("the job's sshd step did not run: no $missing in the environment");
      }
      final secrets = KeystoreSecretStore();
      final hosts = HostRepository(secrets);
      final id = {
        'add': 'e2e-dev-ok',
        'relaunch': 'e2e-dev-ok',
        'rollback': 'e2e-dev-moved',
        'rollback-relaunch': 'e2e-dev-moved',
        'none': 'e2e-dev-none',
      }[_phase]!;
      final label = 'e2e $id';
      final key = SecretKeys.password(id);

      // Every notice this run, counted whatever the toast does.
      final said = <String>[];
      void listen() {
        final n = secretNotice.value;
        if (n != null) said.add(n.message);
      }

      secretNotice.addListener(listen);
      addTearDown(() => secretNotice.removeListener(listen));

      Future<void> seedHost() => hosts.upsert(
        HostProfile(
          id: id,
          label: label,
          host: '127.0.0.1',
          port: _port,
          username: _user,
        ),
      );

      // What the phase needs before the app starts.
      switch (_phase) {
        case 'add':
          await secrets
              .write(key, _password)
              .timeout(
                const Duration(seconds: 30),
                onTimeout: () => fail('the keychain never took the password'),
              );
          await seedHost();
        case 'rollback':
          // As a signed build leaves it: the note, and no keychain item (never
          // touched here: a read would be kept, and the app would not ask).
          final prefs = await SharedPreferences.getInstance();
          await prefs.setStringList(_movedKey, [key]);
          await seedHost();
          // The write above must not have taken the note: seeded after it.
          expect(await _noted(), [key]);
        case 'none':
          await seedHost();
          expect(await _noted(), isNot(contains(key)));
        default:
          break;
      }
      said.clear();

      await app.main();
      await _until(
        tester,
        () => firstRunShown || shellShown,
        'Home, or the first-run screens',
      );
      await passFirstRun(tester);
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      final card = find.ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate((w) {
          final t = '${w.runtimeType}';
          return t == 'Card' || t == 'HomeRow';
        }),
      );
      final trust = find.byWidgetPredicate(
        (w) => w is Text && w.data == 'Trust & connect',
      );
      final reconnect = find.byWidgetPredicate(
        (w) => w is Tooltip && w.message == 'Reconnect',
      );

      // A connect that gets as far as a shell on the host.
      Future<void> connected() async {
        await tester.tap(card.first);
        await _until(
          tester,
          () =>
              trust.evaluate().isNotEmpty ||
              find.byType(TerminalView).evaluate().isNotEmpty,
          'the host key prompt, or the terminal',
        );
        if (trust.evaluate().isNotEmpty) await tester.tap(trust.first);
        await _until(
          tester,
          () => find.byType(TerminalView).evaluate().isNotEmpty,
          'the terminal',
        );
        // A tab brought back from the run before is there, unconnected, with
        // Reconnect on it: the card tap may have left it so.
        var theirs = await _theirs();
        for (var i = 0; i < 300 && !hasLoginShell(theirs); i++) {
          if (i == 25 && reconnect.evaluate().isNotEmpty) {
            debugPrint('The restored tab offered Reconnect: tapping it');
            await tester.tap(reconnect.first);
          }
          await Future<void>.delayed(const Duration(milliseconds: 200));
          await tester.pump();
          theirs = await _theirs();
        }
        // Decided and reported from one reading, and said in the failure
        // itself: see integration_test/login_shell.dart (#1063).
        if (!hasLoginShell(theirs)) {
          fail(
            'no login shell on the host within 60 s.\n'
            'Their processes (terminal, name):\n$theirs'
            '${await _seen()}',
          );
        }
        expect(
          find.byType(SecretPrompt).evaluate(),
          isEmpty,
          reason: 'the saved password was used',
        );
      }

      // The question a connect asks for a password that is not saved (#1253).
      Finder inPrompt(Finder what) =>
          find.descendant(of: find.byType(SecretPrompt), matching: what);

      Future<void> asked() async {
        await _until(
          tester,
          () =>
              inPrompt(find.text('Password for $label')).evaluate().isNotEmpty,
          'the question for the password',
        );
        await tester.pump(const Duration(milliseconds: 600));
        expect(
          find.byType(TerminalView).evaluate(),
          isEmpty,
          reason: 'no tab opened without a password',
        );
      }

      Future<void> answer(String password) async {
        await tester.enterText(inPrompt(find.byType(EditableText)), password);
        await tester.pump();
        await tester.tap(inPrompt(find.text('Connect')));
        await tester.pump(const Duration(milliseconds: 300));
      }

      // Asked of the keychain itself, by a store that has read nothing: the
      // app's own remembers that it found no item.
      Future<bool> saved() =>
          KeystoreSecretStore.forPlatform(group: '', macOS: true).has(key);

      // Waits for [done], trusting the host's key where it is asked about.
      Future<void> past(
        bool Function() done,
        String what, {
        Duration timeout = const Duration(seconds: 40),
      }) async {
        await _until(
          tester,
          () => trust.evaluate().isNotEmpty || done(),
          'the host key prompt, or $what',
          timeout: timeout,
        );
        if (trust.evaluate().isNotEmpty) await tester.tap(trust.first);
        await _until(tester, done, what, timeout: timeout);
      }

      // Cancel on the question: nothing is written where the keychain had
      // nothing to give, and the note of where the secret went stays.
      Future<void> cancel(List<String> noted) async {
        await tester.tap(inPrompt(find.text('Cancel')));
        await _until(
          tester,
          () => find.byType(SecretPrompt).evaluate().isEmpty,
          'the question to close',
        );
        await tester.pump(const Duration(milliseconds: 500));
        expect(await saved(), isFalse, reason: 'Cancel wrote nothing');
        expect(await _noted(), noted, reason: 'the note stays until a save');
      }

      // A connect that asks for the missing password, and is left.
      Future<void> left(List<String> noted) async {
        await tester.tap(card.first);
        await asked();
        await cancel(noted);
      }

      switch (_phase) {
        case 'add':
        case 'relaunch':
          await connected();
          expect(said, isEmpty, reason: 'nothing to say about a saved secret');
          expect(_toast(_movedText).evaluate(), isEmpty);
          expect(_toast(_notMovedText).evaluate(), isEmpty);
          debugPrint('STEP PASS ($_phase): authenticated, no notice');
        case 'rollback':
          await tester.tap(card.first);
          await asked();
          expect(said, [_movedText], reason: 'one notice, the moved one');
          expect(_toast(_movedText), findsOneWidget);
          expect(_toast(_notMovedText).evaluate(), isEmpty);
          await cancel([key]);
          // Twice more: the connect asks again, the notice does not.
          await left([key]);
          // A password the server refuses is asked about again and not saved.
          await tester.tap(card.first);
          await asked();
          await answer('not-$_password');
          await past(
            () =>
                inPrompt(find.textContaining(_refusedByServer))
                    .evaluate()
                    .isNotEmpty,
            'the question again, after a refused password',
            // macOS's sshd takes its whole LoginGraceTime, two minutes, to
            // drop a sign-in with a wrong password.
            timeout: const Duration(minutes: 3),
          );
          await tester.pump(const Duration(milliseconds: 600));
          await cancel([key]);
          expect(said, [_movedText], reason: 'no second notice');
          expect(_toast(_movedText).evaluate().length, lessThanOrEqualTo(1));
          // The password entered again and saved.
          await tester.tap(card.first);
          await asked();
          await answer(_password);
          await past(
            () => find.byType(TerminalView).evaluate().isNotEmpty,
            'the terminal, with the password typed',
          );
          // Saved once the connect has worked, which the terminal can be
          // ahead of.
          var noted = await _noted();
          for (var i = 0; i < 100 && noted.isNotEmpty; i++) {
            await tester.pump(const Duration(milliseconds: 100));
            noted = await _noted();
          }
          expect(
            noted,
            isNot(contains(key)),
            reason: 'saving a password drops the note',
          );
          expect(await saved(), isTrue, reason: 'the password, saved');
          debugPrint('STEP PASS (rollback): one notice, none on two tries');
        case 'rollback-relaunch':
          expect(await _noted(), isNot(contains(key)), reason: 'note gone');
          await connected();
          expect(said, isEmpty, reason: 'no notice once entered again');
          expect(_toast(_movedText).evaluate(), isEmpty);
          debugPrint('STEP PASS (rollback-relaunch): connected, no notice');
        case 'none':
          await left(const []);
          await left(const []);
          expect(said, isEmpty, reason: 'no note and no item: nothing said');
          expect(_toast(_movedText).evaluate(), isEmpty);
          expect(_toast(_notMovedText).evaluate(), isEmpty);
          expect(reconnect.evaluate(), isEmpty);
          debugPrint('STEP PASS (none): the usual question for the password');
      }
      // Tabs closed, so the next launch starts from Home with no session.
      final close = byWidgetOutsideSidebar(
        (w) => w is Tooltip && (w.message ?? '').startsWith('Close '),
      );
      for (var i = 0; i < 20 && close.evaluate().isNotEmpty; i++) {
        await tester.tap(close.first);
        await tester.pump(const Duration(milliseconds: 300));
      }
    }
  }
}
