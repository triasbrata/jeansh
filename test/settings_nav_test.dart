import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sshbox/src/agent/agent_layout.dart';
import 'package:sshbox/src/system_fonts.dart';
import 'package:sshbox/src/ui/settings_index.dart';
import 'package:sshbox/src/ui/tab_order.dart';
import 'package:sshbox/src/ui/settings_page.dart';
import 'package:sshbox/src/ui/tui.dart' show TuiSelect;
import 'package:sshbox/src/ui/termul/tui_side_list.dart';

/// The settings on screen, by anchor id.
Set<String> _anchors(WidgetTester tester) => {
  for (final a in tester.widgetList<SettingAnchor>(find.byType(SettingAnchor)))
    a.id,
};

final _search = find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.hintText == 'Search settings',
);

Finder _row(String title) =>
    find.descendant(of: find.byType(TuiSideList), matching: find.text(title));

Future<void> _open(
  WidgetTester tester, {
  Size size = const Size(1000, 900),
  String? section,
  Widget? page,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(home: page ?? SettingsPage(initialSection: section)),
  );
  await tester.pump();
}

/// Every setting the Theme section marks.
const _themeAnchors = {
  'theme.mode',
  'theme.space_colour',
  'theme.colours',
  'theme.uiFont',
  'theme.ui_size',
  'theme.text_size',
  'theme.reduce_transparency',
};

/// The count a search put on the section row [title].
Finder _count(String title) =>
    find.bySemanticsLabel(RegExp('^$title, \\d+ match(es)?\$'));

bool _dimmed(WidgetTester tester, String title) =>
    tester
        .widget<Opacity>(
          find.ancestor(of: _row(title), matching: find.byType(Opacity)).first,
        )
        .opacity <
    1;

bool _lit(WidgetTester tester, String id) {
  final box = tester.widget<AnimatedContainer>(
    find.byKey(ValueKey('setting-highlight:$id')),
  );
  return (box.decoration as BoxDecoration).color != Colors.transparent;
}

