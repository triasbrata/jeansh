// Operates the test app from inside it, for a session that may neither post
// input nor record the screen: drive.sh writes a command file, the app does it
// and answers in another. Only app.dart, the test profile's build, starts this.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:sshbox/src/ui/settings_page.dart' show appTheme;
import 'package:xterm2/xterm.dart';

/// Takes the commands left in [folder], one file each of NUL-separated words,
/// and writes each one's answer beside it.
Future<void> serveDrive(Directory folder) async {
  await folder.create(recursive: true);
  while (true) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final waiting = [
      for (final file in folder.listSync().whereType<File>())
        if (file.path.endsWith('.cmd')) file,
    ]..sort((a, b) => a.path.compareTo(b.path));
    for (final file in waiting) {
      final words = utf8.decode(file.readAsBytesSync()).split('\x00');
      if (words.last.isEmpty) words.removeLast();
      file.deleteSync();
      String answer;
      try {
        answer = await drive(words);
      } on Object catch (error) {
        answer = 'error: $error';
      }
      final out = file.path.replaceAll(RegExp(r'cmd$'), 'out');
      File('$out.part').writeAsStringSync(answer);
      File('$out.part').renameSync(out);
    }
  }
}

/// One command:
/// ```text
///   tap <label> [right] [n]   press a text, tooltip or semantics label
///   at <x> <y> [right]        press a point, in logical pixels
///   hover <x> <y>
///   drag <x> <y> <x> <y>      held until release, so a drop zone can be shot
///   release
///   scroll <x> <y> <dy>
///   type <text>               into the focused field
///   enter                     the focused field's action
///   term <text>               typed into the terminal showing, \n for Enter
///   key <name> [meta|ctrl|shift]…   escape, enter, tab, or a letter
///   theme dark|light
///   shot <file.png>           the window as the app draws it
///   list                      the labels on screen and where they are
/// ```
Future<String> drive(List<String> words) async {
  final [verb, ...rest] = words;
  switch (verb) {
    case 'tap':
      final found = _labelled(rest.first);
      final n = rest.length > 2 ? int.parse(rest[2]) : 0;
      if (found.length <= n) return 'error: ${found.length} "${rest.first}"';
      await _press(found[n].$2, right: rest.length > 1 && rest[1] == 'right');
    case 'at':
      await _press(_point(rest), right: rest.length > 2 && rest[2] == 'right');
    case 'hover':
      _send(PointerHoverEvent(position: _point(rest), kind: _mouse));
    case 'scroll':
      _send(
        PointerScrollEvent(
          position: _point(rest),
          scrollDelta: Offset(0, double.parse(rest[2])),
          kind: _mouse,
        ),
      );
    case 'drag':
      await _drag(_point(rest), _point(rest.sublist(2)));
    case 'release':
      if (_held case final up?) _send(up);
      _held = null;
    case 'type':
      final field = _focused<EditableTextState>();
      if (field == null) return 'error: no field has focus';
      field.userUpdateTextEditingValue(
        TextEditingValue(
          text: rest.first,
          selection: TextSelection.collapsed(offset: rest.first.length),
        ),
        SelectionChangedCause.keyboard,
      );
    case 'enter':
      final field = _focused<EditableTextState>();
      if (field == null) return 'error: no field has focus';
      field.performAction(TextInputAction.done);
    case 'term':
      final views = [
        for (final element in _all())
          if (element.widget case final TerminalView view)
            if (_centre(element) != null) view,
      ];
      if (views.isEmpty) return 'error: no terminal showing';
      views.last.terminal.textInput(rest.first.replaceAll(r'\n', '\r'));
    case 'key':
      _key(rest.first, rest.sublist(1));
    case 'theme':
      await appTheme.choose(mode: ThemeMode.values.byName(rest.first));
    case 'shot':
      WidgetsBinding.instance.scheduleWarmUpFrame();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      final view = RendererBinding.instance.renderViews.first;
      // The root layer is in physical pixels; the boards are drawn at 1x.
      // ignore: invalid_use_of_protected_member
      final image = await (view.layer! as OffsetLayer).toImage(
        Offset.zero & view.flutterView.physicalSize,
        pixelRatio: 1 / view.flutterView.devicePixelRatio,
      );
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      File(rest.first)
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(png!.buffer.asUint8List());
    case 'list':
      return [
        for (final (label, at) in _labelled(null))
          '${at.dx.round()},${at.dy.round()} $label',
      ].join('\n');
    default:
      return 'error: unknown command $verb';
  }
  // Time for what it started to be drawn.
  await Future<void>.delayed(const Duration(milliseconds: 300));
  return 'ok';
}

const _mouse = PointerDeviceKind.mouse;

Offset _point(List<String> words) =>
    Offset(double.parse(words[0]), double.parse(words[1]));

int get _view => WidgetsBinding.instance.platformDispatcher.views.first.viewId;

var _pointer = 9000;
var _added = false;

