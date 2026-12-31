import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show
        Layer,
        OffsetLayer,
        OpacityLayer,
        RenderParagraph,
        RenderRepaintBoundary,
        debugOnProfilePaint;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/session/secret_ask.dart';
import 'package:sshbox/src/data/host_repository.dart';
import 'package:sshbox/src/data/known_host_store.dart';
import 'package:sshbox/src/data/profile_store.dart';
import 'package:sshbox/src/data/secret_store.dart';
import 'package:sshbox/src/db/db_session.dart';
import 'package:sshbox/src/git/git_diff.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/models/project_colour.dart';
import 'package:sshbox/src/session/session_manager.dart';
import 'package:sshbox/src/session/terminal_session.dart';
import 'package:sshbox/src/ui/title_bar.dart'
    show lightsInBand, lightsInSidebar, titleBar;
import 'package:sshbox/src/ui/host_edit_page.dart';
import 'package:sshbox/src/ui/settings_index.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/hosts_page.dart';
import 'package:sshbox/src/ui/tabs_shell.dart';
import 'package:sshbox/src/ui/terminal_schemes.dart';
import 'package:sshbox/src/ui/toast.dart';
import 'package:sshbox/src/ui/tui.dart';
import 'package:sshbox/src/ui/v2/database_body.dart';
import 'package:sshbox/src/ui/v2/files_body.dart';
import 'package:sshbox/src/ui/v2/home_list.dart';
import 'package:sshbox/src/ui/v2/home_mode.dart';
import 'package:sshbox/src/ui/v2/home_store.dart';
import 'package:sshbox/src/ui/v2/git_body.dart';
import 'package:sshbox/src/ui/v2/palette.dart';
import 'package:sshbox/src/ui/termul/tui_fill.dart';
import 'package:sshbox/src/ui/termul/tui_look.dart';
import 'package:sshbox/src/ui/termul/tui_on_colour.dart';
import 'package:sshbox/src/ui/termul/tui_slide_over.dart';
import 'package:sshbox/src/ui/terminal_page.dart';
import 'package:sshbox/src/ui/v2/machine_picker.dart';
import 'package:sshbox/src/ui/v2/phone_chrome.dart';
import 'package:sshbox/src/ui/v2/phone_tabs.dart';
import 'package:sshbox/src/ui/v2/profile_bar.dart';
import 'package:sshbox/src/ui/v2/shell.dart';
import 'package:sshbox/src/ui/v2/shell_scope.dart';
import 'package:sshbox/src/ui/v2/sidebar_mode.dart';
import 'package:sshbox/src/ui/v2/sidebar_row.dart';
import 'package:sshbox/src/update/updater.dart';

import 'fake_agent_host.dart';
import 'support/panel_tab.dart';
import 'support/pointer.dart';

const work = 'work';

const mine = HostProfile(
  id: 'mine',
  label: 'my box',
  host: '10.0.0.5',
  username: 'me',
);

const theirs = HostProfile(
  id: 'theirs',
  label: 'work box',
  host: '10.0.0.9',
  username: 'you',
  profileId: work,
);

/// A shell that is up the moment it is asked for.
class _Shell implements SessionTransport, TerminalSession {
  @override
  final status = ValueNotifier(SessionStatus.connected);

  @override
  Future<TerminalSession> connect({
    required HostProfile host,
    required SecretStore secrets,
    required int columns,
    required int rows,
    bool shell = true,
    Map<String, String> environment = const {},
    Future<Map<String, String>> Function(ForwardCapable host)? beforeShell,
  }) async => this;

  @override
  Stream<String> get output => const Stream.empty();

  @override
  Future<void> dispose() async {}

  /// send, resize and failure: nothing to do, nothing to say.
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// A database that never connects: its tab is what is looked at.
Future<DbSession> _never(
  DbConnection db, {
  required Future<bool> Function(HostKeyCheck check) confirmHostKey,
  required void Function(Uri) onSignIn,
  required AskSecret? askSecret,
}) => Completer<DbSession>().future;

/// The database 'orders', saved.
final _saved = {
  'sshbox.databases.v1': jsonEncode([
    const DbConnection(
      id: 'orders',
      kind: DbKind.redis,
      hostId: 'mine',
      port: 6379,
      name: 'orders',
    ).toJson(),
  ]),
};

/// A copy whose download is there at once, and whose restart only records.
class _Updates extends Updater {
  _Updates() : super(host: 'https://builds.example.test', version: '1.0.0+1');

  String? refusal;
  UpdateException? fails;
  final installed = <String>[];

  @override
  Future<File?> download(
    Update update, {
    Directory? into,
    void Function(int done, int total)? onProgress,
    Future<void>? cancelled,
  }) async => File('/nowhere/jeansh');

  @override
  String? get installRefusal => refusal;

  @override
  Future<void> restartInto(Update update, File archive) async {
    if (fails != null) throw fails!;
    installed.add(archive.path);
  }
}

/// The sidebar's connection to a host running jeansh-agent.
class _Box extends ChangeNotifier {
  final agent = FakeAgentHost();
  bool up = true;
  int connects = 0;

  void drop() {
    up = false;
    notifyListeners();
  }

  Future<HomeLink?> connect(BuildContext context, HostProfile host) async {
    connects++;
    up = true;
    return HomeLink(
      run: agent.run,
      changes: this,
      isConnected: () => up,
      close: () {},
      tmux: false,
    );
  }

  /// One workspace, `w`, with the agent `backend`.
  void name(String name) => agent.files['w'] = {
    'v': 2,
    'id': 'w',
    'name': 'work',
    'projects': [
      {
        'id': 'api',
        'name': 'api',
        'path': '/srv/api',
        'tabs': [
          {'id': 'backend', 'name': name},
        ],
      },
    ],
    'updated': 'u-$name',
    'by': 'x',
  };

  void running({bool turn = false, int asking = 0}) {
    agent.states['w/backend'] = 'running';
    agent.holds['w/backend'] = {'turn': turn, 'asking': asking};
  }
}

/// Its list is read only once [hold] is done.
class _HeldRepository extends HostRepository {
  _HeldRepository(super.secrets);

  Completer<void>? hold;

  @override
  Future<List<HostProfile>> load() async {
    await hold?.future;
    return super.load();
  }
}

class _Rig {
  final secrets = InMemorySecretStore();
  late final repository = _HeldRepository(secrets);
  final sessions = SessionManager();
  final tabs = TabsShellController();
  final controller = V2ShellController();
  final opened = <String>[];
  final deleted = <String>[];
  HomeConnect connect = (_, _) async => null;
  late final home = HomeStore(
    connect: (context, host) => connect(context, host),
  );
  bool ended = false;

  /// Takes the window down and lets go of the connections and their timer.
  Future<void> end(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    home.dispose();
    ended = true;
  }

  /// The field over the sidebar, or a phone's beside the avatar.
  Finder get field =>
      find.bySemanticsLabel(RegExp('^(Search|Machine and workspace), '));

  String crumbs(WidgetTester tester) =>
      tester.getSemantics(field).label.replaceFirst(RegExp('^[^,]*, '), '');

  Future<void> palette(WidgetTester tester) async {
    expect(controller.openPalette(), isTrue);
    await _settle(tester);
  }

  DbTab database(String id, {String? profile}) {
    sessions.openDb(
      DbConnection(
        id: id,
        kind: DbKind.redis,
        hostId: 'mine',
        port: 6379,
        name: id,
        profileId: profile,
      ),
      id,
    );
    return sessions.dbTabs.last;
  }

