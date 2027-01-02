// The pictures of an agent's conversation that are on its machine (#1381):
// named by a reply, answered or named by a tool, or a path in the words. The
// shared widgets are driven through the agent's own view over a scripted relay
// and a made-up disk.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_chat.dart';
import 'package:sshbox/src/agent/agent_files.dart';
import 'package:sshbox/src/agent/picture_cache.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/files/file_browser.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/agent/agent_tab_view.dart';
import 'package:sshbox/src/ui/agent/machine_pictures.dart';
import 'package:sshbox/src/ui/anchored_scroll_view.dart';
import 'package:sshbox/src/ui/file_editor_page.dart';
import 'package:sshbox/src/ui/termul/tui_thumbnail.dart';
import 'package:sshbox/src/ui/tui.dart';

const _host = HostProfile(
  id: 'h',
  label: 'box',
  host: 'box.example',
  username: 'me',
);

/// A PNG of [width] × [height] grey dots, whose header [says] it is wider.
Uint8List _png(int width, int height, {int? says}) {
  int crc(List<int> bytes) {
    var c = 0xffffffff;
    for (final b in bytes) {
      c ^= b;
      for (var i = 0; i < 8; i++) {
        c = c & 1 == 1 ? 0xedb88320 ^ (c >> 1) : c >> 1;
      }
    }
    return c ^ 0xffffffff;
  }

  Uint8List word(int n) => (ByteData(4)..setUint32(0, n)).buffer.asUint8List();
  List<int> chunk(String name, List<int> data) {
    final body = [...ascii.encode(name), ...data];
    return [...word(data.length), ...body, ...word(crc(body))];
  }

  // Each line: no filter, then a byte of grey a dot.
  final lines = Uint8List((width + 1) * height);
  return Uint8List.fromList([
    137, 80, 78, 71, 13, 10, 26, 10, //
    ...chunk('IHDR', [
      ...word(says ?? width),
      ...word(height),
      8, 0, 0, 0, 0, //
    ]),
    ...chunk('IDAT', zlib.encode(lines)),
    ...chunk('IEND', const []),
  ]);
}

/// A machine's disk: what was asked of it, and what was read.
class _Disk implements FileBrowser, StampCapable {
  _Disk([Map<String, Uint8List>? files]) : files = files ?? {};

  final Map<String, Uint8List> files;
  final asked = <String>[];
  final read = <String>[];

  /// What a file says it holds, where not what it does.
  final claimed = <String, int>{};
  bool away = false;

  /// What a read fails with, where the file is there.
  FileBrowserException? fault;

  /// Reads that do not end before these do.
  final gates = <String, Completer<void>>{};
  var reading = 0;
  var most = 0;

  /// A megabyte at a time, so many of them, under the size claimed.
  var endless = 0;
  var sent = 0;

  /// When each file was last changed, where it was.
  final changed = <String, int>{};

  @override
  Future<String> resolveHome() async => '/home/me';

  @override
  Future<FileStamp?> fileStamp(String path) async {
    final file = files[path];
    if (away || file == null) return null;
    return (
      modified: DateTime.fromMillisecondsSinceEpoch(changed[path] ?? 0),
      size: file.length,
    );
  }

  @override
  Future<RemoteEntryKind?> stat(String path) async {
    asked.add(path);
    if (away) {
      throw const FileBrowserException(
        'Connection lost.',
        fault: FileBrowserFault.disconnected,
      );
    }
    return files.containsKey(path) ? RemoteEntryKind.file : null;
  }

  @override
  Future<void> download(
    String path,
    String localPath, {
    int offset = 0,
    int? length,
    void Function(int received, int total)? onProgress,
    Future<void>? cancel,
  }) async {
    var stopped = false;
    unawaited(cancel?.then((_) => stopped = true));
    onProgress?.call(1, claimed[path] ?? files[path]!.length);
    await Future<void>.value();
    if (stopped) throw FileBrowserException.cancelled;
    for (var i = 0; i < endless; i++) {
      sent += 1 << 20;
      onProgress?.call(sent, claimed[path] ?? 0);
      await Future<void>.value();
      if (stopped) throw FileBrowserException.cancelled;
    }
    if (fault != null) throw fault!;
    read.add(path);
    most = max(most, ++reading);
    await gates[path]?.future;
    reading--;
    File(localPath).writeAsBytesSync(files[path]!);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError();
}

class _Wire {
  final out = StreamController<Uint8List>();
  int seq = 0;

