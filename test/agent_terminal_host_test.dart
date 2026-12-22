import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/session/session_manager.dart' show SharedFile;
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_terminal.dart';
import 'package:sshbox/src/ui/terminal_pane_host.dart' show HostUpload;
import 'package:sshbox/src/ui/tui.dart';
import 'package:xterm2/xterm.dart';

import 'fake_drop.dart';
import 'fake_file_picker.dart';

/// What the terminal under an agent does with the host it is given: a file
/// sent up, a web address or a path opened, and the typing left to a text
/// field that has it. The host's side is the callbacks of [AgentTerminalView].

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

final class _Picked extends PlatformFile {
  _Picked(this.file);

  final File file;

  @override
  String get name => file.uri.pathSegments.last;

  @override
  Uri get uri => file.uri;

  @override
  get xFile => throw UnimplementedError();

  @override
  int? lengthSync() => file.lengthSync();

  @override
  Future<int> length() => file.length();

  @override
  Future<Uint8List> readAsBytes() => file.readAsBytes();

  @override
  Stream<Uint8List> readAsByteStream() =>
      file.openRead().map(Uint8List.fromList);
}

Finder _toast(String message, TuiToastType type) => find.ancestor(
  of: find.text(message),
  matching: find.byWidgetPredicate(
    (widget) => widget is TuiToastCard && widget.type == type,
  ),
);