void main() {
  final realFonts = systemFonts;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    settingsSection.value = null;
    systemFonts = () async => null;
  });
  tearDown(() {
    settingsSection.value = null;
    systemFonts = realFonts;
    debugDefaultTargetPlatformOverride = null;
  });

  group('wide', () {
    testWidgets('a section picked fills the right and no other is shown', (
      tester,
    ) async {
      await _open(tester);
      // The first section to begin with.
      expect(_anchors(tester), _themeAnchors);

      await tester.tap(_row('Security'));
      await tester.pump();
      expect(_anchors(tester), {'security.app_lock'});
      expect(find.text('App lock'), findsWidgets);
      // Nothing of the theme, nor of any other section, is scrolled past.
      expect(find.text('Colours'), findsNothing);
      expect(find.text('Telemetry'), findsNothing);
    });

    testWidgets('Tabs has one Tab position choice, which Agent mode windows '
        'follow, and no second Agent tabs switch', (tester) async {
      agentLayout.reset();
      await _open(tester, section: 'tabs', size: const Size(1000, 1400));
      expect(_anchors(tester), contains('tabs.position'));
      expect(_anchors(tester), isNot(contains('tabs.agent')));
      expect(
        find.byWidgetPredicate(
          (w) => w is Text && w.data?.toLowerCase() == 'agent tabs',
        ),
        findsNothing,
      );
      expect(agentLayout.place, AgentTabsPlace.top);
      await tester.tap(
        find.descendant(
          of: find.byType(TuiSelect<TabPosition>),
          matching: find.byWidgetPredicate(
            (w) => w is Text && w.data?.toLowerCase() == 'left',
          ),
        ),
      );
      await tester.pump();
      expect(agentLayout.place, AgentTabsPlace.side);
      await tester.pumpAndSettle();
      agentLayout.reset();
    });

    testWidgets('Home and End go to the ends of the list', (tester) async {
      await _open(tester, size: const Size(1000, 1200));
      await tester.tap(_row('Terminal'));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(_anchors(tester), {
        'about.termul',
        'about.author',
        'about.licences',
      });
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(_anchors(tester), _themeAnchors);
      // A key the list does not know is left alone.
      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    });

    testWidgets('↑ and ↓ move the cursor in the list and Enter picks', (
      tester,
    ) async {
      await _open(tester);
      await tester.tap(_row('Theme'));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      // Moved, not picked.
      expect(_anchors(tester), _themeAnchors);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(_anchors(tester).contains('terminal.font'), isTrue);
      expect(_anchors(tester).contains('theme.mode'), isFalse);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(_anchors(tester).contains('theme.mode'), isTrue);
    });
  });

  group('narrow', () {
    testWidgets('Ctrl+F from an open section goes back to the list and '
        'focuses the search', (tester) async {
      await _open(tester, size: const Size(400, 800), section: 'chat');
      expect(_anchors(tester), {'chat.send'});
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      await tester.pump();
      expect(_anchors(tester), isEmpty);
      expect(tester.widget<TextField>(_search).focusNode!.hasFocus, isTrue);
    });

    testWidgets('the list is the page, a section opens and Back returns', (
      tester,
    ) async {
      await _open(tester, size: const Size(400, 800));
      expect(_anchors(tester), isEmpty);
      expect(_row('Security'), findsOneWidget);

      await tester.tap(_row('Security'));
      await tester.pump();
      expect(_anchors(tester), {'security.app_lock'});
      expect(_row('Security'), findsNothing);

      await tester.tap(find.text('‹ Settings'));
      await tester.pump();
      expect(_anchors(tester), isEmpty);
      expect(_row('Security'), findsOneWidget);
    });

    testWidgets('the system back goes from the section to the list, and '
        'only then out of Settings', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(_row('Chat'));
      await tester.pump();
      expect(_anchors(tester), {'chat.send'});

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(_anchors(tester), isEmpty);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsNothing);
    });

    testWidgets('a search shows each section\'s matches; a section opened '
        'from it lights them, and ‹ Settings comes back to the search', (
      tester,
    ) async {
      await _open(tester, size: const Size(400, 800));
      await tester.enterText(_search, 'send');
      await tester.pump();
      expect(_count('Chat'), findsOneWidget);
      await tester.tap(_row('Chat'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(_anchors(tester), {'chat.send'});
      expect(_lit(tester, 'chat.send'), isTrue);
      await tester.pump(const Duration(seconds: 3));
      // Still lit: the search is still on.
      expect(_lit(tester, 'chat.send'), isTrue);

      await tester.tap(find.text('‹ Settings'));
      await tester.pump();
      expect(tester.widget<TextField>(_search).controller!.text, 'send');
      expect(_count('Chat'), findsOneWidget);
    });

    testWidgets('a phone\'s list has a chevron on every row and no picked '
        'one', (tester) async {
      await _open(tester, size: const Size(400, 800));
      expect(find.byIcon(Icons.chevron_right), findsWidgets);
      expect(
        tester.widget<TuiSideList>(find.byType(TuiSideList)).selectedId,
        isNull,
      );
      expect(find.text('‹ Back'), findsNothing);
    });

    testWidgets('nothing matching says so under the list', (tester) async {
      await _open(tester, size: const Size(400, 800));
      await tester.enterText(_search, 'zzzz');
      await tester.pump();
      expect(find.text("No settings match 'zzzz'"), findsOneWidget);
      expect(find.text('0 matches'), findsOneWidget);
    });
  });

  group('search', () {
    testWidgets('counts what it finds by section, dims the rest, lights the '
        'rows and keeps the search while a section is picked', (tester) async {
      await _open(tester, size: const Size(1000, 500));
      await tester.enterText(_search, 'font');
      await tester.pump();
      final found = searchSettings('font');
      final sections = {for (final e in found) e.sectionId};
      expect(
        find.text('${found.length} matches in ${sections.length} sections'),
        findsOneWidget,
      );
      final terminal = found.where((e) => e.sectionId == 'terminal').length;
      expect(
        find.bySemanticsLabel(RegExp('^Terminal, $terminal match(es)?\$')),
        findsOneWidget,
      );
      // A section with nothing found is drawn faint.
      expect(_dimmed(tester, 'Git'), isTrue);
      expect(_dimmed(tester, 'Terminal'), isFalse);
      // The section on screen stays.
      expect(_anchors(tester), _themeAnchors);

      await tester.tap(_row('Terminal'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(_anchors(tester).contains('terminal.font'), isTrue);
      expect(_lit(tester, 'terminal.font'), isTrue);
      expect(_lit(tester, 'terminal.clipboard'), isFalse);
      expect(tester.widget<TextField>(_search).controller!.text, 'font');
      // Scrolled to the first one found there.
      final box = tester.getRect(
        find.byKey(const ValueKey('setting-highlight:terminal.font')),
      );
      expect(box.top, lessThan(500));

      await tester.tap(find.byTooltip('Clear search'));
      await tester.pump(const Duration(seconds: 3));
      expect(tester.widget<TextField>(_search).controller!.text, isEmpty);
      expect(_lit(tester, 'terminal.font'), isFalse);
      expect(_dimmed(tester, 'Git'), isFalse);
      expect(find.textContaining('matches in'), findsNothing);
    });

    testWidgets('finds by a keyword, and by the section\'s name', (
      tester,
    ) async {
      await _open(tester);
      await tester.enterText(_search, 'biometric');
      await tester.pump();
      expect(_count('Security'), findsOneWidget);

      // A section's name brings its settings.
      await tester.enterText(_search, 'tabs');
      await tester.pump();
      expect(_count('Tabs'), findsOneWidget);
      await tester.tap(_row('Tabs'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(_lit(tester, 'tabs.position'), isTrue);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('nothing matching says so in the section\'s place', (
      tester,
    ) async {
      await _open(tester, section: 'chat');
      await tester.enterText(_search, 'zzzz');
      await tester.pump();
      expect(find.text("No settings match 'zzzz'"), findsOneWidget);
      expect(find.text('Try "font", "theme" or "key"'), findsOneWidget);
      expect(find.text('0 matches'), findsOneWidget);
      expect(_anchors(tester), isEmpty);
      expect(_dimmed(tester, 'Theme'), isTrue);
      expect(settingsSection.value, isNull);
    });

    testWidgets('Escape clears it, and Ctrl+F focuses it', (tester) async {
      await _open(tester);
      await tester.tap(_row('Theme'));
      await tester.pump();
      expect(tester.widget<TextField>(_search).focusNode!.hasFocus, isFalse);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(tester.widget<TextField>(_search).focusNode!.hasFocus, isTrue);

      await tester.enterText(_search, 'font');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(tester.widget<TextField>(_search).controller!.text, isEmpty);
      expect(find.textContaining('matches in'), findsNothing);

      // ⌘F too.
      await tester.tap(_row('Theme'));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pump();
      expect(tester.widget<TextField>(_search).focusNode!.hasFocus, isTrue);
    });

    testWidgets('↓ in the field moves to the sections, Enter picks', (
      tester,
    ) async {
      await _open(tester);
      await tester.enterText(_search, 'enter');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      // One row below the first.
      expect(_anchors(tester).contains('terminal.font'), isTrue);
      await tester.pump(const Duration(seconds: 3));
    });

    test('ranks the name above a keyword above the small print, and every '
        'word typed must match', () {
      expect(searchSettings(''), isEmpty);
      expect(searchSettings('   '), isEmpty);
      final font = searchSettings('font').map((e) => e.id).toList();
      expect(font.first, 'terminal.font');
      expect(font, contains('terminal.content_size'));
      expect(searchSettings('font zzzz'), isEmpty);
      expect(searchSettings('TELEMETRY').single.id, 'privacy.telemetry');
      // Matching is not case-sensitive and may be a word's start or middle.
      expect(
        searchSettings('biom').map((e) => e.id),
        contains('security.app_lock'),
      );
    });

    test('a setting this platform lacks is not found', () {
      expect(
        searchSettings('tmux').map((e) => e.id),
        isNot(contains('local.tmux')),
        reason: 'the test host reports a phone',
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      expect(
        searchSettings('detach').map((e) => e.id),
        containsAll(['local.tmux', 'tmux.closing']),
      );
      expect(searchSettings('tmux').map((e) => e.id), contains('local.tmux'));
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final windows = searchSettings('tmux').map((e) => e.id);
      expect(windows, contains('local.tmux'));
      expect(windows, isNot(contains('local.tmux_path')));
    });
  });

  group('remembered section', () {
    testWidgets('the last one opened is saved and opens next time', (
      tester,
    ) async {
      await _open(tester);
      await tester.tap(_row('Chat'));
      await tester.pump();
      expect(settingsSection.value, 'chat');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('sshbox.settings.section'), 'chat');

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(const MaterialApp(home: SettingsPage()));
      await tester.pump();
      expect(_anchors(tester), {'chat.send'});

      // And reads back at the next start.
      settingsSection.value = null;
      await settingsSection.load();
      expect(settingsSection.value, 'chat');
    });

    testWidgets('a remembered section this platform lacks opens the first', (
      tester,
    ) async {
      settingsSection.value = 'local';
      await _open(tester);
      expect(_anchors(tester), _themeAnchors);
    });

    testWidgets('narrow, the list stays the first page', (tester) async {
      settingsSection.value = 'git';
      await _open(tester, size: const Size(400, 800));
      expect(_anchors(tester), isEmpty);
      expect(_row('Security'), findsOneWidget);
    });
  });

  group('parts', () {
    testWidgets('Enter in the search picks the best result', (tester) async {
      await _open(tester);
      await tester.enterText(_search, 'telemetry');
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(_anchors(tester).contains('privacy.telemetry'), isTrue);
      await tester.pump(const Duration(seconds: 3));
    });

    testWidgets('an anchor outside Settings is just its child, and a reveal '
        'of one that never appears gives up', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: SettingAnchor(id: 'chat.send', child: Text('alone')),
        ),
      );
      expect(find.text('alone'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('setting-highlight:chat.send')),
        findsNothing,
      );

      final anchors = SettingsAnchors();
      anchors.reveal('chat.send');
      for (var i = 0; i < 16; i++) {
        await tester.pump();
      }
      expect(anchors.highlighted.value, isNull);
      anchors.reveal('chat.send');
      anchors.dispose();
      await tester.pump();
    });

    testWidgets('a row, hovered, is its title alone', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TuiSideList(
              items: const [TuiSideListItem(id: 'a', title: 'Alpha')],
              onSelect: (_) {},
            ),
          ),
        ),
      );
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.text('Alpha')));
      await tester.pump();
      await mouse.moveTo(const Offset(700, 500));
      await tester.pump();
      expect(find.bySemanticsLabel('Alpha'), findsOneWidget);
    });
  });

  group('the index', () {
    test('has unique ids, in sections that exist', () {
      final ids = settingsIndex.map((e) => e.id).toList();
      expect(ids.toSet().length, ids.length);
      final sections = settingsSections.map((s) => s.id).toList();
      expect(sections.toSet().length, sections.length);
      for (final e in settingsIndex) {
        expect(sections, contains(e.sectionId), reason: e.id);
        expect(e.id, startsWith('${e.sectionId}.'), reason: e.id);
      }
      for (final s in settingsSections) {
        expect(
          settingsIndex.where((e) => e.sectionId == s.id),
          isNotEmpty,
          reason: '${s.id} has no setting in the index',
        );
      }
    });

    for (final platform in [
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.linux,
      TargetPlatform.windows,
    ]) {
      testWidgets('every anchored setting is indexed and every indexed one '
          'is anchored, on $platform', (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        for (final section in availableSections()) {
          await _open(
            tester,
            size: const Size(1000, 3000),
            section: section.id,
          );
          final onPage = _anchors(tester);
          final indexed = {
            for (final e in settingsIndex)
              if (e.sectionId == section.id && e.available()) e.id,
          };
          expect(onPage, indexed, reason: '${section.id} on $platform');
          // Each shows its own name as its label somewhere, so a result
          // names what the page shows.
          for (final id in indexed) {
            expect(
              find.byKey(ValueKey('setting-highlight:$id')),
              findsOneWidget,
              reason: id,
            );
          }
          await tester.pumpWidget(const SizedBox());
        }
        debugDefaultTargetPlatformOverride = null;
      });
    }
  });
}
