import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_terminal.dart';
import 'package:sshbox/src/ui/key_bar.dart';
import 'package:sshbox/src/ui/magic_key.dart';
import 'package:sshbox/src/ui/terminal_text_input.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:xterm2/xterm.dart';

import 'fake_drop.dart';

/// The terminal under an agent has what the main terminal page has — the
/// selection and its menu, a paste, a Ctrl+tap on a link, a drop of files, and
/// on a phone the key bar, the magic key and the soft keyboard's input —
/// because both are built on the same panes (terminal_pane.dart). Every test
/// here uses only what [AgentTerminalView] had before that, so each is red on
/// the bare xterm view it used to be.

class _Pty {
  final typed = <String>[];
  final controller = StreamController<Uint8List>();

  Future<CommandChannel> open(String command, int cols, int rows) async => (
    output: controller.stream,
    write: (Uint8List data) => typed.add(utf8.decode(data)),
    close: () {},
  );

  String get text => typed.join();
}

class _Launcher extends UrlLauncherPlatform {
  final tried = <String>[];

  @override
  LinkDelegate? get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    tried.add(url);
    return true;
  }
}

Finder _toast(String message, TuiToastType type) => find.ancestor(
  of: find.text(message),
  matching: find.byWidgetPredicate(
    (widget) => widget is TuiToastCard && widget.type == type,
  ),
);