void _send(PointerEvent event) {
  if (!_added) {
    _added = true;
    GestureBinding.instance.handlePointerEvent(
      PointerAddedEvent(viewId: _view, position: event.position, kind: _mouse),
    );
  }
  GestureBinding.instance.handlePointerEvent(event.copyWith(viewId: _view));
}

Future<void> _press(Offset at, {bool right = false}) async {
  final pointer = _pointer++;
  _send(PointerHoverEvent(position: at, kind: _mouse));
  _send(
    PointerDownEvent(
      pointer: pointer,
      position: at,
      kind: _mouse,
      buttons: right ? kSecondaryButton : kPrimaryButton,
    ),
  );
  await Future<void>.delayed(const Duration(milliseconds: 60));
  _send(PointerUpEvent(pointer: pointer, position: at, kind: _mouse));
}

/// The button still down after a drag, as what lets it go.
PointerUpEvent? _held;

Future<void> _drag(Offset from, Offset to) async {
  final pointer = _pointer++;
  _send(PointerHoverEvent(position: from, kind: _mouse));
  _send(PointerDownEvent(pointer: pointer, position: from, kind: _mouse));
  var last = from;
  for (var i = 1; i <= 10; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final at = Offset.lerp(from, to, i / 10)!;
    _send(
      PointerMoveEvent(
        pointer: pointer,
        position: at,
        delta: at - last,
        kind: _mouse,
        buttons: kPrimaryButton,
      ),
    );
    last = at;
  }
  _held = PointerUpEvent(pointer: pointer, position: to, kind: _mouse);
}

Iterable<Element> _all() sync* {
  final stack = [WidgetsBinding.instance.rootElement!];
  while (stack.isNotEmpty) {
    final element = stack.removeLast();
    yield element;
    final children = <Element>[];
    element.visitChildren(children.add);
    stack.addAll(children.reversed);
  }
}

/// The centre of [element] where a press there would reach it.
Offset? _centre(Element element) {
  final box = element.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize || box.size.isEmpty) {
    return null;
  }
  final at = box.localToGlobal(box.size.center(Offset.zero));
  final hit = HitTestResult();
  WidgetsBinding.instance.hitTestInView(hit, at, _view);
  return hit.path.any((entry) => entry.target == box) ? at : null;
}

/// What is on screen under [label], or under any label when it is null.
List<(String, Offset)> _labelled(String? label) => [
  for (final element in _all())
    if (switch (element.widget) {
          final Text text => text.data ?? text.textSpan?.toPlainText(),
          final Tooltip tip => tip.message,
          final Semantics s => s.properties.label,
          _ => null,
        }
        case final String said)
      if (said.isNotEmpty && (label == null || said == label))
        if (_centre(element) case final at?) (said, at),
];

/// The focused widget's state of type [T], at it, above it or under it.
T? _focused<T extends State>() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return null;
  var found = context.findAncestorStateOfType<T>();
  void look(Element element) {
    if (element is StatefulElement && element.state is T) {
      found ??= element.state as T;
    }
    element.visitChildren(look);
  }

  if (found == null) look(context as Element);
  return found;
}

void _key(String name, List<String> modifiers) {
  final (logical, physical) = switch (name) {
    'escape' => (LogicalKeyboardKey.escape, PhysicalKeyboardKey.escape),
    'enter' => (LogicalKeyboardKey.enter, PhysicalKeyboardKey.enter),
    'tab' => (LogicalKeyboardKey.tab, PhysicalKeyboardKey.tab),
    _ => (
      LogicalKeyboardKey(name.codeUnitAt(0)),
      PhysicalKeyboardKey(0x00070004 + name.codeUnitAt(0) - 'a'.codeUnitAt(0)),
    ),
  };
  final held = [
    for (final modifier in modifiers)
      switch (modifier) {
        'meta' => (LogicalKeyboardKey.metaLeft, PhysicalKeyboardKey.metaLeft),
        'ctrl' => (
          LogicalKeyboardKey.controlLeft,
          PhysicalKeyboardKey.controlLeft,
        ),
        _ => (LogicalKeyboardKey.shiftLeft, PhysicalKeyboardKey.shiftLeft),
      },
  ];
  void send(KeyEvent event) {
    final keys = ServicesBinding.instance;
    // ignore: deprecated_member_use
    HardwareKeyboard.instance.handleKeyEvent(event);
    // ignore: deprecated_member_use
    keys.keyEventManager.keyMessageHandler?.call(KeyMessage([event], null));
  }

  KeyEvent down((LogicalKeyboardKey, PhysicalKeyboardKey) k) => KeyDownEvent(
    logicalKey: k.$1,
    physicalKey: k.$2,
    timeStamp: Duration.zero,
  );
  KeyEvent up((LogicalKeyboardKey, PhysicalKeyboardKey) k) =>
      KeyUpEvent(logicalKey: k.$1, physicalKey: k.$2, timeStamp: Duration.zero);
  for (final k in held) {
    send(down(k));
  }
  send(down((logical, physical)));
  send(up((logical, physical)));
  for (final k in held.reversed) {
    send(up(k));
  }
}
