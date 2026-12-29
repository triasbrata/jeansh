import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_import.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/workspace.dart';
import 'package:sshbox/src/models/profile_look.dart';
import 'package:sshbox/src/models/project_colour.dart';
import 'package:sshbox/src/ui/termul/tui_look.dart';
import 'package:sshbox/src/ui/termul/tui_on_colour.dart';
import 'package:sshbox/src/ui/tui.dart';

import 'fake_agent_host.dart';

/// Colours a person can pick: round the hue, from grey to full and from black
/// to white, what new projects are given, and the panel's presets.
final _picked = <Color>[
  for (var hue = 0.0; hue < 360; hue += 30)
    for (final saturation in [0.0, .5, 1.0])
      for (final lightness in [0.0, .2, .4, .5, .6, .8, 1.0])
        HSLColor.fromAHSL(1, hue, saturation, lightness).toColor(),
  for (final argb in ProjectColour.given) Color(argb),
  for (final preset in ProfileColour.presets) Color(preset.argb),
];

/// Every profile look there is to pick, and some of three dots.
Iterable<ProfileLook> _looks() sync* {
  final colours = [
    for (final preset in ProfileColour.presets) ProfileLook(preset: preset),
    for (var x = 0; x <= 6; x++)
      for (var y = 0; y <= 6; y++)
        const ProfileLook().move(0, Offset(x / 6, y / 6)),
  ];
  for (final look in [
    ...colours,
    for (final preset in ProfileColour.presets)
      ProfileLook(preset: preset).add().add(),
  ]) {
    for (final strength in [0.0, .5, 1.0]) {
      for (final grain in [0.0, 1.0]) {
        yield look.copyWith(strength: strength, grain: grain);
      }
    }
  }
}

/// The sidebar of [look] at eight places along each stretch of its gradient,
/// under a grain speck.
Iterable<Color> _grounds(LookPaint look) sync* {
  final stops = look.gradient.colors;
  for (var i = 1; i < stops.length; i++) {
    for (var t = 0; t <= 8; t++) {
      yield Color.lerp(
        Color.lerp(stops[i - 1], stops[i], t / 8),
        look.ink,
        look.grain,
      )!;
    }
  }
}

double _worst(Color shade, Color sidebar, Color row) {
  final a = tuiContrast(shade, sidebar), b = tuiContrast(shade, row);
  return a < b ? a : b;
}