  CommandChannel get channel =>
      (output: out.stream, write: (_) {}, close: () {});

  void _line(Object line) => out.add(utf8.encode('${jsonEncode(line)}\n'));
  void ev(Map<String, dynamic> ev) => _line({'seq': ++seq, 'ev': ev});
  void relay(String kind) => _line({
    'seq': 0,
    'ev': {'relay': kind},
  });

  void says(String text) => ev({
    'type': 'assistant',
    'message': {
      'role': 'assistant',
      'content': [
        {'type': 'text', 'text': text},
      ],
    },
  });

  void tool(
    String id,
    String name,
    Map<String, dynamic> input,
    Object result, {
    bool failed = false,
  }) {
    ev({
      'type': 'assistant',
      'message': {
        'role': 'assistant',
        'content': [
          {'type': 'tool_use', 'id': id, 'name': name, 'input': input},
        ],
      },
    });
    ev({
      'type': 'user',
      'message': {
        'role': 'user',
        'content': [
          {
            'type': 'tool_result',
            'tool_use_id': id,
            'content': result,
            'is_error': failed,
          },
        ],
      },
    });
  }
}

/// A picture as jeansh-agent names one in a tool's result.
Map<String, dynamic> _named(String ref) => {
  'type': 'image',
  'source': {
    'type': 'base64',
    'media_type': 'image/png',
    'data': '',
    'omitted': true,
    'ref': ref,
  },
};

Future<(AgentChat, _Wire)> _chat(
  void Function(_Wire wire) conversation, {
  AgentPictures? pictures,
}) async {
  final wire = _Wire();
  final chat = AgentChat(
    open: (_) async => wire.channel,
    ws: 'w',
    tab: 'p-main',
    device: 'mac',
    // A host of its own per test: the cache is the app's.
    hostKey: 'h${_hosts++}',
    reconnectDelay: const Duration(milliseconds: 1),
    pictures: pictures,
  );
  await chat.connect();
  wire.relay('attached');
  conversation(wire);
  wire.relay('live');
  return (chat, wire);
}

var _hosts = 0;

/// A real PNG with [mb] megabytes behind it, which decoding passes over.
Uint8List _heavy(int mb) =>
    Uint8List.fromList([..._png(40, 200), ...Uint8List(mb << 20)]);

/// A GIF of two frames that go round without end.
Uint8List _gif() {
  const frame = [
    0x21, 0xF9, 4, 0, 10, 0, 0, 0, //
    0x2C, 0, 0, 0, 0, 1, 0, 1, 0, 0,
    2, 2, 0x44, 1, 0,
  ];
  return Uint8List.fromList([
    ...ascii.encode('GIF89a'), 1, 0, 1, 0, 0x80, 0, 0, //
    0, 0, 0, 255, 255, 255,
    0x21, 0xFF, 11, ...ascii.encode('NETSCAPE2.0'), 3, 1, 0, 0, 0,
    ...frame, ...frame, 0x3B,
  ]);
}

ScrollController _scroll(WidgetTester tester) => tester
    .widget<AnchoredScrollView>(find.byKey(const ValueKey('conversation')))
    .controller!;

/// As [_show], with the wire and no wait on the pictures' cache.
Future<(AgentChat, _Wire)> _open(
  WidgetTester tester,
  _Disk disk,
  void Function(_Wire wire) conversation,
) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1200, 900);
  addTearDown(tester.view.reset);
  final (chat, wire) = await _chat(conversation);
  await tester.pumpWidget(_view(chat, disk));
  await _arrive(tester);
  return (chat, wire);
}