void main() {
  late _Pty pty;
  late _Launcher launcher;
  late List<Object?> copied;
  late Directory temp;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    pty = _Pty();
    UrlLauncherPlatform.instance = launcher = _Launcher();
    copied = [];
    temp = Directory.systemTemp.createTempSync('agent_pane');
    addTearDown(() => temp.deleteSync(recursive: true));
  });

  Future<Terminal> pumpView(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final platform = tester.binding.defaultBinaryMessenger;
    platform.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add(call.arguments);
      if (call.method == 'Clipboard.getData') return {'text': 'pasted'};
      return null;
    });
    addTearDown(
      () => platform.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: SizedBox(
            height: 600,
            child: AgentTerminalView(
              name: 'ade_blur_svc_1',
              folder: '/srv/svc',
              open: pty.open,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    final terminal = tester
        .widget<TerminalView>(find.byType(TerminalView))
        .terminal;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await pty.controller.close();
    });
    return terminal;
  }

  Offset cellAt(WidgetTester tester, int column, [int row = 0]) {
    final render = tester
        .state<TerminalViewState>(find.byType(TerminalView))
        .renderTerminal;
    return render.localToGlobal(
      render.getOffset(CellOffset(column, row)) +
          render.cellSize.center(Offset.zero),
    );
  }

  Future<void> rightClick(WidgetTester tester, Offset at) async {
    await tester.tapAt(
      at,
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await tester.pumpAndSettle();
  }

  bool enabled(WidgetTester tester, String label) => tester
      .widget<PopupMenuItem<VoidCallback>>(
        find.widgetWithText(PopupMenuItem<VoidCallback>, label),
      )
      .enabled;

  final linux = TargetPlatformVariant.only(TargetPlatform.linux);

  group('on a desktop', () {
    testWidgets('a right-click opens the pane menu: Copy greyed with nothing '
        'selected, Paste, Select all', (tester) async {
      await pumpView(tester);
      await rightClick(tester, cellAt(tester, 4));

      expect(enabled(tester, 'Copy'), isFalse);
      expect(enabled(tester, 'Paste'), isTrue);
      expect(enabled(tester, 'Select all'), isTrue);
    }, variant: linux);

    testWidgets('a key with the focus parked on the route does not pull the '
        'typing into the terminal: the page\'s message box takes it', (
      tester,
    ) async {
      await pumpView(tester);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      expect(
        FocusManager.instance.primaryFocus,
        isA<FocusScopeNode>(),
        reason: 'the focus is parked on a scope',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
      await tester.pump();

      expect(
        FocusManager.instance.primaryFocus,
        isA<FocusScopeNode>(),
        reason: 'the terminal took the focus back on a key',
      );
      expect(pty.typed, isEmpty);
    }, variant: linux);

    testWidgets('a click on the terminal gives it the typing', (tester) async {
      await pumpView(tester);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();

      await tester.tapAt(cellAt(tester, 4), kind: PointerDeviceKind.mouse);
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
      await tester.pump();
      expect(pty.text, contains('h'));
    }, variant: linux);

    testWidgets('a left click opens no menu', (tester) async {
      await pumpView(tester);
      await tester.tapAt(cellAt(tester, 4), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();

      expect(find.text('Paste'), findsNothing);
      expect(find.text('Select all'), findsNothing);
    }, variant: linux);

    testWidgets('its Paste types the clipboard into the terminal, and its '
        'Select all then Copy copies what is on screen', (tester) async {
      final terminal = await pumpView(tester);
      terminal.write('hello agent');
      await tester.pump();

      await rightClick(tester, cellAt(tester, 4));
      await tester.tap(find.text('Paste'));
      await tester.pumpAndSettle();
      expect(pty.text, contains('pasted'));

      await rightClick(tester, cellAt(tester, 4));
      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      await rightClick(tester, cellAt(tester, 4));
      await tester.tap(find.text('Copy'));
      await tester.pumpAndSettle();
      expect(
        copied,
        contains(predicate<Object?>((m) => '$m'.contains('hello agent'))),
      );
    }, variant: linux);

    testWidgets('a Ctrl+tap on a link opens it, where a plain tap opens '
        'nothing', (tester) async {
      final terminal = await pumpView(tester);
      terminal.write('see https://dart.dev now');
      await tester.pump();

      // A lone tap lands once the double-tap window has run out.
      Future<void> tap() async {
        await tester.tapAt(cellAt(tester, 8));
        await tester.pump(kDoubleTapTimeout);
        await tester.pump();
      }

      await tap();
      expect(launcher.tried, isEmpty);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tap();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(launcher.tried, ['https://dart.dev']);
      // Nothing of it reached the program as typing.
      expect(pty.text, isEmpty);
    }, variant: linux);

    testWidgets('files dragged over it show the drop highlight, and a '
        'folder dropped is refused and typed nowhere', (tester) async {
      await pumpView(tester);
      final folder = Directory('${temp.path}/photos')..createSync();

      expect(find.byKey(const ValueKey('drop-highlight')), findsNothing);
      await dropOnTerminal(tester, [folder.path], land: false);
      expect(find.byKey(const ValueKey('drop-highlight')), findsOneWidget);

      await dropOnTerminal(tester, [folder.path]);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(
        _toast('A folder cannot be uploaded: photos', TuiToastType.warning),
        findsOneWidget,
      );
      expect(pty.text, isEmpty);
      await tester.pumpAndSettle();
    }, variant: linux);

    testWidgets('has no key bar and no magic key: a desktop has a keyboard', (
      tester,
    ) async {
      await pumpView(tester);

      expect(find.byType(TerminalKeyBar), findsNothing);
      expect(find.byType(MagicKey), findsNothing);
    }, variant: linux);
  });

  group('on a phone', () {
    testWidgets('the key bar sits under the terminal and its keys reach the '
        'program', (tester) async {
      await pumpView(tester);

      expect(find.byType(TerminalKeyBar), findsOneWidget);
      await tester.tap(find.text('ESC'));
      await tester.pump();

      expect(pty.typed, ['\x1b']);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('an armed CTRL folds into what is typed next, once, as on '
        'the page', (tester) async {
      final terminal = await pumpView(tester);

      terminal.textInput('c');
      expect(pty.typed, ['c']);

      await tester.tap(find.text('CTRL'));
      await tester.pump();
      terminal.textInput('c');
      expect(pty.typed, ['c', '\x03']);
      // Used up by the one key.
      terminal.textInput('c');
      expect(pty.typed, ['c', '\x03', 'c']);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));

    testWidgets('the magic key floats over it, and the soft keyboard goes '
        'through the same text input as the page\'s', (tester) async {
      await pumpView(tester);

      expect(find.byType(MagicKey), findsOneWidget);
      expect(find.byType(TerminalTextInput), findsOneWidget);
      expect(find.byTooltip('Show the keyboard'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  });
}