void main() {
  test('a picked colour reads at 3:1 on every look, on the sidebar and on the '
      'picked row', () {
    // Looks share many fills, and the shade hangs on fill and ink alone.
    final shades = <(Color, Color), List<Color>>{};
    var lowest = 21.0;
    for (final look in _looks()) {
      for (final brightness in Brightness.values) {
        final paint = lookPaint(look, brightness);
        final fill = tuiHardestFill(paint);
        final shown = shades.putIfAbsent(
          (fill, paint.ink),
          () => [
            for (final c in _picked)
              tuiReadableShade(c, sidebar: fill, ink: paint.ink),
          ],
        );
        final selection = onColourPalette(paint.ink).selection;
        for (final ground in _grounds(paint)) {
          final row = Color.alphaBlend(selection, ground);
          for (final shade in shown) {
            final ratio = _worst(shade, ground, row);
            if (ratio < lowest) lowest = ratio;
          }
        }
      }
    }
    expect(shades.length, greaterThan(100));
    expect(lowest, greaterThanOrEqualTo(3));
  });

  test('and on the flat sidebar of every theme, with its own selection', () {
    for (final p in [
      spacesDark,
      spacesLight,
      ...TermulPalette.presets.values,
    ]) {
      for (final picked in _picked) {
        final shade = tuiReadableShade(
          picked,
          sidebar: p.sidebar,
          ink: p.text,
          row: p.selection,
        );
        final row = Color.alphaBlend(p.selection, p.sidebar);
        expect(
          _worst(shade, p.sidebar, row),
          greaterThanOrEqualTo(3),
          reason: '$picked on ${p.sidebar}, picked ${p.selection}',
        );
      }
    }
  });

  test('the shade keeps the hue, and a colour that reads stays as it is', () {
    const sidebar = Color(0xFF1B1A22);
    const ink = Color(0xFFEDECF4);
    for (final argb in ProjectColour.given) {
      expect(
        tuiReadableShade(Color(argb), sidebar: sidebar, ink: ink),
        Color(argb),
      );
    }
    const navy = Color(0xFF102A80);
    final shade = tuiReadableShade(navy, sidebar: sidebar, ink: ink);
    expect(shade, isNot(navy));
    expect(
      HSLColor.fromColor(shade).hue,
      closeTo(HSLColor.fromColor(navy).hue, 2),
    );
  });

  group('a new project is given', () {
    test('the next colour nobody wears, and after all of them the first', () {
      final worn = <ProjectColour>[];
      for (var i = 0; i < 10; i++) {
        worn.add(newProjectColour(worn));
      }
      expect(
        [for (final c in worn) c.argb],
        [...ProjectColour.given, ...ProjectColour.given.take(2)],
      );
      expect(worn.first.strength, 1);
    });

    test('not one that looks like a colour a person picked', () {
      final cobalt = ProjectColour(ProfileColour.cobalt.argb);
      final blue = ProjectColour(ProfileColour.blue.argb);
      // Cobalt is near indigo's hue, blue near the given blue's.
      expect(newProjectColour([null, blue]).argb, ProjectColour.given[1]);
      expect(newProjectColour([cobalt]).argb, ProjectColour.given[0]);
      // A grey has no hue to look like.
      expect(
        newProjectColour([const ProjectColour(0xFF808080)]).argb,
        ProjectColour.given[0],
      );
    });
  });

  group('a project\'s colour', () {
    const teal = ProjectColour(0xFF3FE6F2);
    AgentProject project(String id, [ProjectColour? colour]) =>
        AgentProject(id: id, name: id, path: '/$id', colour: colour);

    test('is the saved one, else the one its place in the list gives', () {
      List<int> argbs(List<AgentProject> projects) => [
        for (final c in projectColours(projects).values) c.argb,
      ];
      expect(
        argbs([project('a'), project('b'), project('c')]),
        ProjectColour.given.take(3),
      );
      // Picking one moves no other.
      expect(argbs([project('a'), project('b', teal), project('c')]), [
        ProjectColour.given[0],
        teal.argb,
        ProjectColour.given[2],
      ]);
    });

    test('is one of its own for a project made or imported', () async {
      final host = FakeAgentHost();
      final model = AgentWorkspaces(AgentCli(host.run));
      addTearDown(model.dispose);
      final made = await model.create(name: 'shop', path: '/srv/api');
      expect(made!.projects.single.colour, newProjectColour(const []));

      // A person picks a blue for the first: the next does not look like it.
      final blue = ProjectColour(ProfileColour.blue.argb);
      await model.setProjectColour(made.id, 'api', blue);
      await model.addProject(made.id, name: 'web', path: '/srv/web');
      final colours = [
        for (final p in model.workspaces.single.projects) p.colour,
      ];
      expect(colours.first, blue);
      expect(colours.last!.argb, ProjectColour.given[1]);

      final plan = planImport(model.workspaces.single, const [
        ImportSession(sessionId: 's1', cwd: '/srv/docs'),
      ]);
      expect(
        plan.draft.projects.last.colour,
        newProjectColour([colours.first, colours.last]),
      );
    });
  });

  group('the colour of a project', () {
    test('is what the panel shows, there and back', () {
      for (final look in [
        const ProfileLook(preset: ProfileColour.teal, strength: .3),
        const ProfileLook().move(0, const Offset(.9, .2)),
      ]) {
        final colour = ProjectColour.of(look);
        expect(ProjectColour.of(colour.look), colour);
        expect(colour.look.main.argb, look.main.argb);
        expect(colour.look.grain, 0);
        expect(colour.look.dots, hasLength(1));
      }
      expect(
        ProjectColour(ProfileColour.teal.argb).look.preset,
        ProfileColour.teal,
      );
    });

    test('is greyer the less its strength, and keeps its hue', () {
      HSLColor at(double strength) => HSLColor.fromColor(
        ProjectColour(0xFF4C9AFF, strength: strength).picked,
      );
      expect(at(1).toColor(), const Color(0xFF4C9AFF));
      expect(at(.5).saturation, lessThan(at(1).saturation));
      expect(at(0).saturation, closeTo(.25, .02));
      expect(at(0).hue, closeTo(at(1).hue, 2));
    });

    test('is saved with its project, and none is written for none', () {
      const colour = ProjectColour(0xFF3FE6F2, strength: .5);
      const project = AgentProject(id: 'a', name: 'a', path: '/a');
      final ws = Workspace(
        id: 'w',
        name: 'w',
        projects: [
          project.copyWith(colour: colour),
          const AgentProject(id: 'b', name: 'b', path: '/b'),
        ],
      );
      final read = Workspace.fromJson(jsonDecode(ws.encode()))!;
      expect(read.projects.first.colour, colour);
      expect(read.projects.last.colour, isNull);
      expect(read.projects.first.copyWith(name: 'c').colour, colour);
      expect(project.toJson().containsKey('colour'), isFalse);
      for (final bad in [
        null,
        'red',
        <String, Object>{},
        {'argb': 'x'},
      ]) {
        expect(ProjectColour.fromJson(bad), isNull);
      }
      expect(
        ProjectColour.fromJson({'argb': 255, 'strength': 7}),
        const ProjectColour(0xFF0000FF),
      );
    });
  });

  group('a workspace put', () {
    const ws = Workspace(
      id: 'w',
      name: 'w',
      projects: [
        AgentProject(
          id: 'a',
          name: 'a',
          path: '/a',
          colour: ProjectColour(0xFF3FE6F2),
        ),
      ],
    );

    test(
      'to an agent from before colours is made again without them',
      () async {
        final sent = <String>[];
        final cli = AgentCli((command) async {
          sent.add(command);
          return command.contains('"colour"')
              ? jsonEncode({
                  'error':
                      'ws put: not a workspace v2 document: '
                      'json: unknown field "colour"',
                })
              : ws
                    .copyWith(projects: [ws.projects.single.withoutColour()])
                    .encode();
        });
        final stored = await cli.put(ws, ifUpdated: 'new');
        expect(sent, hasLength(2));
        expect(sent.last, isNot(contains('colour')));
        expect(sent.last, contains('--if-updated'));
        expect(stored.projects.single.colour, isNull);
      },
    );

    test('refused for another reason is not made again', () async {
      var sent = 0;
      final cli = AgentCli((command) async {
        sent++;
        return jsonEncode({'error': 'ws put: by too long'});
      });
      await expectLater(
        cli.put(ws, ifUpdated: 'new'),
        throwsA(isA<AgentCliException>()),
      );
      expect(sent, 1);
    });
  });
}