void main() {
  late _Pty pty;
  late Directory temp;
  late List<SharedFile> uploaded;
  late List<Uri> webs;
  late List<String> paths;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    pty = _Pty();
    uploaded = [];
    webs = [];
    paths = [];
    temp = Directory.systemTemp.createTempSync('agent_host');
    addTearDown(() => temp.deleteSync(recursive: true));
  });

  Future<String> upload(
    SharedFile file, {
    void Function(int sent, int total)? onProgress,
    Future<void>? cancel,
  }) async {
    uploaded.add(file);
    return '/tmp/${file.name}';
  }

  Future<Terminal> pumpView(
    WidgetTester tester, {
    HostUpload? sends,
    bool shown = true,
    Widget? above,
  }) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: jeanshTheme(TermulPalette.paper),
        home: Scaffold(
          body: Column(
            children: [
              ?above,
              SizedBox(
                height: 600,
                child: AgentTerminalView(
                  name: 'ade_blur_svc_1',
                  folder: '/srv/svc',
                  open: pty.open,
                  shown: shown,
                  upload: sends,
                  openWeb: (url) => webs.add(url),
                  openPath: (link, {longer = const []}) async =>
                      paths.add(link.target),
                ),
              ),
            ],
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

  final linux = TargetPlatformVariant.only(TargetPlatform.linux);
  final android = TargetPlatformVariant.only(TargetPlatform.android);

  group('a file', () {
    testWidgets('dropped on it goes up to the host, and its path is typed at '
        'the prompt', (tester) async {
      await pumpView(tester, sends: upload);
      final shot = File('${temp.path}/shot.png')..writeAsBytesSync([1]);
      final log = File('${temp.path}/build.log')..writeAsBytesSync([1]);

      await dropOnTerminal(tester, [shot.path, log.path]);
      await tester.pumpAndSettle();

      expect(uploaded.map((file) => file.name), ['shot.png', 'build.log']);
      expect(pty.typed.where((t) => t.contains('/tmp/')), [
        '/tmp/shot.png ',
        '/tmp/build.log ',
      ]);
    }, variant: linux);

    testWidgets('dropped where the host takes none is refused, and nothing '
        'is typed', (tester) async {
      await pumpView(tester);
      final shot = File('${temp.path}/shot.png')..writeAsBytesSync([1]);

      await dropOnTerminal(tester, [shot.path]);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(uploaded, isEmpty);
      expect(
        _toast('Not a file on this computer: shot.png', TuiToastType.warning),
        findsOneWidget,
      );
      expect(pty.text, isEmpty);
      await tester.pumpAndSettle();
    }, variant: linux);

    testWidgets('dropped on a terminal that is not the one on show is not '
        'taken', (tester) async {
      await pumpView(tester, sends: upload, shown: false);
      final shot = File('${temp.path}/shot.png')..writeAsBytesSync([1]);

      await dropOnTerminal(tester, [shot.path]);
      await tester.pumpAndSettle();

      expect(uploaded, isEmpty);
      expect(pty.text, isEmpty);
    }, variant: linux);

    testWidgets('a picture pasted with Ctrl+V goes up as a file, and its path '
        'is typed', (tester) async {
      final picture = File('${temp.path}/Screenshot.png')
        ..writeAsBytesSync([1, 2, 3]);
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(const MethodChannel('sshbox/share'), (
        call,
      ) async {
        if (call.method != 'clipboardImage') return null;
        return {'path': picture.path, 'name': 'Screenshot.png'};
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(
          const MethodChannel('sshbox/share'),
          null,
        ),
      );
      await pumpView(tester, sends: upload);
      // The terminal has the typing once it is tapped.
      await tester.tapAt(cellAt(tester, 4));
      await tester.pump(const Duration(milliseconds: 400));

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      expect(uploaded, [(path: picture.path, name: 'Screenshot.png')]);
      expect(pty.typed, contains('/tmp/Screenshot.png '));
      await tester.pumpAndSettle();
    }, variant: android);

    testWidgets('picked with the key bar\'s upload button go up in the order '
        'picked, their paths on one line', (tester) async {
      useFakePicker().next = [
        for (final name in ['shot.png', 'build.log'])
          _Picked(File('${temp.path}/$name')..writeAsBytesSync([1])),
      ];
      await pumpView(tester, sends: upload);

      await tester.tap(find.byTooltip('Upload a file to /tmp'));
      await tester.pumpAndSettle();

      expect(uploaded.map((file) => file.name), ['shot.png', 'build.log']);
      expect(pty.typed.where((t) => t.startsWith('/tmp/')), [
        '/tmp/shot.png ',
        '/tmp/build.log ',
      ]);
    }, variant: android);

    testWidgets('has no upload button on a host that takes none', (
      tester,
    ) async {
      await pumpView(tester);

      expect(find.byTooltip('Upload a file to /tmp'), findsNothing);
      expect(find.byTooltip('Show the keyboard'), findsOneWidget);
    }, variant: android);
  });

  group('a link', () {
    Future<void> ctrlTap(WidgetTester tester, int column) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.tapAt(cellAt(tester, column));
      await tester.pump(kDoubleTapTimeout);
      await tester.pump();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    testWidgets('to the web opens through the host\'s own way, a path through '
        'its path opener, and a plain tap neither', (tester) async {
      final terminal = await pumpView(tester);
      terminal.write('see https://dart.dev and /srv/svc/notes.txt');
      await tester.pump();

      await tester.tapAt(cellAt(tester, 8));
      await tester.pump(kDoubleTapTimeout);
      await tester.pump();
      expect(webs, isEmpty);
      expect(paths, isEmpty);

      await ctrlTap(tester, 8);
      expect(webs, [Uri.parse('https://dart.dev')]);
      expect(paths, isEmpty);

      await ctrlTap(tester, 32);
      expect(paths, ['/srv/svc/notes.txt']);
      expect(webs, hasLength(1));
      // Nothing of either was typed into the program.
      expect(pty.text, isEmpty);
    }, variant: linux);
  });

  group('typing', () {
    testWidgets('stays with a text field that has it: the terminal does not '
        'take it when it comes into view', (tester) async {
      final field = FocusNode();
      addTearDown(field.dispose);
      await pumpView(
        tester,
        above: TextField(autofocus: true, focusNode: field),
      );
      await tester.pump();

      expect(field.hasFocus, isTrue);

      // A tap on the terminal is how it asks for the typing.
      await tester.tapAt(cellAt(tester, 4));
      await tester.pump(kDoubleTapTimeout);
      await tester.pump();
      expect(field.hasFocus, isFalse);
    }, variant: linux);
  });
}