Widget _view(
  AgentChat chat,
  _Disk disk, {
  void Function(String, int?)? onOpenPath,
}) {
  const tab = AgentTab(id: 'p-main', name: 'main');
  const project = AgentProject(
    id: 'p',
    name: 'svc',
    path: '/srv/svc',
    tabs: [tab],
  );
  return MaterialApp(
    theme: jeanshTheme(TermulPalette.paper),
    home: Scaffold(
      body: AgentTabView(
        tabContext: AgentTabContext(
          session: SessionManager().create(_host),
          workspace: const Workspace(id: 'w', name: 'w', projects: [project]),
          project: project,
          tab: tab,
          chat: chat,
          files: disk,
          onOpenPath: onOpenPath,
        ),
      ),
    ),
  );
}

/// The view of a conversation on a window of 1200 × 900, its pictures read.
Future<AgentChat> _show(
  WidgetTester tester,
  _Disk disk,
  void Function(_Wire wire) conversation, {
  AgentPictures? pictures,
  void Function(String, int?)? onOpenPath,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1200, 900);
  addTearDown(tester.view.reset);
  final (chat, _) = await _chat(conversation, pictures: pictures);
  await tester.pumpWidget(_view(chat, disk, onOpenPath: onOpenPath));
  await _arrive(tester);
  return chat;
}

/// Lets files be read and pictures decode, which fake time alone does not.
Future<void> _arrive(WidgetTester tester) async {
  for (var i = 0; i < 16; i++) {
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
  }
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _close(WidgetTester tester, AgentChat chat) async {
  chat.dispose();
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 6));
}

Finder get _thumbnails => find.byType(TuiThumbnail);
Finder get _pictures =>
    find.descendant(of: _thumbnails, matching: find.byType(Image));
Finder get _problem => find.byKey(const ValueKey('picture-problem'));

String _said(WidgetTester tester, Finder line) => tester
    .widgetList<Text>(find.descendant(of: line, matching: find.byType(Text)))
    .map((t) => t.data)
    .join();