  Future<LiveSession> shell(HostProfile host) async {
    final session = sessions.open(host, transport: (_, _) => _Shell());
    await session.connect(secrets: secrets);
    return session;
  }
}

/// Personal with one host, and Work with one, Personal showing.
Future<_Rig> _open(
  WidgetTester tester, {
  Size size = const Size(1200, 800),
  List<HostProfile> hosts = const [mine, theirs],
  Map<String, Object> prefs = const {},
  Widget? child,
  bool toasts = false,
  ThemeData? theme,
  bool atHome = false,
  Completer<void>? hold,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({
    ProfileStore.storageKey: jsonEncode({
      'active': defaultProfileId,
      'profiles': [
        Profile.personal.toJson(),
        const Profile(
          id: work,
          name: 'Work',
          colour: ProfileColour.orange,
        ).toJson(),
      ],
    }),
    'sshbox.telemetry.notice': true,
    // A tablet, as a test is by default, keeps its sidebar open.
    V2Shell.dockedKey: true,
    ...prefs,
  });
  profileStore.reset();
  await profileStore.load();
  addTearDown(profileStore.reset);
  final rig = _Rig();
  addTearDown(rig.sessions.closeAll);
  addTearDown(() {
    if (!rig.ended) rig.home.dispose();
  });
  for (final host in hosts) {
    await rig.repository.upsert(host);
  }
  rig.repository.hold = hold;
  await tester.pumpWidget(
    MaterialApp(
      theme: theme,
      builder: toasts ? (context, child) => ToastLayer(child: child!) : null,
      home: V2Shell(
        repository: rig.repository,
        secrets: rig.secrets,
        sessions: rig.sessions,
        tabs: rig.tabs,
        controller: rig.controller,
        onOpenHost: (id) async => rig.opened.add(id),
        home: rig.home,
        onOpenFile: (_, _, {line, highlight}) {},
        onOpenDiff: (_, _) {},
        onOpenAgent: (_, _) {},
        onDeleteProfile: (id) async {
          rig.deleted.add(id);
          await profileStore.remove(id);
        },
        child:
            child ??
            TabsShell(
              controller: rig.tabs,
              repository: rig.repository,
              secrets: rig.secrets,
              sessions: rig.sessions,
              onOpenHost: (_) async {},
              openDatabase: _never,
              agents: rig.home,
            ),
      ),
    ),
  );
  // A rail stays one: asking for the machine would open it.
  if (!atHome &&
      size.width >= V2Shell.roomyFrom &&
      prefs[V2Shell.collapsedKey] != true) {
    rig.controller.showPlace();
  }
  await _settle(tester);
  return rig;
}

/// A database's tab spins for ever while it connects, so pages never settle.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _settle(tester);
}

Finder _named(String label) => find.bySemanticsLabel(label);

bool _mirrored(WidgetTester tester, String tooltip) => tester
    .widget<TuiIconButton>(
      find.byWidgetPredicate((w) => w is TuiIconButton && w.tooltip == tooltip),
    )
    .mirrored;

/// [text] in the sidebar's Home, the breadcrumb aside.
Finder _inSidebar(String text) =>
    find.descendant(of: find.byType(HomeMode), matching: find.text(text));

/// What the window draws behind the sidebar and the card.
TuiFillDecoration _backdrop(WidgetTester tester) =>
    tester
            .widget<DecoratedBox>(find.byKey(const ValueKey('space-backdrop')))
            .decoration
        as TuiFillDecoration;

/// What the window has drawn, at its device pixels.
Future<ByteData> _drawn(WidgetTester tester) async {
  final layer = tester.binding.renderViews.first.debugLayer! as OffsetLayer;
  final window = Offset.zero & tester.view.physicalSize;
  return (await tester.runAsync(() async {
    final image = await layer.toImage(window);
    final bytes = (await image.toByteData())!;
    image.dispose();
    return bytes;
  }))!;
}

/// The colour drawn [at] a place of the window.
List<int> _colourAt(WidgetTester tester, ByteData drawn, Offset at) {
  final device = at * tester.view.devicePixelRatio;
  final width = tester.view.physicalSize.width.round();
  final byte = (device.dy.round() * width + device.dx.round()) * 4;
  return [for (var i = 0; i < 3; i++) drawn.getUint8(byte + i)];
}

/// Where the Mac's buttons stand in the strip of a page framed beside a
/// hidden sidebar, and over that sidebar come in: the frame is 6 wide.
const _inStrip = Offset(30, 26);
const _overCard = Offset(30, 30);

/// What the runner is asked of the buttons: shown or not, and where.
List<(bool, Offset)> _lightsAsked(WidgetTester tester) {
  final asked = <(bool, Offset)>[];
  const window = MethodChannel('sshbox/window');
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(window, (call) async {
    if (call.method == 'lights') {
      final said = call.arguments as Map;
      asked.add((
        said['show'] as bool,
        Offset(said['x'] as double, said['y'] as double),
      ));
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(window, null));
  return asked;
}

final _search = find.byWidgetPredicate(
  (w) => w is TuiIconButton && w.tooltip == 'Search ⌘K',
);

/// The sidebar over the page, its card.
final _floatingCard = find.descendant(
  of: find.byType(TuiSlideOver),
  matching: find.byType(TuiLookSurface),
);

double _floatingLeft(WidgetTester tester) =>
    tester.getTopLeft(_floatingCard).dx;

double _floatingOpacity(WidgetTester tester) => tester
    .widget<TuiFade>(
      find.ancestor(of: _floatingCard, matching: find.byType(TuiFade)),
    )
    .opacity;

/// A mouse out on the page, to take to the left edge and back.
Future<TestGesture> _mouse(WidgetTester tester) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(600, 400));
  addTearDown(mouse.removePointer);
  return mouse;
}

/// The colours the backdrop should have for the profile showing.
LookPaint _paint(Brightness brightness) =>
    lookPaint(profileStore.active.look, brightness);

/// What the sidebar draws with.
TermulPalette _inSidebarColours(WidgetTester tester) => TermulThemeData.of(
  tester.element(
    find.byType(HomeList).evaluate().isEmpty
        ? find.byType(HomeMode)
        : find.byType(HomeList),
  ),
).palette;

/// The Spaces look, in [brightness].
ThemeData _spaces(Brightness brightness) =>
    jeanshTheme(termulPaletteOf(null, brightness));

void main() {
  testWidgets('the window wears the profile\'s look, its gradient and one '
      'grain speck to a device pixel, whatever terminal theme is picked', (
    tester,
  ) async {
    addTearDown(() => appTheme.value = AppTheme.defaults);
    await _open(tester, theme: _spaces(Brightness.dark));
    expect(_backdrop(tester).gradient, _paint(Brightness.dark).gradient);
    // Only paint: nothing is blurred, over the card least of all.
    expect(find.byType(BackdropFilter), findsNothing);

    TuiGrainPainter grain() => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((paint) => paint.painter)
        .whereType<TuiGrainPainter>()
        .single;
    expect(grain().opacity, _paint(Brightness.dark).grain);
    expect(grain().ink, _paint(Brightness.dark).ink);
    // A noise pixel is a device pixel however the window is scaled.
    expect(grain().transform.storage[0], 1);
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(2400, 1600);
    await _settle(tester);
    expect(grain().transform.storage[0], .5);
    expect(grain().transform.storage[5], .5);

    // The other profile's look.
    await profileStore.select(work);
    await _settle(tester);
    expect(_backdrop(tester).gradient, _paint(Brightness.dark).gradient);

    appTheme.value = (
      mode: ThemeMode.dark,
      scheme: terminalSchemes.firstWhere((s) => s.id == 'clode'),
    );
    await tester.pumpWidget(const SizedBox());
    await _open(tester);
    expect(_backdrop(tester).gradient, isNotNull);
  });

  testWidgets(
    'the sidebar over the page shows the piece of the window\'s look '
    'under it, as the sidebar beside the page does',
    (tester) async {
      final tablet = defaultTargetPlatform == TargetPlatform.android;
      // Under the rows and over the foot, where nothing is written.
      final bare = [
        for (final x in [12.0, 60.0, 130.0, 200.0, 250.0])
          for (final y in [480.0, 540.0, 600.0]) Offset(x, y),
      ];
      const sizes = [Size(1200, 800), Size(1000, 700)];
      for (final (brightness, grain) in [
        (Brightness.dark, 0.0),
        (Brightness.dark, 1.0),
        (Brightness.light, 0.0),
        (Brightness.light, 1.0),
      ]) {
        await tester.pumpWidget(const SizedBox());
        await _open(tester, theme: _spaces(brightness), atHome: true);
        final look = ProfileLook(strength: 1, grain: grain).add().add();
        expect(look.colours.toSet(), hasLength(3));
        await profileStore.setLook(defaultProfileId, look, save: false);
        tester.view.devicePixelRatio = 2;

        Future<List<List<int>>> colours(Size size) async {
          tester.view.physicalSize = size * 2;
          await _settle(tester);
          expect(find.byType(PlaceField), findsOneWidget);
          final drawn = await _drawn(tester);
          return [for (final at in bare) _colourAt(tester, drawn, at)];
        }

        final beside = [for (final size in sizes) await colours(size)];
        tester.view.physicalSize = sizes.first * 2;
        await _settle(tester);
        await _tap(tester, _named('Hide sidebar'));
        expect(find.byType(PlaceField), findsNothing);
        TestGesture? mouse;
        if (tablet) {
          await _tap(tester, _named('Show sidebar'));
        } else {
          mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
          await mouse.addPointer(location: const Offset(600, 400));
          await mouse.moveTo(const Offset(2, 400));
        }
        for (final (i, size) in sizes.indexed) {
          final over = await colours(size);
          for (final (j, at) in bare.indexed) {
            for (var channel = 0; channel < 3; channel++) {
              expect(
                over[j][channel],
                closeTo(beside[i][j][channel], 2),
                reason:
                    '$brightness, grain $grain, $size at $at: ${over[j]} over '
                    'the page, ${beside[i][j]} beside it',
              );
            }
          }
        }
        await mouse?.removePointer();
      }
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.linux,
      TargetPlatform.android,
    }),
  );

  testWidgets('a look dragged repaints the frame and builds no page again', (
    tester,
  ) async {
    final rig = await _open(tester, theme: _spaces(Brightness.dark));
    await rig.shell(mine);
    await _settle(tester);
    final before = _backdrop(tester).gradient;

    final built = <Type>{};
    debugOnRebuildDirtyWidget = (element, _) =>
        built.add(element.widget.runtimeType);
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await profileStore.setLook(
      defaultProfileId,
      profileStore.active.look.copyWith(strength: .7, grain: .9),
      save: false,
    );
    await tester.pump();
    debugOnRebuildDirtyWidget = null;

    expect(_backdrop(tester).gradient, isNot(before));
    expect(_backdrop(tester).gradient, _paint(Brightness.dark).gradient);
    expect(built, contains(TuiLookSurface));
    for (final page in [TabsShell, HostsPage, TerminalPage, V2Shell]) {
      expect(built, isNot(contains(page)), reason: '$page');
    }
    // The ink did not turn, so the sidebar's rows stayed as they were.
    expect(built, isNot(contains(HomeMode)));
  });

