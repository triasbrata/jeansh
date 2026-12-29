// A project's colour: what the person picked for it in the colour panel.

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'profile_look.dart';

/// What a strength of 0 leaves of a colour's saturation, so its hue still
/// tells.
const _faintest = .25;

/// Two colours this near in hue, both at least [_tinted], look alike.
const _nearHue = 15.0;
const _tinted = .15;

@immutable
class ProjectColour {
  const ProjectColour(this.argb, {this.strength = 1});

  /// What the panel shows of [look]: its main colour and its strength.
  ProjectColour.of(ProfileLook look)
    : argb = look.main.argb,
      strength = look.strength;

  /// What new projects are given, in this order: each checked against every
  /// look's sidebar and against the status marks (working, needs you,
  /// failed).
  static const given = [
    0xFF8FD0FF, // blue
    0xFFFFB896, // orange
    0xFF3FE6F2, // cyan
    0xFFFFADF4, // magenta
    0xFFAEEA2E, // lime
    0xFFEBD7BB, // sand
    0xFFE3CCFF, // violet
    0xFFBAC6FF, // indigo
  ];

  final int argb;

  /// 0 to 1.
  final double strength;

  /// The panel's look of it: one colour, no grain.
  ProfileLook get look => ProfileLook(
    preset:
        ProfileColour.presets.where((c) => c.argb == argb).firstOrNull ??
        ProfileColour.custom(argb),
    strength: strength,
    grain: 0,
  );

  /// The colour picked, before a sidebar asks for contrast: the less the
  /// strength, the greyer.
  Color get picked {
    final hsl = HSLColor.fromColor(Color(argb));
    return hsl
        .withSaturation(
          hsl.saturation * (_faintest + (1 - _faintest) * strength),
        )
        .toColor();
  }

  Map<String, dynamic> toJson() => {'argb': argb, 'strength': strength};

  /// Null for none, or for what is not a colour.
  static ProjectColour? fromJson(Object? json) {
    if (json is! Map) return null;
    final argb = json['argb'];
    if (argb is! int) return null;
    final strength = json['strength'];
    return ProjectColour(
      0xFF000000 | (argb & 0xFFFFFF),
      strength: strength is num && strength.isFinite
          ? strength.clamp(0, 1).toDouble()
          : 1,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ProjectColour &&
      other.argb == argb &&
      other.strength == strength;

  @override
  int get hashCode => Object.hash(argb, strength);

  @override
  String toString() => 'ProjectColour(${argb.toRadixString(16)}, $strength)';
}

bool _alike(Color a, Color b) {
  final x = HSLColor.fromColor(a), y = HSLColor.fromColor(b);
  final apart = (x.hue - y.hue).abs();
  return x.saturation > _tinted &&
      y.saturation > _tinted &&
      (apart < _nearHue || apart > 360 - _nearHue);
}

/// The colour a new project starts with, beside [others], those of the
/// workspace's other projects: the first of [ProjectColour.given] that the
/// fewest of them look like.
ProjectColour newProjectColour(Iterable<ProjectColour?> others) {
  final worn = [for (final c in others) ?c?.picked];
  int wearing(int argb) => worn.where((c) => _alike(Color(argb), c)).length;
  var best = ProjectColour.given.first;
  for (final argb in ProjectColour.given.skip(1)) {
    if (wearing(argb) < wearing(best)) best = argb;
  }
  return ProjectColour(best);
}