void main() {
  tearDown(() => PaintingBinding.instance.imageCache.clear());

  testWidgets('a reply\'s picture is read from the project\'s folder, drawn '
      'small, and a press opens the viewer', (tester) async {
    final disk = _Disk({
      '/srv/svc/shots/wide.png': _png(1600, 400),
      '/home/me/tall.png': _png(100, 1200),
      '/tmp/a b.png': _png(40, 30),
    });
    final chat = await _show(tester, disk, (wire) {
      wire.says(
        'Here:\n\n![wide](shots/wide.png)\n\n![tall](~/tall.png)\n\n'
        '![small](</tmp/a b.png>)',
      );
    });
    expect(
      disk.read,
      unorderedEquals([
        '/srv/svc/shots/wide.png',
        '/home/me/tall.png',
        '/tmp/a b.png',
      ]),
    );
    expect(_pictures, findsNWidgets(3));
    // No wider nor taller than a thumbnail, its shape kept, and a small one
    // not blown up.
    expect(tester.getSize(_pictures.at(0)), const Size(320, 80));
    expect(tester.getSize(_pictures.at(1)), const Size(20, 240));
    expect(tester.getSize(_pictures.at(2)), const Size(40, 30));
    // The app's one cache holds them.
    expect(
      chat.pictureCache.bytes,
      greaterThanOrEqualTo(
        disk.files.values.fold<int>(0, (n, b) => n + b.length),
      ),
    );
    await tester.tap(_pictures.at(0));
    await _arrive(tester);
    expect(find.byType(PictureView), findsOneWidget);
    expect(find.text('wide.png'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _arrive(tester);
    expect(find.byType(PictureView), findsNothing);
    expect(disk.read, hasLength(3), reason: 'kept, not read again');
    await _close(tester, chat);
  });

  testWidgets('nothing on the web or on another computer is read: its alt '
      'text stands there', (tester) async {
    final disk = _Disk({'/srv/svc/a.png': _png(4, 4)});
    final chat = await _show(tester, disk, (wire) {
      wire.says(
        '![one](https://tracker.example/a.png)\n\n'
        '![two](//tracker.example/a.png)\n\n'
        '![three](http://tracker.example/a.png?x=1)\n\n'
        '![four](%2F%2Ftracker.example%2Fshare%2Fa.png)\n\n'
        '![five](data:image/png;base64,AAAA)\n\n'
        '![six](file://tracker.example/a.png)\n\n'
        '![seven](notes.txt)',
      );
    });
    expect(disk.asked, isEmpty);
    expect(_thumbnails, findsNothing);
    for (final alt in ['one', 'two', 'three', 'four', 'five', 'six', 'seven']) {
      expect(find.text(alt, findRichText: true), findsOneWidget, reason: alt);
    }
    await _close(tester, chat);
  });

  test('which address of a Markdown picture is a file of the machine', () {
    String? of(String src) => machinePicturePath(Uri.parse(src));
    expect(of('a.png'), 'a.png');
    expect(of('../out/A.JPG'), '../out/A.JPG');
    expect(of('/tmp/a%20b.webp'), '/tmp/a b.webp');
    expect(of('file:///tmp/a.gif'), '/tmp/a.gif');
    expect(of('C:%5Cshots%5Ca.png'), r'c:\shots\a.png');
    expect(of('https://x.example/a.png'), isNull);
    expect(of('//x.example/a.png'), isNull);
    expect(of('////server/share/a.png'), isNull);
    expect(of('%5C%5Cserver%5Cshare%5Ca.png'), isNull);
    expect(of('%5C%3F%3F%5CUNC%5Cserver%5Cshare%5Ca.png'), isNull);
    expect(of('/./%3F%3F/UNC/server/share/a.png'), isNull);
    expect(of('a.svg'), isNull);
    expect(of('100%.png'), isNotNull);
  });

  testWidgets('a picture far up the conversation is read only once its row is '
      'on screen', (tester) async {
    final disk = _Disk({'/srv/svc/a.png': _png(40, 30)});
    final chat = await _show(tester, disk, (wire) {
      wire.says('![a](a.png)');
      for (var i = 0; i < 80; i++) {
        wire.says('line $i\n\nand more\n\nand more');
      }
    });
    expect(disk.asked, isEmpty);
    final scroll = tester
        .widget<AnchoredScrollView>(find.byKey(const ValueKey('conversation')))
        .controller!;
    for (var i = 0; i < 40 && disk.asked.isEmpty; i++) {
      scroll.jumpTo(scroll.position.minScrollExtent);
      await _arrive(tester);
    }
    expect(disk.read, ['/srv/svc/a.png']);
    expect(_pictures, findsOneWidget);
    await _close(tester, chat);
  });

  testWidgets('rows that name one file share its bytes; a row that comes '
      'after a change shows the newer file', (tester) async {
    final disk = _Disk({'/srv/svc/a.png': _png(40, 30)});
    final (chat, wire) = await _open(tester, disk, (wire) {
      for (var i = 0; i < 5; i++) {
        wire.says('n$i ![a](a.png)');
      }
    });
    expect(_pictures, findsNWidgets(5));
    expect(disk.read, ['/srv/svc/a.png']);
    disk
      ..files['/srv/svc/a.png'] = _png(60, 30)
      ..changed['/srv/svc/a.png'] = 5000;
    wire.says('after ![a](a.png)');
    await _arrive(tester);
    expect(disk.read, hasLength(2));
    expect(tester.getSize(_pictures.last), const Size(60, 30));
    await _close(tester, chat);
  });

  testWidgets('one long reply: only the pictures near the window are read, '
      'three at a time, and none is held once it is drawn', (tester) async {
    final names = [for (var i = 0; i < 40; i++) '/srv/svc/$i.png'];
    final disk = _Disk({for (final name in names) name: _heavy(2)});
    for (final name in names) {
      disk.gates[name] = Completer<void>();
    }
    final (chat, _) = await _open(tester, disk, (wire) {
      wire.says([for (var i = 0; i < 40; i++) '![p$i]($i.png)'].join('\n\n'));
    });
    expect(disk.most, 3);
    expect(disk.read, hasLength(3));
    for (final gate in disk.gates.values) {
      gate.complete();
    }
    for (var i = 0; i < 4; i++) {
      await _arrive(tester);
    }
    expect(disk.most, 3);
    // Those in sight and just past it, not the forty.
    expect(disk.read.length, inExclusiveRange(3, 20));
    final held = [
      for (final name in names)
        if (chat.pictureCache.held((
          host: chat.hostKey,
          ref: 'file:$name:${disk.files[name]!.length}:0',
        )))
          name,
    ];
    expect(held, isEmpty);
    expect(chat.pictureCache.bytes, lessThanOrEqualTo(chat.pictureCache.limit));
    await _close(tester, chat);
  });

  testWidgets('a picture scrolled away while it waited its turn is not read', (
    tester,
  ) async {
    final names = [for (var i = 0; i < 8; i++) '/srv/svc/$i.png'];
    final disk = _Disk({for (final name in names) name: _png(40, 30)});
    for (final name in names) {
      disk.gates[name] = Completer<void>();
    }
    final (chat, _) = await _open(tester, disk, (wire) {
      for (var i = 0; i < 60; i++) {
        wire.says('line $i\n\nand more\n\nand more');
      }
      wire.says([for (var i = 0; i < 8; i++) '![p$i]($i.png)'].join(' '));
    });
    expect(disk.read, hasLength(3));
    _scroll(tester).jumpTo(_scroll(tester).offset - 3000);
    await _arrive(tester);
    for (final gate in disk.gates.values) {
      gate.complete();
    }
    await _arrive(tester);
    expect(disk.read, hasLength(3));
    await _close(tester, chat);
  });

  testWidgets('a picture that moves is still in the conversation', (
    tester,
  ) async {
    final disk = _Disk({'/srv/svc/a.gif': _gif()});
    final (chat, _) = await _open(
      tester,
      disk,
      (wire) => wire.says('![a](a.gif)'),
    );
    expect(_pictures, findsOneWidget);
    var frames = 0;
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      if (tester.binding.hasScheduledFrame) frames++;
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(frames, 0);
    await _close(tester, chat);
  });

  for (final claimed in [0, 1000]) {
    testWidgets('a file that sends more than the $claimed bytes claimed is '
        'stopped at the cap', (tester) async {
      final disk = _Disk({'/srv/svc/a.png': _png(4, 4)})
        ..endless = 200
        ..claimed['/srv/svc/a.png'] = claimed;
      final (chat, _) = await _open(
        tester,
        disk,
        (wire) => wire.says('![a](a.png)'),
      );
      expect(
        _said(tester, _problem),
        'Picture too large to show: /srv/svc/a.png',
      );
      expect(disk.sent, lessThan(pictureByteLimit + (4 << 20)));
      await _close(tester, chat);
    });
  }

  testWidgets('a path with a control character is never sent to the machine', (
    tester,
  ) async {
    final opened = <String>[];
    final disk = _Disk();
    final chat = await _show(tester, disk, (wire) {
      wire.says('![a](a.png%00.png)\n\n![b](b%0Ab.png)');
      wire.tool('t1', 'Read', {'file_path': '/srv/svc/a\u0000.png'}, 'done');
    }, onOpenPath: (path, _) => opened.add(path));
    await tester.tap(find.text('Read'));
    await _arrive(tester);
    expect(disk.asked, isEmpty);
    expect(_thumbnails, findsNothing);
    expect(parseFileLink('jeansh-file:a%00.png'), isNull);
    expect(parseFileLink('jeansh-file:a.png#L3'), (path: 'a.png', line: 3));
    await _close(tester, chat);
  });

  for (final (what, fault) in [
    ('missing', null),
    (
      'refused',
      const FileBrowserException(
        'No channel.',
        fault: FileBrowserFault.unknown,
      ),
    ),
  ]) {
    testWidgets('a $what picture can be tried again, and is read again on a '
        'reconnect', (tester) async {
      final disk = _Disk({if (fault != null) '/srv/svc/a.png': _png(40, 30)})
        ..fault = fault;
      final (chat, wire) = await _open(
        tester,
        disk,
        (wire) => wire.says('![a](a.png)'),
      );
      expect(
        _said(tester, _problem),
        fault == null
            ? 'Picture not found: /srv/svc/a.png'
            : 'Picture not read (No channel.): /srv/svc/a.png',
      );
      final before = disk.asked.length;
      await tester.tap(find.text('Try again'));
      await _arrive(tester);
      expect(disk.asked.length, before + 1);
      disk
        ..fault = null
        ..files['/srv/svc/a.png'] = _png(40, 30);
      wire.relay('live');
      await _arrive(tester);
      expect(_pictures, findsOneWidget);
      await _close(tester, chat);
    });
  }

  for (final liveFirst in [true, false]) {
    testWidgets('after a reconnect the new connection is asked, when '
        '${liveFirst ? 'the conversation' : 'the files'} came back first', (
      tester,
    ) async {
      final old = _Disk({'/srv/svc/a.png': _png(40, 30)})..away = true;
      final (chat, wire) = await _open(
        tester,
        old,
        (wire) => wire.says('![a](a.png)'),
      );
      expect(find.text('Try again'), findsOneWidget);
      final now = _Disk({'/srv/svc/a.png': _png(40, 30)});
      if (liveFirst) {
        wire.relay('live');
        await _arrive(tester);
        await tester.pumpWidget(_view(chat, now));
      } else {
        await tester.pumpWidget(_view(chat, now));
        await _arrive(tester);
        wire.relay('live');
      }
      await _arrive(tester);
      expect(now.read, ['/srv/svc/a.png']);
      expect(_pictures, findsOneWidget);
      await _close(tester, chat);
    });
  }

  testWidgets('a missing, too large and broken picture each say so in one line '
      'with the path', (tester) async {
    final disk = _Disk({
      '/srv/svc/big.png': _png(4, 4),
      '/srv/svc/broken.png': Uint8List.fromList(utf8.encode('not a picture')),
      // A header that claims more dots than the viewer draws.
      '/srv/svc/vast.png': _png(4, 1000, says: 60000),
      '/srv/svc/cut.png': _png(40, 30).sublist(0, 33),
    })..claimed['/srv/svc/big.png'] = 30 * 1024 * 1024;
    final chat = await _show(tester, disk, (wire) {
      wire.says(
        '![g](gone.png) ![b](big.png)\n\n![x](broken.png) ![v](vast.png)\n\n'
        '![c](cut.png)',
      );
    });
    expect(
      [for (var i = 0; i < 5; i++) _said(tester, _problem.at(i))],
      unorderedEquals([
        'Picture not found: /srv/svc/gone.png',
        'Picture too large to show: /srv/svc/big.png',
        'Not a picture this app can open: /srv/svc/broken.png',
        'Picture too large to show: /srv/svc/vast.png',
        'Not a picture this app can open: /srv/svc/cut.png',
      ]),
    );
    expect(disk.read, isNot(contains('/srv/svc/big.png')), reason: 'stopped');
    // Only the one that may turn up later.
    expect(find.text('Try again'), findsOneWidget);
    await _close(tester, chat);
  });

  testWidgets('a picture the connection lost can be tried again', (
    tester,
  ) async {
    final disk = _Disk({'/srv/svc/a.png': _png(40, 30)})..away = true;
    final chat = await _show(tester, disk, (wire) => wire.says('![a](a.png)'));
    expect(_said(tester, _problem), 'Picture not loaded: /srv/svc/a.png');
    disk.away = false;
    await tester.tap(find.text('Try again'));
    await _arrive(tester);
    expect(_pictures, findsOneWidget);
    await _close(tester, chat);
  });

  testWidgets('a tool row whose result is a picture asks the host for it once '
      'opened, and a press opens it', (tester) async {
    final asked = <String>[];
    final disk = _Disk();
    final chat = await _show(
      tester,
      disk,
      (wire) {
        wire.tool('t1', 'mcp__web__screenshot', {}, [
          {'type': 'text', 'text': 'taken'},
          _named('ref-1'),
          {
            'type': 'image',
            'source': {'data': '', 'omitted': true},
          },
        ]);
      },
      pictures: (ref) async {
        asked.add(ref);
        return _png(400, 300);
      },
    );
    expect(asked, isEmpty, reason: 'the row is shut');
    await tester.tap(find.text('web · screenshot'));
    await _arrive(tester);
    expect(asked, ['ref-1']);
    expect(_pictures, findsOneWidget);
    expect(tester.getSize(_pictures), const Size(320, 240));
    expect(
      _said(tester, _problem),
      'Picture not kept on the host: web · screenshot',
    );
    await tester.tap(_pictures);
    await _arrive(tester);
    expect(find.byType(PictureView), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _arrive(tester);
    await _close(tester, chat);
  });

  testWidgets('a tool row whose file is a picture shows it; one that failed '
      'reads nothing', (tester) async {
    final disk = _Disk({
      '/srv/svc/a.png': _png(40, 30),
      '/srv/svc/no.png': _png(40, 30),
    });
    final chat = await _show(tester, disk, (wire) {
      // As an older helper sends a picture read: its bytes in the line.
      wire.tool(
        't1',
        'Read',
        {'file_path': '/srv/svc/a.png'},
        [
          {
            'type': 'image',
            'source': {'data': base64Encode(_png(2, 2))},
          },
        ],
      );
      wire.tool(
        't2',
        'Write',
        {'file_path': '/srv/svc/no.png'},
        'denied',
        failed: true,
      );
    });
    expect(disk.asked, isEmpty, reason: 'the rows are shut');
    await tester.tap(find.text('Read'));
    await tester.tap(find.text('Write'));
    await _arrive(tester);
    expect(disk.read, ['/srv/svc/a.png']);
    expect(_pictures, findsOneWidget);
    await _close(tester, chat);
  });

  testWidgets('a path to a picture in the words opens it', (tester) async {
    final opened = <String>[];
    final disk = _Disk();
    final chat = await _show(
      tester,
      disk,
      (wire) => wire.says('Saved to shots/home.png now.'),
      onOpenPath: (path, _) => opened.add(path),
    );
    await tester.tap(find.textContaining('shots/home.png', findRichText: true));
    expect(opened, ['shots/home.png']);
    expect(disk.asked, isEmpty, reason: 'a path alone is not read');
    await _close(tester, chat);
  });

  test('picture paths become links, and Markdown pictures stay', () {
    expect(
      linkifyPaths('see out/A.PNG and b.jpeg'),
      'see [out/A.PNG](jeansh-file:out%2FA.PNG) and '
      '[b.jpeg](jeansh-file:b.jpeg)',
    );
    for (final kept in [
      '![a](shots/a.png)',
      '[shot]: shots/a.png',
      'https://x.example/a.png',
      'https://x.example/Screen%20Shot.png',
      'https://x.example/i?u=foo.png',
      'https://x.example/a+b.png',
      'https://x.example/a(b.png',
      'https://x.example/a,b.png',
      'https://x.example/%E2%9C%93.png',
      'see www.x.example/a,b.png',
      '![alt [x]](a.png)',
      '![a](a(1).png)',
      '![a]( a.png )',
      '[![b](a.png)](https://x.example)',
      '![a][b.png]',
    ]) {
      expect(linkifyPaths(kept), kept);
    }
    expect(
      linkifyPaths('https://x.example/a.png and out/b.png'),
      'https://x.example/a.png and [out/b.png](jeansh-file:out%2Fb.png)',
    );
  });

  test('a picture of the app cache is one host\'s alone', () {
    expect(
      hostPictures.thumbnail((host: 'a', ref: 'file::/a.png'), 10, 10),
      isNot(hostPictures.thumbnail((host: 'b', ref: 'file::/a.png'), 10, 10)),
    );
  });
}