  testWidgets('the sidebar comes in the on-colour set: white on a dark look, '
      'dark ink on a light one', (tester) async {
    for (final (brightness, ink) in [
      (Brightness.dark, const Color(0xFFFFFFFF)),
      (Brightness.light, const Color(0xFF16161D)),
    ]) {
      await tester.pumpWidget(const SizedBox());
      final theme = _spaces(brightness);
      await _open(tester, theme: theme);
      expect(_paint(brightness).ink, ink, reason: brightness.name);
      final p = _inSidebarColours(tester);
      expect(p.text, ink, reason: brightness.name);
      expect(p.accent, ink);
      expect(p.dim, ink.withValues(alpha: .72));
      expect(p.isLight, brightness == Brightness.light);
      // A section's caption, and the field, are drawn in it.
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byType(PlaceField),
                matching: find.text('my box'),
              ),
            )
            .style!
            .color,
        ink,
      );
      // What floats over it keeps the page's colours.
      await tester.longPress(_named('Profile Work'));
      await _settle(tester);
      final page = theme.extension<TermulThemeData>()!.palette;
      expect(
        tester
            .renderObject<RenderParagraph>(find.text('Rename'))
            .text
            .style!
            .color,
        page.text,
      );
      final panel = find.ancestor(
        of: find.text('Rename'),
        matching: find.byWidgetPredicate(
          (w) => w is Material && w.color != null,
        ),
      );
      expect(tester.widget<Material>(panel.first).color, page.panel);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
    }
  });

  testWidgets('a phone has no backdrop effect', (tester) async {
    await _open(
      tester,
      size: const Size(400, 800),
      theme: _spaces(Brightness.dark),
    );
    expect(_backdrop(tester), const TuiFillDecoration());
    await reduceTransparency.choose(true);
    addTearDown(() => reduceTransparency.value = false);
    await _settle(tester);
    expect(_backdrop(tester), const TuiFillDecoration());
  });

  testWidgets('Reduce transparency draws a flat backdrop', (tester) async {
    reduceTransparency.value = true;
    addTearDown(() => reduceTransparency.value = false);
    await _open(tester, theme: _spaces(Brightness.dark));
    expect(_backdrop(tester).gradient, isNull);
    expect(
      _backdrop(tester).color,
      _paint(Brightness.dark).gradient.colors.first,
    );
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('the switch is live', (tester) async {
    addTearDown(() => reduceTransparency.value = false);
    await _open(tester, theme: _spaces(Brightness.light));
    final tabs = tester.state(find.byType(TabsShell));
    expect(_backdrop(tester).gradient, isNotNull);

    await reduceTransparency.choose(true);
    await tester.pump();
    expect(_backdrop(tester).gradient, isNull);
    expect(_backdrop(tester).color, isNotNull);

    await reduceTransparency.choose(false);
    await tester.pump();
    expect(_backdrop(tester).gradient, isNotNull);
    expect(
      tester.state(find.byType(TabsShell)),
      same(tabs),
      reason: 'the tabs are not built anew',
    );
  });

  testWidgets('sidebar words keep 4.5:1 on every profile colour, in dark and '
      'light', (tester) async {
    reduceTransparency.value = true;
    addTearDown(() => reduceTransparency.value = false);
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(const SizedBox());
      await _open(tester, theme: _spaces(brightness));
      for (final colour in ProfileColour.values) {
        await profileStore.setLook(
          defaultProfileId,
          ProfileLook(preset: colour),
        );
        await _settle(tester);
        final fill = _backdrop(tester).color!;
        final p = _inSidebarColours(tester);
        for (final (name, ink) in [('text', p.text), ('dim', p.dim)]) {
          expect(
            tuiContrast(ink, fill, over: fill),
            greaterThanOrEqualTo(4.5),
            reason: '$name on ${colour.name}, ${brightness.name}',
          );
        }
      }
    }
  });

  testWidgets('a wide window has the sidebar beside the tabs, a narrow one a '
      'header over them and the modes under', (tester) async {
    final rig = await _open(tester);
    expect(rig.field, findsOneWidget);
    expect(rig.crumbs(tester), 'my box');
    expect(find.byTooltip('Home'), findsOneWidget, reason: 'the first tab');
    expect(find.byTooltip('Go to Home'), findsOneWidget);
    expect(find.byTooltip('Database'), findsNothing, reason: 'no mode icons');
    expect(find.byType(PhoneModeBar), findsNothing);

    tester.view.physicalSize = const Size(400, 800);
    await _settle(tester);
    // Still on Hosts, with the profile and the field over it.
    expect(find.byType(PhoneHeader), findsOneWidget);
    expect(rig.crumbs(tester), 'Personal › Home');
    expect(find.byType(HostsPage), findsOneWidget);
    expect(find.byType(HomeMode), findsNothing);
    expect(tester.widget<PhoneModeBar>(find.byType(PhoneModeBar)).mode, isNull);
    expect(_named('Tabs, 0 open'), findsOneWidget);
    expect(rig.controller.openPalette(), isTrue);
    await _settle(tester);
    expect(find.byKey(paletteKey), findsOneWidget);
  });

  testWidgets('beside the sidebar the strip draws no + and no bug button', (
    tester,
  ) async {
    final rig = await _open(tester);
    // No tab, one and two: the strip places the two buttons differently.
    for (var tabs = 0; tabs <= 2; tabs++) {
      if (tabs > 0) {
        await rig.shell(mine);
        await _settle(tester);
      }
      expect(find.byType(TabStrip), findsOneWidget);
      expect(_named('New tab'), findsNothing, reason: '$tabs tabs');
      expect(_named('Report a bug'), findsNothing, reason: '$tabs tabs');
    }
  }, variant: TargetPlatformVariant.all());

  testWidgets('a narrow desktop window still draws both', (tester) async {
    final rig = await _open(tester, size: const Size(600, 450));
    await rig.shell(mine);
    await _settle(tester);
    expect(_named('New tab'), findsOneWidget);
    expect(_named('Report a bug'), findsOneWidget);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('a tablet with the sidebar reports a bug from Settings', (
    tester,
  ) async {
    // The sidebar docked, and where there is no room for that, over the page.
    for (final size in const [Size(1200, 800), Size(720, 600)]) {
      await _open(tester, size: size);
      await settingsSection.choose('privacy');
      if (size.width < V2Shell.roomyFrom) {
        await _tap(tester, _named('Show sidebar'));
      }
      await _tap(tester, find.byTooltip('Settings'));
      final report = find.descendant(
        of: find.byType(SettingsPage),
        matching: find.text('Report a bug'),
      );
      await tester.ensureVisible(report);
      await _settle(tester);
      await _tap(tester, report);
      expect(find.byType(TuiDialog), findsOneWidget, reason: '$size');
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('a lone tab keeps its own width beside the sidebar, and '
      'stretches without one', (tester) async {
    final rig = await _open(tester);
    await rig.shell(mine);
    await _settle(tester);
    final strip = find.byType(TabStrip);
    final close = find.descendant(
      of: strip,
      matching: find.byWidgetPredicate(
        (w) => w is Tooltip && (w.message ?? '').startsWith('Close '),
      ),
    );
    expect(
      tester.getRect(close).right,
      lessThan(tester.getRect(strip).center.dx),
    );

    // Narrow, with + , the bug button and the panel's button after the tab.
    tester.view.physicalSize = const Size(700, 450);
    await _settle(tester);
    expect(
      tester.getRect(close).right,
      greaterThan(tester.getRect(strip).center.dx),
    );
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('a window of 600 is the phone layout, 720 has the sidebar', (
    tester,
  ) async {
    // The several-windows e2e phases once sized their windows 600 wide and
    // waited for a tab's ✕ after opening a host: on a phone the new tab can
    // stay unshown, the page stays, and no strip is over it. This keeps the
    // narrow path in view.
    await _open(tester, size: const Size(600, 450));
    expect(V2Shell.narrowBelow, 720);
    expect(find.byType(HomeMode), findsNothing);
    expect(find.byType(PhoneModeBar), findsOneWidget);
    expect(find.byType(HostsPage), findsOneWidget);

    tester.view.physicalSize = const Size(720, 450);
    await _settle(tester);
    // Beside the sidebar, the rail at this width, and no mode bar under.
    expect(find.byType(PhoneModeBar), findsNothing);
    expect(find.byType(HostsPage), findsOneWidget);
    expect(tester.getTopLeft(find.byType(TabsShell)).dx, greaterThan(0));
  });

  group('on a phone', () {
    const phone = Size(400, 800);
    Finder bar(String mode) => _named('$mode mode');
    final avatar = find.byKey(PhoneHeader.avatarKey);
    final home = find.byType(HomeMode);
    bool tabsShown(WidgetTester tester) =>
        find.byType(TabsShell).evaluate().isNotEmpty;
    Finder tabRow(String label) =>
        find.descendant(of: home, matching: find.text(label));

    Future<void> back(WidgetTester tester) async {
      await tester.binding.handlePopRoute();
      await _settle(tester);
    }

    testWidgets('back closes a drawer open over a tab before it leaves the '
        'tab', (tester) async {
      final rig = await _open(tester, size: phone);
      await rig.shell(mine);
      await _settle(tester);
      final page = tester
          .stateList<ScaffoldState>(find.byType(Scaffold))
          .singleWhere((scaffold) => scaffold.widget.endDrawer != null);
      page.openEndDrawer();
      await _settle(tester);

      await back(tester);
      expect(page.isEndDrawerOpen, isFalse);
      expect(find.byType(PhoneModeBar), findsNothing, reason: 'still the tab');

      await back(tester);
      expect(find.byType(PhoneModeBar), findsOneWidget);
    });

    testWidgets('a drawer that takes back for itself keeps it and its tab', (
      tester,
    ) async {
      var steps = 0;
      final key = GlobalKey<ScaffoldState>();
      final rig = await _open(
        tester,
        size: phone,
        child: Scaffold(
          key: key,
          endDrawer: Drawer(
            child: PopScope(
              canPop: false,
              onPopInvokedWithResult: (_, _) => steps++,
              child: const Text('a folder down'),
            ),
          ),
        ),
      );
      await rig.shell(mine);
      await _settle(tester);
      key.currentState!.openEndDrawer();
      await _settle(tester);

      await back(tester);
      expect(steps, 1);
      expect(key.currentState!.isEndDrawerOpen, isTrue);
      expect(find.byType(PhoneModeBar), findsNothing, reason: 'still the tab');
    });

    testWidgets('the bar swaps the mode screens, the count goes to Home, and '
        'back over Hosts is the system\'s', (tester) async {
      final rig = await _open(tester, size: phone);
      expect(tabsShown(tester), isTrue, reason: 'Hosts first');
      bool leaves() => tester
          .widget<PopScope<Object?>>(
            find
                .descendant(
                  of: find.byType(V2Shell),
                  matching: find.byWidgetPredicate((w) => w is PopScope),
                )
                .first,
          )
          .canPop;
      expect(leaves(), isTrue);

      await _tap(tester, bar('Git'));
      expect(tabsShown(tester), isFalse);
      expect(find.byKey(GitModeBody.bodyKey), findsOneWidget);
      await _tap(tester, bar('Files'));
      expect(find.byKey(FilesModeBody.bodyKey), findsOneWidget);
      await _tap(tester, _named('Tabs, 0 open'));
      expect(home, findsOneWidget);
      expect(
        tester.widget<PhoneModeBar>(find.byType(PhoneModeBar)).mode,
        SidebarMode.home,
      );
      // ⌘⇧F's way in, from a phone with a keyboard.
      expect(rig.controller.searchFiles(), isTrue);
      await _settle(tester);
      expect(find.byKey(FilesModeBody.bodyKey), findsOneWidget);

      // The Home page, from its own row, though it never stopped being the tab.
      await _tap(tester, bar('Home'));
      await _tap(tester, _inSidebar('Home'));
      expect(tabsShown(tester), isTrue);
      expect(find.byType(HostsPage), findsOneWidget);
    });

    testWidgets('a tab comes over the screen it was picked from, with all of '
        'it, and back uncovers that screen', (tester) async {
      final rig = await _open(tester, size: phone);
      await _tap(tester, bar('Database'));
      final tab = rig.database('orders');
      await _settle(tester);
      expect(tabsShown(tester), isTrue);
      expect(find.byType(PhoneModeBar), findsNothing);
      expect(find.byType(PhoneHeader), findsNothing);

      await back(tester);
      expect(tabsShown(tester), isFalse);
      expect(find.byKey(DatabaseModeBody.bodyKey), findsOneWidget);
      // The same tab asked for again, from Home.
      await _tap(tester, bar('Home'));
      await _tap(tester, tabRow('orders'));
      expect(tabsShown(tester), isTrue);

      // Closed, it leaves the screen it came over.
      await rig.tabs.close('db-${tab.hashCode}');
      rig.sessions.closeDb(tab);
      await _settle(tester);
      expect(tabsShown(tester), isFalse);
      expect(home, findsOneWidget);
    });

    testWidgets('a tab closed that no screen showed leaves the tabs up', (
      tester,
    ) async {
      final rig = await _open(tester, size: phone);
      final first = rig.database('first');
      final second = rig.database('second');
      await _settle(tester);
      // The second came while the tabs were up already.
      rig.sessions.closeDb(second);
      await _settle(tester);
      expect(tabsShown(tester), isTrue);
      expect(first, rig.sessions.dbTabs.single);
    });

    testWidgets('a mode body is told it is on a phone', (tester) async {
      await _open(tester, size: phone);
      await _tap(tester, bar('Home'));
      expect(ShellScope.phone(tester.element(home)), isTrue);
      tester.view.physicalSize = const Size(1200, 800);
      await _settle(tester);
      expect(ShellScope.phone(tester.element(find.byType(HomeList))), isFalse);
    });

    testWidgets('Hosts has no tab strip, and a tab has a bar in its place', (
      tester,
    ) async {
      final rig = await _open(tester, size: phone);
      final tabBar = find.byType(PhoneTabBar);
      expect(find.byType(PhoneModeBar), findsOneWidget);
      expect(tabBar, findsNothing);

      await rig.shell(mine);
      await _settle(tester);
      expect(tabBar, findsOneWidget);
      // Report a bug went to the profile sheet with the strip.
      expect(find.bySemanticsLabel('Report a bug'), findsNothing);

      await _tap(tester, _named('New tab'));
      expect(tabBar, findsNothing);
      // The strip is only hidden: the tab menus the pages open are its.
      expect(find.byType(TabStrip, skipOffstage: false), findsOneWidget);
    });

    testWidgets('the sheet reports a bug, which the strip did on Hosts', (
      tester,
    ) async {
      await _open(tester, size: phone);
      await _tap(tester, avatar);
      await _tap(tester, find.text('Report a bug'));
      expect(find.byType(TuiDialog), findsOneWidget);
      expect(find.text('New profile'), findsNothing);
    });

    testWidgets('a narrow desktop window keeps the strip on Hosts, its title '
        'bar', (tester) async {
      await _open(tester, size: phone);
      expect(find.byTooltip('New tab'), findsOneWidget);
    }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

    testWidgets('the sheet marks a profile whose agent waits', (tester) async {
      await _open(tester, size: phone);
      unawaited(
        showProfileSheet(
          tester.element(find.byType(PhoneHeader)),
          waiting: (id) => id == work,
          onDelete: (_) async {},
          onUpdates: () {},
          onReport: () {},
          onSettings: () {},
        ),
      );
      await _settle(tester);
      expect(find.byIcon(Icons.circle), findsOneWidget);
    });

    testWidgets('lists shells under Open tabs, having no strip beside', (
      tester,
    ) async {
      final rig = await _open(tester, size: phone);
      await rig.shell(mine);
      await _settle(tester);
      // A shell covers the header: back to the screen it came over.
      expect(find.byType(PhoneHeader), findsNothing);
      await back(tester);
      await _tap(tester, bar('Home'));
      expect(home, findsOneWidget);
      expect(tester.widget<HomeMode>(home).phone, isTrue);
      // The shell has its own line, so the Home row is not marked with it.
      expect(
        tester
            .widgetList<SidebarRow>(find.byType(SidebarRow))
            .where((row) => row.selected)
            .map((row) => row.label),
        ['my box'],
      );
      await _tap(tester, tabRow('my box').last);
      expect(tabsShown(tester), isTrue);
    });

    testWidgets('the keyboard takes the bar away and keeps the field of a mode '
        'above it', (tester) async {
      await _open(tester, size: phone);
      expect(find.byType(PhoneModeBar), findsOneWidget);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await _settle(tester);
      expect(find.byType(PhoneModeBar), findsNothing);
    });

    testWidgets('the tabs are not built anew as the header and the bar come '
        'and go', (tester) async {
      final rig = await _open(tester, size: phone);
      final tabs = find.byType(TabsShell, skipOffstage: false);
      final before = tester.state(tabs);
      // Hosts has both, a shell neither.
      await rig.shell(mine);
      await _settle(tester);
      expect(find.byType(PhoneHeader), findsNothing);
      expect(tester.state(tabs), same(before));
      // And both again on Hosts, which a wide window then does without.
      await _tap(tester, _named('New tab'));
      expect(find.byType(PhoneModeBar), findsOneWidget);
      tester.view.physicalSize = const Size(1200, 800);
      await _settle(tester);
      expect(find.byType(PhoneModeBar), findsNothing);
      expect(tester.state(tabs), same(before));
    });

    testWidgets('a window made narrow keeps what was looked at', (
      tester,
    ) async {
      final rig = await _open(tester);
      rig.database('orders');
      await _settle(tester);
      tester.view.physicalSize = phone;
      await _settle(tester);
      expect(tabsShown(tester), isTrue);
      expect(find.byType(PhoneHeader), findsNothing);
      // Hosts, by the bar's +, brings the header and the mode bar back.
      await _tap(tester, _named('New tab'));
      expect(find.byType(PhoneHeader), findsOneWidget);
      expect(find.byType(PhoneModeBar), findsOneWidget);
      expect(rig.crumbs(tester), 'Personal › Home');
      expect(_named('Tabs, 1 open'), findsOneWidget);
    });

    testWidgets('the avatar opens the profiles, which switch, rename and take '
        'a new one', (tester) async {
      final rig = await _open(tester, size: phone);
      await _tap(tester, avatar);
      expect(find.text('New profile'), findsOneWidget);
      await _tap(tester, find.text('Work'));
      expect(profileStore.activeId, work);

      await _tap(tester, avatar);
      await tester.longPress(find.text('Work'));
      await _settle(tester);
      await _tap(tester, find.text('Delete').last);
      await _tap(tester, find.text('Delete'));
      expect(rig.deleted, [work]);
      // The sheet is still up, with what is left.
      expect(find.text('Work'), findsNothing);
      await _tap(tester, find.text('New profile'));
      expect(
        find.text(
          'Hosts, SSH keys, known hosts and workspaces stay inside this profile.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('the sheet has Updates, with what is ready, and Settings', (
      tester,
    ) async {
      await _open(tester, size: phone);
      updateAvailable.value = const Update(
        version: '9.9.8',
        build: 1,
        path: 'a',
        size: 1,
        sha256: 'b',
      );
      addTearDown(() => updateAvailable.value = null);
      await _tap(tester, avatar);
      expect(find.text('9.9.8'), findsOneWidget);
      await _tap(tester, find.text('Updates'));
      expect(find.text('Version 9.9.8 is available'), findsOneWidget);
      await _tap(tester, find.text('Later'));
      expect(find.text('Version 9.9.8 is available'), findsNothing);

      await _tap(tester, avatar);
      // The sheet's, over the Hosts page's own shortcut.
      await _tap(tester, find.text('Settings').last);
      expect(find.byType(SettingsPage), findsOneWidget);
    });
  });

  testWidgets('with no host, Home says so and Add host opens the editor, and '
      'the host saved there takes the message away', (tester) async {
    final rig = await _open(tester, hosts: const []);
    expect(_inSidebar('No workspace yet'), findsOneWidget);
    await _tap(tester, _inSidebar('Add host'));
    expect(find.byType(HostEditPage), findsOneWidget);

    await rig.repository.upsert(mine);
    await _tap(tester, find.text('Cancel'));
    expect(find.byType(HostEditPage), findsNothing);
    expect(_inSidebar('No workspace yet'), findsNothing);
  });

  testWidgets('beside the strip there is no Open tabs: a shell is under '
      'Terminals, and Transfers is the strip\'s alone', (tester) async {
    final rig = await _open(tester);
    await rig.shell(mine);
    rig.sessions.showTransfers();
    await _settle(tester);
    expect(_inSidebar('Open tabs'), findsNothing);
    expect(_inSidebar('Transfers'), findsNothing);
    final shell = find.ancestor(
      of: _inSidebar('my box'),
      matching: find.byType(SidebarRow),
    );
    // Transfers joins the strip without taking the screen.
    expect(tester.widget<SidebarRow>(shell).selected, isTrue);
    expect(rig.crumbs(tester), 'my box');
  });

  testWidgets('each profile keeps its own tabs: switching closes nothing and '
      'comes back to the tab it was on', (tester) async {
    final rig = await _open(tester);
    rig.database('mine-db');
    rig.database('second-db');
    rig.sessions.select(null, db: rig.sessions.dbTabs.first);
    await _settle(tester);

    await _tap(tester, _named('Profile Work'));
    expect(profileStore.activeId, work);
    expect(_inSidebar('mine-db'), findsNothing);
    expect(find.text('mine-db'), findsNothing, reason: 'nor on the strip');
    expect(rig.sessions.activeDb, isNull, reason: 'Work has no tab yet');
    expect(rig.sessions.dbTabs, hasLength(2), reason: 'nothing closed');
    await rig.shell(theirs);
    rig.database('work-db', profile: work);
    await _settle(tester);
    expect(rig.crumbs(tester), 'work box');

    await _tap(tester, _named('Profile Personal'));
    expect(rig.sessions.activeDb?.db.id, 'mine-db');
    expect(_inSidebar('work-db'), findsNothing);
    expect(rig.crumbs(tester), 'my box');

    await _tap(tester, _named('Profile Work'));
    expect(rig.sessions.activeDb?.db.id, 'work-db');
  });

  testWidgets("opening another profile's tab brings its profile, and closing a "
      "profile's last tab stays in it", (tester) async {
    final rig = await _open(tester);
    rig.database('mine-db');
    await _settle(tester);

    // As a link or a notification does.
    await rig.shell(theirs);
    await _settle(tester);
    expect(profileStore.activeId, work);

    final work1 = rig.database('work-db', profile: work);
    await _settle(tester);
    rig.sessions.closeDb(work1);
    await rig.sessions.close(rig.sessions.sessions.single.id);
    await _settle(tester);
    expect(profileStore.activeId, work, reason: 'closing is not switching');
    expect(rig.sessions.activeDb, isNull);
    expect(rig.sessions.dbTabs, hasLength(1));
  });

  testWidgets('a tab dragged in one profile leaves the other order be', (
    tester,
  ) async {
    final rig = await _open(tester);
    rig.database('mine-db');
    rig.database('work-a', profile: work);
    rig.database('work-b', profile: work);
    await _settle(tester);
    expect(profileStore.activeId, work);
    rig.sessions.setTabOrder(['db:work-b', 'db:work-a', 'db:mine-db']);
    await _settle(tester);
    expect(
      [for (final tab in shellTabs(rig.sessions)) tab.label],
      ['work-b', 'work-a'],
    );
    final strip = tester.widget<TabStrip>(find.byType(TabStrip));
    strip.onReorder!([
      for (final tab in rig.sessions.dbTabs.skip(1)) 'database:${tab.id}',
    ]);
    expect(rig.sessions.tabOrder, hasLength(3));
    expect(rig.sessions.tabOrder.last, 'db:mine-db');
  });

  testWidgets('no row of mode icons; a hidden sidebar leaves a 6 px frame and '
      'the strip\'s button, and no rail', (tester) async {
    await _open(tester);
    expect(_named('Files'), findsNothing);
    expect(_named('Git'), findsNothing);
    expect(_named('Database'), findsNothing);
    expect(find.byType(HomeMode), findsOneWidget);
    expect(tester.getTopLeft(find.byType(TabsShell)).dx, V2Shell.width);
    // The button is the strip's own, ahead of its tabs.
    expect(
      find.descendant(
        of: find.byType(TabStrip),
        matching: _named('Hide sidebar'),
      ),
      findsOneWidget,
    );
    // Its glyph has the bar on the left, the sidebar's side.
    expect(_mirrored(tester, 'Hide sidebar'), isTrue);

    await _tap(tester, _named('Hide sidebar'));
    expect(find.byType(PlaceField), findsNothing);
    expect(find.byType(ProfileDots), findsNothing);
    expect(
      tester.getRect(find.byType(TabsShell)),
      const Rect.fromLTRB(6, 6, 1194, 794),
    );
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(V2Shell.collapsedKey), isTrue);
    expect(
      tester.getTopLeft(_named('Show sidebar')).dx,
      lessThan(tester.getTopLeft(find.byTooltip('Home')).dx),
    );

    await _tap(tester, _named('Show sidebar'));
    expect(prefs.getBool(V2Shell.collapsedKey), isFalse);
    expect(find.byType(PlaceField), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a pointer at the left edge brings the hidden sidebar over the '
      'page, a menu keeps it, and the page takes it away', (tester) async {
    await _open(tester, prefs: {V2Shell.collapsedKey: true});
    expect(find.byType(PlaceField), findsNothing);
    final tabs = tester.state(find.byType(TabsShell));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(600, 400));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(const Offset(2, 400));
    await _settle(tester);
    expect(tester.getTopLeft(find.byType(PlaceField)).dx, 16);
    // Over the page, which keeps its place and is not built anew.
    expect(tester.getTopLeft(find.byType(TabsShell)).dx, 6);
    expect(tester.state(find.byType(TabsShell)), same(tabs));
    // It floats in the on-colour set too.
    expect(_inSidebarColours(tester).text, _paint(Brightness.light).ink);

    // A menu of its own, out over the page.
    await tester.tapAt(
      tester.getCenter(_named('Profile Work')),
      buttons: kSecondaryButton,
      kind: PointerDeviceKind.mouse,
    );
    await _settle(tester);
    await mouse.moveTo(const Offset(700, 300));
    await _settle(tester);
    expect(find.byType(PlaceField), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);

    await mouse.moveTo(const Offset(200, 400));
    await _settle(tester);
    expect(find.byType(PlaceField), findsOneWidget);
    await mouse.moveTo(const Offset(600, 400));
    await _settle(tester);
    expect(find.byType(PlaceField), findsNothing);

    // Escape takes it too.
    await mouse.moveTo(const Offset(2, 400));
    await _settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(find.byType(PlaceField), findsNothing);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(V2Shell.collapsedKey), isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('the sidebar over the page slides in from the window\'s edge '
      'as it fades in, the page where it was', (tester) async {
    await _open(tester, prefs: {V2Shell.collapsedKey: true});
    final tabs = tester.state(find.byType(TabsShell));
    final page = tester.getRect(find.byType(TabsShell));
    Layer? fade() => tester
        .renderObject(
          find.ancestor(of: _floatingCard, matching: find.byType(TuiFade)),
        )
        .debugLayer;
    final mouse = await _mouse(tester);
    await mouse.moveTo(const Offset(2, 400));
    await tester.pump();
    var left = _floatingLeft(tester);
    var opacity = _floatingOpacity(tester);
    // Behind the window's edge, and clear.
    expect(left, lessThanOrEqualTo(-V2Shell.width));
    expect(opacity, 0);
    for (var ms = 15; ms <= 150; ms += 15) {
      await tester.pump(const Duration(milliseconds: 15));
      expect(_floatingLeft(tester), greaterThanOrEqualTo(left), reason: '$ms');
      expect(
        _floatingOpacity(tester),
        greaterThanOrEqualTo(opacity),
        reason: '$ms',
      );
      left = _floatingLeft(tester);
      opacity = _floatingOpacity(tester);
      if (ms == 75) {
        expect(left, inExclusiveRange(-V2Shell.width, 6));
        expect(opacity, inExclusiveRange(0, 1));
        // Faded in a layer only on the way.
        expect(fade(), isA<OpacityLayer>());
      }
      expect(tester.getRect(find.byType(TabsShell)), page);
    }
    expect(left, 6);
    expect(opacity, 1);
    // There, it is drawn with no layer of its own, and nothing more is drawn.
    await _settle(tester);
    expect(fade(), isNull);
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.state(find.byType(TabsShell)), same(tabs));
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a slide over the page does not paint the page again on every '
      'frame', (tester) async {
    await _open(tester, prefs: {V2Shell.collapsedKey: true});
    final page = tester.renderObject(find.byType(TabsShell));
    var paints = 0;
    addTearDown(() => debugOnProfilePaint = null);
    final mouse = await _mouse(tester);
    for (final x in [2.0, 600.0]) {
      paints = 0;
      debugOnProfilePaint = (object) {
        if (identical(object, page)) paints++;
      };
      await mouse.moveTo(Offset(x, 400));
      for (var frame = 0; frame < 12; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      debugOnProfilePaint = null;
      // The frames that bring and take it, not the ten on the way.
      expect(paints, lessThanOrEqualTo(3), reason: 'pointer at $x');
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a sidebar leaving fades out on its way, takes no clicks, and '
      'is gone', (tester) async {
    var clicks = 0;
    await _open(
      tester,
      prefs: {V2Shell.collapsedKey: true},
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (_) => clicks++,
        child: const SizedBox.expand(),
      ),
    );
    final mouse = await _mouse(tester);
    await mouse.moveTo(const Offset(2, 400));
    await _settle(tester);
    await tester.tapAt(const Offset(100, 400));
    expect(clicks, 0);

    await mouse.moveTo(const Offset(600, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(_floatingLeft(tester), inExclusiveRange(-V2Shell.width, 6));
    expect(_floatingOpacity(tester), inExclusiveRange(0, 1));
    await tester.tapAt(const Offset(100, 400));
    expect(clicks, 1);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byType(PlaceField), findsNothing);
    await _settle(tester);
    expect(tester.binding.hasScheduledFrame, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a sidebar leaving is gone for a screen reader at once', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _open(tester, prefs: {V2Shell.collapsedKey: true});
    final mouse = await _mouse(tester);
    await mouse.moveTo(const Offset(2, 400));
    await _settle(tester);
    for (final label in ['Search Ctrl+K', 'Settings']) {
      expect(find.semantics.byLabel(label), findsOne, reason: label);
    }

    await mouse.moveTo(const Offset(600, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(PlaceField), findsOneWidget, reason: 'still on its way');
    for (final label in ['Search Ctrl+K', 'Settings']) {
      expect(find.semantics.byLabel(label), findsNothing, reason: label);
    }

    // Turned round, it is there to be read again.
    await mouse.moveTo(const Offset(2, 400));
    await _settle(tester);
    expect(find.semantics.byLabel('Settings'), findsOne);
    handle.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a database picked for while the sidebar leaves brings it back, '
      'the menu where the field comes to rest', (tester) async {
    final rig = await _open(tester, prefs: {V2Shell.collapsedKey: true});
    await saveDatabases(const [
      DbConnection(
        id: 'orders',
        kind: DbKind.redis,
        hostId: 'mine',
        port: 6379,
        name: 'orders',
      ),
    ]);
    final row = find.widgetWithText(TuiMenuRow, 'orders · redis');
    final mouse = await _mouse(tester);
    await mouse.moveTo(const Offset(2, 400));
    await _settle(tester);
    rig.controller.pickDatabase();
    await _settle(tester);
    final atRest = tester.getTopLeft(row);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(row, findsNothing);
    expect(find.byType(PlaceField), findsOneWidget);

    await mouse.moveTo(const Offset(600, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getTopLeft(find.byType(PlaceField)).dx, lessThan(16));
    rig.controller.pickDatabase();
    await _settle(tester);
    expect(tester.getTopLeft(row), atRest);
    expect(tester.getTopLeft(find.byType(PlaceField)).dx, 16);

    // The field the menu hangs from is still there for its rows.
    await _tap(tester, find.text('Add connection…'));
    expect(find.byType(Dialog), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a list of databases read after the slide still opens its menu '
      'under the field', (tester) async {
    // The first read of the list, held from before the sidebar asks for it.
    final read = Completer<void>();
    final rig = await _open(
      tester,
      hold: read,
      prefs: {
        V2Shell.collapsedKey: true,
        'sshbox.databases.v1': jsonEncode([
          const DbConnection(
            id: 'orders',
            kind: DbKind.redis,
            hostId: 'mine',
            port: 6379,
            name: 'orders',
          ).toJson(),
        ]),
      },
    );
    final row = find.widgetWithText(TuiMenuRow, 'orders · redis');
    final mouse = await _mouse(tester);
    await mouse.moveTo(const Offset(2, 400));
    await _settle(tester);
    await mouse.moveTo(const Offset(600, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    rig.controller.pickDatabase();
    await _settle(tester);
    expect(tester.getTopLeft(find.byType(PlaceField)).dx, 16);
    expect(row, findsNothing);
    read.complete();
    await _settle(tester);
    final late = tester.getTopLeft(row);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    rig.controller.pickDatabase();
    await _settle(tester);
    expect(late, tester.getTopLeft(row));
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a sidebar turned round half-way goes on from where it is', (
    tester,
  ) async {
    await _open(tester, prefs: {V2Shell.collapsedKey: true});
    final tabs = tester.state(find.byType(TabsShell));
    final page = tester.getRect(find.byType(TabsShell));
    final mouse = await _mouse(tester);
    await mouse.moveTo(const Offset(2, 400));
    await _settle(tester);
    await mouse.moveTo(const Offset(600, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final left = _floatingLeft(tester);
    final opacity = _floatingOpacity(tester);
    expect(left, inExclusiveRange(-V2Shell.width, 0));

    await mouse.moveTo(const Offset(2, 400));
    await tester.pump();
    expect(_floatingLeft(tester), left);
    expect(_floatingOpacity(tester), opacity);
    await tester.pump(const Duration(milliseconds: 16));
    expect(_floatingLeft(tester), greaterThan(left));
    await tester.pump(const Duration(milliseconds: 150));
    expect(_floatingLeft(tester), 6);
    expect(tester.getRect(find.byType(TabsShell)), page);
    expect(tester.state(find.byType(TabsShell)), same(tabs));
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('with animations off the sidebar over the page is there, and '
      'gone, in one frame', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await _open(tester, prefs: {V2Shell.collapsedKey: true});
    final mouse = await _mouse(tester);
    await mouse.moveTo(const Offset(2, 400));
    await tester.pump();
    expect(_floatingLeft(tester), 6);
    expect(_floatingOpacity(tester), 1);
    await mouse.moveTo(const Offset(600, 400));
    await tester.pump();
    expect(find.byType(PlaceField), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a window made narrow drops the sidebar over the page at once', (
    tester,
  ) async {
    tabLayout.value = TabLayout.vertical;
    addTearDown(() => tabLayout.value = TabLayout.horizontal);
    await _open(tester, prefs: {V2Shell.collapsedKey: true});
    final mouse = await _mouse(tester);
    await mouse.moveTo(const Offset(2, 400));
    await _settle(tester);
    expect(find.byType(PlaceField), findsOneWidget);
    tester.view.physicalSize = const Size(600, 800);
    await tester.pump();
    expect(find.byType(PlaceField), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('docking the sidebar while it floats never shows two', (
    tester,
  ) async {
    final rig = await _open(tester, prefs: {V2Shell.collapsedKey: true});
    final mouse = await _mouse(tester);
    await mouse.moveTo(const Offset(2, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    rig.controller.toggleSidebar();
    await tester.pump();
    expect(find.byType(PlaceField), findsOneWidget);
    expect(find.byType(TuiSlideOver), findsNothing);
    expect(tester.getTopLeft(find.byType(TabsShell)).dx, V2Shell.width);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('the picker opened with the sidebar hidden stands under the '
      'field where the sidebar comes to rest', (tester) async {
    final rig = await _open(tester, prefs: {V2Shell.collapsedKey: true});
    expect(rig.controller.openPicker(), isTrue);
    await _settle(tester);
    final field = tester.getRect(find.byType(PlaceField));
    expect(
      tester.getTopLeft(find.byKey(machinePickerKey)),
      Offset(field.left, field.bottom + 6),
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets(
    'a tablet\'s drawer slides the same way, its scrim fading along',
    (tester) async {
      await _open(tester, prefs: {V2Shell.dockedKey: false}, atHome: true);
      await tester.tap(_named('Show sidebar'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 75));
      double scrim() => tester
          .widget<TuiFade>(
            find.ancestor(
              of: find.bySemanticsLabel('Close the sidebar'),
              matching: find.byType(TuiFade),
            ),
          )
          .opacity;
      expect(_floatingLeft(tester), inExclusiveRange(-V2Shell.width, 0));
      expect(scrim(), _floatingOpacity(tester));
      expect(scrim(), inExclusiveRange(0, 1));
      await _settle(tester);
      expect(_floatingLeft(tester), 0);
      expect(scrim(), 1);
    },
  );

  testWidgets('half-way through its slide the sidebar shows the piece of the '
      'window\'s look under it', (tester) async {
    // Under the rows and over the foot, where nothing is written.
    final bare = [
      for (final x in [20.0, 60.0, 100.0])
        for (final y in [480.0, 540.0, 600.0]) Offset(x, y),
    ];
    await _open(tester, theme: _spaces(Brightness.dark), atHome: true);
    await profileStore.setLook(
      defaultProfileId,
      ProfileLook(strength: 1, grain: 0).add().add(),
      save: false,
    );
    await _settle(tester);
    final window = await _drawn(tester);
    final beside = [for (final at in bare) _colourAt(tester, window, at)];
    await _tap(tester, _named('Hide sidebar'));
    final mouse = await _mouse(tester);
    await mouse.moveTo(const Offset(2, 400));
    await tester.pump();
    // Half the way in, at this time of an ease-out cubic.
    await tester.pump(const Duration(milliseconds: 31));
    final left = _floatingLeft(tester);
    expect(left, closeTo(6 - (V2Shell.width + 6) / 2, 8));

    // The card's own picture, without its fade.
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find
          .descendant(of: _floatingCard, matching: find.byType(RepaintBoundary))
          .first,
    );
    final card = (await tester.runAsync(() async {
      final image = await boundary.toImage();
      final bytes = (await image.toByteData())!;
      final size = (image.width, bytes);
      image.dispose();
      return size;
    }))!;
    final at = tester.getTopLeft(_floatingCard);
    for (final (i, place) in bare.indexed) {
      final local = place - at;
      final byte = (local.dy.round() * card.$1 + local.dx.round()) * 4;
      for (var channel = 0; channel < 3; channel++) {
        expect(
          card.$2.getUint8(byte + channel),
          closeTo(beside[i][channel], 2),
          reason: 'at $place',
        );
      }
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('a Mac\'s window buttons go with the sidebar and come with it, '
      'to where it has its top row', (tester) async {
    final asked = _lightsAsked(tester);
    await _open(tester);
    // Docked, where the window starts with them: the search and the sidebar's
    // top row are on their line, the path field as far under it as before.
    expect(asked, isEmpty);
    expect(tester.getCenter(_search).dy, lightsInSidebar.dy);
    expect(
      tester.getTopLeft(find.byType(PlaceField)).dy -
          tester.getBottomLeft(_search).dy,
      12,
    );

    await _tap(tester, _named('Hide sidebar'));
    expect(asked, [(false, _inStrip)]);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(600, 400));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(const Offset(2, 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    expect(asked, [(false, _inStrip)], reason: 'still on its way in');
    await _settle(tester);
    expect(asked, [(false, _inStrip), (true, _overCard)]);
    // As far into the card as they are into the docked sidebar, and on the
    // line of its top row.
    expect(_overCard - tester.getTopLeft(_floatingCard), lightsInSidebar);
    expect(tester.getCenter(_search).dy, _overCard.dy);
    await mouse.moveTo(const Offset(600, 400));
    await tester.pump();
    expect(find.byType(PlaceField), findsOneWidget, reason: 'still leaving');
    expect(asked.last, (false, _inStrip));
    await _settle(tester);
    expect(asked, hasLength(3));
    // A page pushed over the shell has no sidebar to carry them: they show,
    // in the band it keeps clear of.
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    unawaited(
      navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold())),
    );
    await tester.pumpAndSettle();
    expect(asked.last, (true, lightsInBand));
    navigator.pop();
    await tester.pumpAndSettle();
    expect(asked.last, (false, _inStrip));
    // A window going leaves them as it found them.
    await tester.pumpWidget(const SizedBox());
    expect(asked.last, (true, lightsInSidebar));
    expect(asked, hasLength(6));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a Mac window too narrow for the sidebar keeps its buttons, '
      'in the middle of the strip, which leaves them room', (tester) async {
    final asked = _lightsAsked(tester);
    titleBar.value = (inset: 94, height: 40);
    addTearDown(() => titleBar.value = (inset: 0, height: 0));
    await _open(tester, size: const Size(720, 450));

    Future<void> resize(double width) async {
      tester.view.physicalSize = Size(width, 450);
      await _settle(tester);
    }

    // Where the strip's first button starts.
    double first(String label) => tester.getTopLeft(_named(label)).dx;

    // Hidden for want of room, so nothing takes the buttons away.
    expect(find.byType(PlaceField), findsNothing);
    expect(asked, [(true, _inStrip)]);
    expect(tester.getCenter(_named('Show sidebar')).dy, _inStrip.dy);
    expect(first('Show sidebar'), greaterThanOrEqualTo(94));

    await resize(1200);
    expect(asked.last, (true, lightsInSidebar));
    expect(first('Hide sidebar'), greaterThanOrEqualTo(V2Shell.width));
    await _tap(tester, _named('Hide sidebar'));
    expect(asked.last, (false, _inStrip));
    expect(first('Show sidebar'), lessThan(94));

    // Put away, then made narrow: the window needs its buttons back.
    await resize(720);
    expect(asked.last, (true, _inStrip));
    expect(first('Show sidebar'), greaterThanOrEqualTo(94));
    await resize(1200);
    expect(asked.last, (false, _inStrip));
    expect(first('Show sidebar'), lessThan(94));

    // Full screen has no buttons to leave room for.
    await resize(720);
    titleBar.value = (inset: 0, height: 0);
    await _settle(tester);
    expect(first('Show sidebar'), lessThan(94));
    titleBar.value = (inset: 94, height: 40);

    // With no frame round the page, they are in the middle of the band.
    await resize(600);
    expect(asked.last, (true, lightsInBand));
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a narrow Mac window\'s sidebar over the page has its top row on '
      'the buttons\' line, not under the band', (tester) async {
    final asked = _lightsAsked(tester);
    titleBar.value = (inset: 94, height: 40);
    addTearDown(() => titleBar.value = (inset: 0, height: 0));
    await tabLayout.choose(TabLayout.vertical);
    addTearDown(() => tabLayout.choose(TabLayout.horizontal));
    await _open(tester, size: const Size(600, 500));
    // As the app gives every page the band as its top padding.
    tester.view.padding = const FakeViewPadding(top: 40);
    await _settle(tester);
    await _tap(tester, _named('Show sidebar'));
    expect(asked.last, (true, _overCard));
    expect(tester.getCenter(_search).dy, _overCard.dy);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a tablet\'s sidebar opens over the page: a tap beside it, '
      'Escape, back and a row opened close it', (tester) async {
    await _open(tester, prefs: {V2Shell.dockedKey: false}, atHome: true);
    expect(find.byType(PlaceField), findsNothing);
    final page = tester.getRect(find.byType(TabsShell));
    expect(page, const Rect.fromLTRB(6, 6, 1194, 794));

    Future<void> openIt() async {
      await _tap(tester, _named('Show sidebar'));
      expect(find.byType(PlaceField), findsOneWidget);
      // Over the page, which keeps its place.
      expect(tester.getRect(find.byType(TabsShell)), page);
    }

    await openIt();
    await tester.tapAt(const Offset(800, 400));
    await _settle(tester);
    expect(find.byType(PlaceField), findsNothing);

    await openIt();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(find.byType(PlaceField), findsNothing);

    await openIt();
    await tester.binding.handlePopRoute();
    await _settle(tester);
    expect(find.byType(PlaceField), findsNothing);

    // A row that opens a tab: the gear's Settings.
    await openIt();
    await _tap(tester, find.byTooltip('Settings'));
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byType(PlaceField), findsNothing);
  });

  testWidgets('a tablet with room keeps the sidebar docked, and remembers', (
    tester,
  ) async {
    await _open(tester, prefs: {V2Shell.dockedKey: false}, atHome: true);
    final prefs = await SharedPreferences.getInstance();
    await _tap(tester, _named('Show sidebar'));
    expect(_mirrored(tester, 'Keep the sidebar open'), isTrue);
    await _tap(tester, _named('Keep the sidebar open'));
    expect(prefs.getBool(V2Shell.dockedKey), isTrue);
    expect(tester.getTopLeft(find.byType(TabsShell)).dx, V2Shell.width);
    expect(_named('Keep the sidebar open'), findsNothing);

    // Under the width for it, over the page again; docked with room.
    tester.view.physicalSize = const Size(800, 800);
    await _settle(tester);
    expect(find.byType(PlaceField), findsNothing);
    await _tap(tester, _named('Show sidebar'));
    expect(find.byType(PlaceField), findsOneWidget);
    expect(_named('Keep the sidebar open'), findsNothing);
    tester.view.physicalSize = const Size(1200, 800);
    await _settle(tester);
    expect(tester.getTopLeft(find.byType(TabsShell)).dx, V2Shell.width);

    await _tap(tester, _named('Hide sidebar'));
    expect(prefs.getBool(V2Shell.dockedKey), isFalse);
    expect(find.byType(PlaceField), findsNothing);
  });

  testWidgets('⌘⇧F opens Files with the sidebar hidden too', (tester) async {
    final rig = await _open(tester, prefs: {V2Shell.collapsedKey: true});
    aTabBeside(rig.sessions, mine);
    await _settle(tester);
    expect(rig.controller.searchFiles(), isTrue);
    await _settle(tester);
    expect(find.byKey(FilesModeBody.bodyKey), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

  testWidgets('the palette narrows by every word, moves with the arrows and '
      'goes with Enter', (tester) async {
    final rig = await _open(tester, prefs: _saved);
    rig.database('orders');
    await _settle(tester);
    rig.sessions.select(null);
    await _settle(tester);

    await rig.palette(tester);
    Finder inPalette(String text) =>
        find.descendant(of: find.byType(Dialog), matching: find.text(text));
    // A line by its label: a database's line says its host too.
    Finder line(String label) => find.descendant(
      of: find.byType(Dialog),
      matching: find.byWidgetPredicate(
        (w) =>
            w is SidebarRow && w.label == label && w.icon == Icons.dns_outlined,
      ),
    );
    expect(inPalette('orders'), findsOneWidget);
    expect(line('my box'), findsOneWidget);
    expect(inPalette('work box'), findsNothing, reason: "Personal's alone");
    expect(inPalette('Open Settings'), findsOneWidget);
    expect(inPalette('Ctrl+,'), findsOneWidget);
    expect(
      inPalette('New profile'),
      findsNothing,
      reason: 'the rest of the commands wait to be typed for',
    );

    await tester.enterText(find.byType(TextField), 'box 10.0');
    await _settle(tester);
    expect(inPalette('orders'), findsNothing);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(rig.opened, ['mine']);
    expect(find.byType(Dialog), findsNothing);

    // Two modes match: the second down, and back up and round. Files is
    // beside a tab alone.
    aTabBeside(rig.sessions, mine);
    await _settle(tester);
    await rig.palette(tester);
    await tester.enterText(find.byType(TextField), 'mode git');
    await tester.enterText(find.byType(TextField), 'mode');
    await _settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(find.byKey(FilesModeBody.bodyKey), findsOneWidget);
  });

  testWidgets('the palette shows a tab, switches profile, adds a host and '
      'opens Settings', (tester) async {
    final rig = await _open(tester, prefs: _saved);
    rig.database('orders');
    await _settle(tester);
    rig.sessions.select(null);
    await _settle(tester);
    Future<void> pick(String text) async {
      expect(rig.controller.openPalette(), isTrue);
      await _settle(tester);
      await tester.enterText(find.byType(TextField), text);
      await _settle(tester);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
    }

    await pick('orders');
    expect(rig.sessions.activeDb?.db.id, 'orders');
    await pick('dashboard');
    expect(rig.sessions.activeDb, isNull);
    await pick('switch work');
    expect(profileStore.activeId, work);
    await pick('New profile');
    expect(find.widgetWithText(TuiField, 'Name'), findsWidgets);
    await _tap(tester, find.bySemanticsLabel('Cancel'));
    await pick('Add host');
    expect(find.byType(HostEditPage), findsOneWidget);
    await _tap(tester, find.text('Cancel'));
    await pick('Settings');
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('the palette marks what was typed, says when nothing matches, '
      'and esc closes it', (tester) async {
    // A phone's, whose field is the palette's own.
    final rig = await _open(tester, size: const Size(400, 800));
    bool focused() =>
        tester.widget<Breadcrumb>(find.byType(Breadcrumb)).focused;
    expect(focused(), isFalse);
    await _tap(tester, rig.field);
    expect(focused(), isTrue);
    final typed = find.descendant(
      of: find.byKey(paletteKey),
      matching: find.byType(TextField),
    );

    await tester.enterText(typed, 'Y BO');
    await _settle(tester);
    final label = tester.widget<Text>(
      find
          .descendant(of: find.byKey(paletteKey), matching: find.text('my box'))
          .first,
    );
    expect(
      [
        for (final span in (label.textSpan! as TextSpan).children!)
          ((span as TextSpan).text, span.style?.fontWeight),
      ],
      [
        ('m', null),
        ('y', FontWeight.w700),
        (' ', null),
        ('bo', FontWeight.w700),
        ('x', null),
      ],
    );

    await tester.enterText(typed, 'zzz');
    await _settle(tester);
    expect(find.text("No results for 'zzz'"), findsOneWidget);
    // Nothing to move over or go to.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(find.byKey(paletteKey), findsOneWidget);

    await _tap(tester, _named('Close'));
    expect(find.byKey(paletteKey), findsNothing);
    expect(focused(), isFalse);
    expect(rig.opened, isEmpty);
  });

  testWidgets('asked for twice at once, it is one palette', (tester) async {
    final rig = await _open(tester);
    expect(rig.controller.openPalette(), isTrue);
    expect(rig.controller.openPalette(), isTrue);
    await _settle(tester);
    expect(find.byKey(paletteKey), findsOneWidget);
  });

  testWidgets('the pointer picks the palette\'s one lit line, and the '
      'arrows go on from it', (tester) async {
    final rig = await _open(tester);
    await rig.palette(tester);
    await tester.enterText(find.byType(TextField), 'o');
    await _settle(tester);
    final lines = find.descendant(
      of: find.byKey(paletteKey),
      matching: find.byType(SidebarRow),
    );
    List<int> lit() => [
      for (var i = 0; i < lines.evaluate().length; i++)
        if (tester.widget<SidebarRow>(lines.at(i)).selected) i,
    ];
    final selection = TermulThemeData.of(tester.element(lines.first))
        .palette
        .selection;
    final washed = selection.withValues(alpha: selection.a / 2);
    int washes(int i) => fills(
      tester,
      find
          .descendant(of: lines.at(i), matching: find.byType(ConstrainedBox))
          .first,
      washed,
    );
    expect(lit(), [0]);
    final mouse = await mouseAt(tester, Offset.zero);
    await mouse.moveTo(tester.getCenter(lines.at(1)));
    await _settle(tester);
    expect(lit(), [1]);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await _settle(tester);
    expect(lit(), [2]);
    // The pointer is still over the second line: no wash of its own.
    expect(washes(1), 0);
  });

  testWidgets('the arrows keep the picked line in sight', (tester) async {
    final rig = await _open(tester, size: const Size(1200, 360));
    await rig.palette(tester);
    await tester.enterText(find.byType(TextField), 'o');
    await _settle(tester);
    final list = find.descendant(
      of: find.byKey(paletteKey),
      matching: find.byType(SingleChildScrollView),
    );
    double at() => Scrollable.of(
      tester.element(
        find.descendant(of: list, matching: find.text('COMMANDS')),
      ),
    ).position.pixels;
    expect(at(), 0);
    // Round to the last line.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await _settle(tester);
    expect(at(), greaterThan(0));
  });

  testWidgets('a downloaded update restarts from the card by the icon', (
    tester,
  ) async {
    await _open(tester);
    final updates = _Updates();
    const update = Update(
      version: '9.9.9',
      build: 999,
      path: 'x',
      size: 1,
      sha256: 'x',
    );
    updateAvailable.value = update;
    addTearDown(() {
      updateAvailable.value = null;
      updateDownload.value = null;
    });
    startDownload(update, updates);
    await _settle(tester);

    Future<void> restart() async {
      await _tap(tester, _named('Update 9.9.9').first);
      expect(find.text('Version 9.9.9 is ready'), findsOneWidget);
      expect(find.text('Restart to finish updating.'), findsOneWidget);
      await _tap(tester, _named('Restart to update'));
    }

    updates.fails = const UpdateException('The disk is full.');
    await restart();
    expect(
      find.text('The disk is full. It is in your Downloads instead.'),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 10));
    await _settle(tester);

    // A copy that cannot be replaced is left to the dialog to explain.
    updates
      ..fails = null
      ..refusal = 'Cannot replace itself.';
    startDownload(update, updates);
    await _settle(tester);
    await _tap(tester, _named('Update 9.9.9').first);
    expect(find.text('Version 9.9.9 is available'), findsOneWidget);
    await _tap(tester, _named('Later'));

    updates.refusal = null;
    startDownload(update, updates);
    await _settle(tester);
    await restart();
    expect(updates.installed, ['/nowhere/jeansh']);
  });

  testWidgets('a tap on a line of the palette goes there', (tester) async {
    final rig = await _open(tester);
    await rig.palette(tester);
    await _tap(
      tester,
      find.descendant(of: find.byType(Dialog), matching: find.text('my box')),
    );
    expect(rig.opened, ['mine']);
    expect(find.byType(Dialog), findsNothing);
  });

  group('a toast keeps to the page, not the sidebar', () {
    /// A toast that stays up, long enough to be a wide one.
    void say(WidgetTester tester) => showToast(
      tester.element(find.byType(V2Shell)),
      'Not found: /tmp/a-path-long-enough-to-make-the-card-wide/ghost',
      duration: const Duration(minutes: 5),
    );

    Rect card(WidgetTester tester) =>
        tester.getRect(find.byType(TuiToastCard).first);

    testWidgets('beside the sidebar it starts right of it, centred in the '
        'rest, and Settings\' search is still reachable', (tester) async {
      await _open(tester, size: const Size(1280, 720), toasts: true);
      say(tester);
      await _settle(tester);
      expect(card(tester).left, greaterThanOrEqualTo(V2Shell.width));
      expect(card(tester).center.dx, closeTo((1280 + V2Shell.width) / 2, 1));
      // The toast's own width is four fifths of what is left.
      expect(card(tester).width, closeTo((1280 - V2Shell.width) * 0.8, 1));

      await _tap(tester, _named('Settings'));
      final search = find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.hintText == 'Search settings',
      );
      expect(card(tester).overlaps(tester.getRect(search)), isFalse);
      expect(search.hitTestable(), findsOneWidget);
    });

    testWidgets('with the sidebar hidden it is centred in the window', (
      tester,
    ) async {
      await _open(
        tester,
        size: const Size(1280, 720),
        prefs: {V2Shell.collapsedKey: true},
        toasts: true,
      );
      say(tester);
      await _settle(tester);
      expect(card(tester).center.dx, closeTo(1280 / 2, 1));
    }, variant: TargetPlatformVariant.only(TargetPlatform.linux));

    testWidgets('a toast already up follows the sidebar folding and a window '
        'made narrow, where there is no sidebar to keep clear of', (
      tester,
    ) async {
      await _open(tester, size: const Size(1280, 720), toasts: true);
      say(tester);
      await _settle(tester);
      expect(card(tester).left, greaterThanOrEqualTo(V2Shell.width));

      await _tap(tester, _named('Hide sidebar'));
      expect(card(tester).center.dx, closeTo(1280 / 2, 1));

      tester.view.physicalSize = const Size(600, 720);
      await _settle(tester);
      expect(card(tester).center.dx, closeTo(300, 1));
      expect(card(tester).width, closeTo(600 * 0.8, 1));

      tester.view.physicalSize = const Size(1280, 720);
      await _settle(tester);
      expect(card(tester).center.dx, closeTo(1280 / 2, 1));
    });
  });

  testWidgets('every kind of tab is listed and shown from its line', (
    tester,
  ) async {
    final rig = await _open(tester);
    final session = await rig.shell(mine);
    final sessions = rig.sessions;
    session
      ..openFile('/tmp/notes.txt')
      ..openChat()
      ..openGit()
      ..openDiff(
        GitDiff(
          key: 'd',
          title: 'a.dart',
          subtitle: 'staged',
          read: () async => '',
        ),
      )
      ..openWeb(Uri.parse('https://example.com'));
    rig.database('orders');
    sessions.showTransfers();
    // Read without a frame: the pages behind these tabs want a real host.
    final tabs = shellTabs(sessions);
    expect(
      [for (final tab in tabs) tab.icon],
      [
        Icons.terminal,
        Icons.forum_outlined,
        Icons.account_tree_outlined,
        Icons.difference_outlined,
        Icons.description_outlined,
        Icons.public,
        Icons.storage,
        Icons.swap_vert,
      ],
    );
    for (var i = 0; i < tabs.length; i++) {
      tabs[i].select();
      expect(
        [for (final tab in shellTabs(sessions)) tab.active].indexOf(true),
        i,
        reason: tabs[i].label,
      );
    }
    expect(tabs.last.label, 'Transfers');
    // Gone again before a frame draws them.
    await sessions.closeAll();
    sessions.closeTransfers();
    sessions.closeDb(sessions.dbTabs.single);
  });

  testWidgets('the gear opens Settings, and the download icon marks a newer '
      'release', (tester) async {
    await _open(tester);
    const badge = ValueKey('update-badge');
    expect(find.byKey(badge), findsNothing);
    await _tap(tester, _named('Check for updates'));
    expect(find.textContaining('takes no updates'), findsOneWidget);

    updateAvailable.value = const Update(
      version: '9.9.9',
      build: 999,
      path: 'x',
      size: 1,
      sha256: 'x',
    );
    addTearDown(() => updateAvailable.value = null);
    await _settle(tester);
    expect(find.byKey(badge), findsOneWidget);
    // The sidebar's, ahead of the chip on the Home page.
    await _tap(tester, _named('Update 9.9.9').first);
    expect(find.text('Version 9.9.9 is available'), findsOneWidget);
    await _tap(tester, _named('Later'));
    expect(find.text('Version 9.9.9 is available'), findsNothing);

    await _tap(tester, _named('Update 9.9.9').first);
    await _tap(tester, _named('Update'));
    expect(find.text('Version 9.9.9 is available'), findsNothing);
    expect(find.byType(Dialog), findsOneWidget, reason: 'its download');
    await tester.tapAt(const Offset(5, 5));
    await _settle(tester);

    await tester.pump(const Duration(seconds: 10));
    await _tap(tester, _named('Settings'));
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('a new profile is named, coloured and shown; a blank or a taken '
      'name makes none', (tester) async {
    await _open(tester);
    await _tap(tester, _named('New profile'));
    TuiButton create() => tester.widget<TuiButton>(
      find.byWidgetPredicate((w) => w is TuiButton && w.label == 'Create'),
    );
    expect(create().onPressed, isNull);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(profileStore.profiles, hasLength(2));

    await tester.enterText(find.byType(TextField), ' work ');
    await _settle(tester);
    expect(find.text("A profile named 'work' already exists"), findsOneWidget);
    expect(create().onPressed, isNull);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await _settle(tester);
    expect(profileStore.profiles, hasLength(2));

    await tester.enterText(find.byType(TextField), 'Lab');
    await _tap(tester, _named('Pink'));
    await _tap(tester, _named('Add a colour'));
    await _tap(tester, find.bySemanticsLabel('Create'));
    expect(profileStore.active.look.dots, hasLength(2));
    expect(profileStore.active.name, 'Lab');
    expect(profileStore.active.colour, ProfileColour.pink);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets("a profile's menu renames and recolours it", (tester) async {
    await _open(tester);
    Future<void> menu(String profile, String item) async {
      await tester.longPress(_named('Profile $profile'));
      await _settle(tester);
      await _tap(tester, find.text(item));
    }

    Future<void> enter(String name) async {
      await tester.enterText(find.byType(TextField), name);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await _settle(tester);
    }

    await menu('Work', 'Rename');
    expect(find.text('Enter to save · Esc to cancel'), findsOneWidget);
    await enter('  ');
    expect(find.text('Rename profile'), findsOneWidget, reason: 'blank');
    await enter('personal');
    expect(
      find.text("A profile named 'personal' already exists"),
      findsOneWidget,
    );
    expect(profileStore.profiles.last.name, 'Work');
    // Its own name is not taken.
    await enter('Work');
    expect(find.text('Rename profile'), findsNothing);

    await menu('Work', 'Rename');
    await tester.enterText(find.byType(TextField), 'Gone');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(find.text('Rename profile'), findsNothing);
    expect(profileStore.profiles.last.name, 'Work');

    await menu('Work', 'Rename');
    await enter('Office');
    expect(profileStore.profiles.last.name, 'Office');

    // The panel Settings has, for that profile, and it stays while it is used.
    await menu('Office', 'Colour…');
    expect(find.byType(TuiLookPanel), findsOneWidget);
    final office = profileStore.profiles.last.id;
    expect(profileStore.activeId, isNot(office));
    await _tap(tester, _named('Purple'));
    expect(profileStore.profiles.last.colour, ProfileColour.purple);
    await _tap(tester, _named('Add a colour'));
    expect(profileStore.profiles.last.look.dots, hasLength(2));
    expect(profileStore.profiles.first.look.dots, hasLength(1));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(find.byType(TuiLookPanel), findsNothing);
  });

  testWidgets(
    'a right click deletes a profile once confirmed, never the last',
    (tester) async {
      final rig = await _open(tester);
      Future<void> rightClick(String profile) async {
        await tester.tapAt(
          tester.getCenter(_named('Profile $profile')),
          buttons: kSecondaryButton,
          kind: PointerDeviceKind.mouse,
        );
        await _settle(tester);
      }

      await rightClick('Work');
      await _tap(tester, find.text('Delete'));
      expect(find.text('Delete Work?'), findsOneWidget);
      expect(
        find.textContaining('Removes its hosts, SSH keys'),
        findsOneWidget,
      );
      await _tap(tester, find.bySemanticsLabel('Cancel'));
      expect(rig.deleted, isEmpty);

      await rightClick('Work');
      await _tap(tester, find.text('Delete'));
      await _tap(tester, find.bySemanticsLabel('Delete'));
      expect(rig.deleted, [work]);
      expect(_named('Profile Work'), findsNothing);

      await rightClick('Personal');
      expect(find.text('Last profile'), findsOneWidget);
      await _tap(tester, find.text('Delete'));
      expect(find.textContaining('Removes its'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('an icon button still draws a character for its icon', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TuiIconButton(icon: '×', tooltip: 'Close', onPressed: () {}),
        ),
      ),
    );
    expect(find.text('×'), findsOneWidget);
  });

  testWidgets('the field drops the profile before it cuts the place short', (
    tester,
  ) async {
    Future<String> shown(double width, List<String> crumbs) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: Breadcrumb(crumbs: crumbs, onTap: () {}),
              ),
            ),
          ),
        ),
      );
      // The crumbs' own paragraph: the search mark is a RichText too.
      return tester
          .widget<RichText>(
            find.descendant(
              of: find.byType(Breadcrumb),
              matching: find.byWidgetPredicate(
                (w) =>
                    w is RichText && w.text.toPlainText().contains(crumbs.last),
              ),
            ),
          )
          .text
          .toPlainText();
    }

    const crumbs = ['Personal', 'edot', 'svc-auth'];
    expect(await shown(600, crumbs), 'Personal  ›  edot  ›  svc-auth');
    final two = await shown(330, crumbs);
    expect(two, 'edot  ›  svc-auth');
    expect(await shown(90, crumbs), 'svc-auth');
  });

  testWidgets("an agent tab's chip shows name and state", (tester) async {
    final rig = await _open(tester);
    final box = _Box()
      ..name('backend')
      ..running(turn: true);
    rig.connect = box.connect;
    await rig.home.connectHost(tester.element(find.byType(TabsShell)), mine);
    rig.sessions.openAgent(
      mine,
      workspaceId: 'w',
      agentTabId: 'backend',
      title: 'backend',
    );
    await _settle(tester);

    Finder inStrip(Finder finder) =>
        find.descendant(of: find.byType(TabStrip), matching: finder);
    // The state is said, not drawn: the boards put no mark on the chip.
    Finder state(String label) =>
        find.bySemanticsLabel(RegExp('$label\n(backend|api worker)'));
    final palette = TermulThemeData.of(tester.element(find.byType(TabStrip)))
        .palette;
    // The chip's icon, its name and the rectangle behind it.
    void drawn(String name, {required bool picked}) {
      final text = tester.widget<Text>(inStrip(find.text(name)));
      // The strip's one size and weight, an agent's as any other tab's.
      final theme = Theme.of(tester.element(inStrip(find.text(name))));
      expect(text.style!.fontSize, theme.textTheme.bodySmall!.fontSize);
      expect(
        text.style!.fontWeight,
        picked ? FontWeight.w500 : FontWeight.w400,
      );
      expect(text.style!.color, picked ? palette.text : palette.muted);
      final icon = tester.widget<Icon>(
        inStrip(find.byIcon(Icons.auto_awesome)),
      );
      expect(icon.size, 16);
      // Its project's colour, `api`'s by place, picked or not.
      expect(
        icon.color,
        tuiProjectInk(
          tester.element(find.byType(TabStrip)),
          Color(ProjectColour.given.first),
          on: picked ? palette.surface : palette.sidebar,
        ),
      );
      final box = inStrip(
        find.ancestor(of: find.text(name), matching: find.byType(Material)),
      ).first;
      expect(tester.getSize(box).height, 32);
      final material = tester.widget<Material>(box);
      expect(material.color, picked ? palette.surface : Colors.transparent);
      expect(material.borderRadius, BorderRadius.circular(8));
      expect(material.shape, isNull);
    }

    expect(inStrip(find.text('backend')), findsOneWidget);
    expect(state('Working'), findsOneWidget);
    drawn('backend', picked: true);
    rig.sessions.select(null);
    await _settle(tester);
    drawn('backend', picked: false);
    await _tap(tester, inStrip(find.text('backend')));
    // Listed in the sidebar's Open tabs as the one picked.
    expect(shellTabs(rig.sessions).single.label, 'backend');
    expect(shellTabs(rig.sessions).single.active, isTrue);
    expect(rig.crumbs(tester), 'my box › work');

    for (final (make, label) in [
      (() => box.running(turn: true, asking: 1), 'Needs you'),
      (() => box.running(), 'Done'),
      (() => box.agent.states['w/backend'] = 'sleeping', 'Sleeping'),
    ]) {
      make();
      await rig.home.refresh();
      await _settle(tester);
      expect(state(label), findsOneWidget, reason: label);
    }

    // Renamed on the host: the chip and the sidebar follow.
    box.name('api worker');
    await rig.home.refresh();
    await _settle(tester);
    expect(inStrip(find.text('api worker')), findsOneWidget);
    expect(shellTabs(rig.sessions).single.label, 'api worker');

    // The connection gone: said, and offered again like any tab's.
    box.drop();
    await _settle(tester);
    expect(state('Disconnected'), findsOneWidget);
    await _tap(tester, inStrip(find.byTooltip('Reconnect')));
    expect(box.connects, 2);
    expect(state('Sleeping'), findsOneWidget);

    // ✕ and the close chord close the tab; nothing is stopped on the host.
    await _tap(tester, inStrip(find.byTooltip('Close api worker')));
    expect(rig.sessions.agentTabs, isEmpty);
    rig.sessions.openAgent(
      mine,
      workspaceId: 'w',
      agentTabId: 'backend',
      title: 'backend',
    );
    await _settle(tester);
    await rig.sessions.closeSmallest!();
    await _settle(tester);
    expect(rig.sessions.agentTabs, isEmpty);
    expect(box.agent.commands.where((c) => c.contains(' stop ')), isEmpty);
    expect(box.agent.states, contains('w/backend'));
    await rig.end(tester);
  });

  testWidgets("on a phone an agent's tab says its state under its name", (
    tester,
  ) async {
    final rig = await _open(tester, size: const Size(400, 800));
    final box = _Box()
      ..name('backend')
      ..running(turn: true, asking: 1);
    rig.connect = box.connect;
    await rig.home.connectHost(tester.element(find.byType(TabsShell)), mine);
    rig.sessions.openAgent(
      mine,
      workspaceId: 'w',
      agentTabId: 'backend',
      title: 'backend',
    );
    await _settle(tester);
    expect(find.byType(PhoneTabBar), findsOneWidget);
    expect(rig.tabs.openTabs(), isTrue);
    await _settle(tester);
    expect(find.text('Agent · needs you'), findsOneWidget);
    await rig.end(tester);
  });
}
