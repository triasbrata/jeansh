// A profile's look: one to three colours, each a dot on a square colour field,
// how strong they are and how much grain lies over them.

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// A colour of a profile: one of those picked by name, or the one a dot stands
/// on in the colour field.
@immutable
class ProfileColour {
  const ProfileColour._(this.name, this.argb);
  const ProfileColour.custom(int argb) : this._('custom', argb);

  // The ten of the profile menu and of a host.
  static const blue = ProfileColour._('blue', 0xFF4C9AFF);
  static const green = ProfileColour._('green', 0xFF3FB97C);
  static const orange = ProfileColour._('orange', 0xFFF0954A);
  static const pink = ProfileColour._('pink', 0xFFE86A9A);
  static const purple = ProfileColour._('purple', 0xFF9D8CFF);
  static const teal = ProfileColour._('teal', 0xFF2BB5A0);
  static const amber = ProfileColour._('amber', 0xFFE0A526);
  static const magenta = ProfileColour._('magenta', 0xFFC160E0);
  static const slate = ProfileColour._('slate', 0xFF5C6E8F);
  static const cyan = ProfileColour._('cyan', 0xFF00A3C4);

  // The ones the Theme panel's row has besides.
  static const grey = ProfileColour._('grey', 0xFF8E8E93);
  static const blush = ProfileColour._('blush', 0xFFE06C8B);
  static const red = ProfileColour._('red', 0xFFCB4B54);
  static const coral = ProfileColour._('coral', 0xFFE3663A);
  static const cobalt = ProfileColour._('cobalt', 0xFF3E6EF6);
  static const azure = ProfileColour._('azure', 0xFF1E88BF);
  static const violet = ProfileColour._('violet', 0xFF6E68B0);
  static const rose = ProfileColour._('rose', 0xFFC96A96);

  static const values = [
    blue,
    green,
    orange,
    pink,
    purple,
    teal,
    amber,
    magenta,
    slate,
    cyan,
  ];

  /// The Theme panel's row, [presetsPerPage] to a page: the design's first.
  static const presets = [
    grey,
    blush,
    red,
    coral,
    amber,
    cobalt,
    azure,
    violet,
    rose,
    purple,
    blue,
    teal,
    green,
    orange,
    pink,
    magenta,
    cyan,
    slate,
  ];
  static const presetsPerPage = 9;

  final String name;
  final int argb;

  String get label => '${name[0].toUpperCase()}${name.substring(1)}';

  @override
  bool operator ==(Object other) =>
      other is ProfileColour && other.name == name && other.argb == argb;

  @override
  int get hashCode => Object.hash(name, argb);

  @override
  String toString() => 'ProfileColour.$name';
}

const _centre = Offset(.5, .5);

/// The distance from the field's centre at which a colour is at its fullest,
/// as a share of the field's side.
const _full = .3;

/// The colour at [dot] of the field, both ways 0 to 1 from the top left: the
/// angle round the centre is the hue, the distance from it how full it is,
/// and past [_full] how deep.
Color fieldColour(Offset dot) {
  final from = dot - _centre;
  final r = from.distance;
  return HSLColor.fromAHSL(
    1,
    (from.direction * 180 / math.pi) % 360,
    math.min(1, r / _full),
    r < _full ? .56 - .2 * r : .5 - .25 * (r - _full),
  ).toColor();
}

/// Where a preset of [colour] puts its dot.
Offset fieldDot(Color colour) {
  final hsl = HSLColor.fromColor(colour);
  return _at(hsl.hue * math.pi / 180, _full * hsl.saturation);
}

Offset _at(double angle, double distance) =>
    _centre + Offset.fromDirection(angle, distance);

/// The furthest and nearest a small dot goes from the centre as the main one
/// moves it: any nearer and its angle from the main one is lost.
const _widest = .5, _narrowest = .05;

@immutable
class ProfileLook {
  const ProfileLook({
    this.preset = ProfileColour.blue,
    this._dots = const [],
    this.strength = .5,
    this.grain = .5,
  });

  static const maxDots = 3;

  /// The preset picked last: the one the panel's row rings.
  final ProfileColour preset;

  /// Empty while the one dot has not been placed: it sits where [preset] is.
  final List<Offset> _dots;

  /// How strong the colours are, and how much grain lies over them: 0 to 1.
  final double strength;
  final double grain;

  /// The dots, the main one first.
  List<Offset> get dots =>
      _dots.isEmpty ? [fieldDot(Color(preset.argb))] : _dots;

  /// The main dot's colour: the preset's own, exactly, until the dot leaves
  /// the preset's place.
  ProfileColour get main {
    final dot = dots.first;
    return (dot - fieldDot(Color(preset.argb))).distance < 1e-9
        ? preset
        : ProfileColour.custom(fieldColour(dot).toARGB32());
  }

  /// Every dot's colour, the main one first.
  List<Color> get colours => [
    Color(main.argb),
    for (final dot in dots.skip(1)) fieldColour(dot),
  ];

  ProfileLook copyWith({
    ProfileColour? preset,
    List<Offset>? dots,
    double? strength,
    double? grain,
  }) => ProfileLook(
    preset: preset ?? this.preset,
    dots: dots ?? _dots,
    strength: strength ?? this.strength,
    grain: grain ?? this.grain,
  );

  /// Dot [index] put at [to]. The main one takes the others with it, so the
  /// colours stay in harmony: each keeps its angle from it, and how much
  /// further out it is.
  ProfileLook move(int index, Offset to) {
    final at = Offset(to.dx.clamp(0.0, 1.0), to.dy.clamp(0.0, 1.0));
    final old = dots;
    if (index != 0) {
      return copyWith(
        dots: [for (var i = 0; i < old.length; i++) i == index ? at : old[i]],
      );
    }
    final from = old.first - _centre;
    final next = at - _centre;
    final turn = next.direction - from.direction;
    final out = next.distance - from.distance;
    return copyWith(
      dots: [
        at,
        for (final dot in old.skip(1))
          _at(
            (dot - _centre).direction + turn,
            ((dot - _centre).distance + out).clamp(_narrowest, _widest),
          ),
      ],
    );
  }

  /// One dot more: 40° one side of the main one, then 40° the other.
  ProfileLook add() {
    final old = dots;
    if (old.length >= maxDots) return this;
    final main = old.first - _centre;
    final turn = (old.length == 1 ? 40 : -40) * math.pi / 180;
    return copyWith(
      dots: [
        ...old,
        _at(main.direction + turn, main.distance.clamp(.2, _widest)),
      ],
    );
  }

  ProfileLook remove() {
    final old = dots;
    return old.length < 2
        ? this
        : copyWith(dots: old.sublist(0, old.length - 1));
  }

  /// A preset picked: the main dot goes to it, the others with it.
  ProfileLook pick(ProfileColour colour) =>
      move(0, fieldDot(Color(colour.argb))).copyWith(preset: colour);

  Map<String, dynamic> toJson() => {
    if (_dots.isNotEmpty)
      'dots': [
        for (final d in _dots) [d.dx, d.dy],
      ],
    'strength': strength,
    'grain': grain,
  };

  /// What was saved, [json], of a profile whose preset is [preset]. A profile
  /// saved before looks has none, and whatever cannot be read is left at what
  /// such a profile gets: one dot on its colour.
  factory ProfileLook.fromJson(ProfileColour preset, Object? json) {
    if (json is! Map) return ProfileLook(preset: preset);
    double share(Object? value) =>
        value is num && value.isFinite ? value.clamp(0, 1).toDouble() : .5;
    final dots = json['dots'];
    return ProfileLook(
      preset: preset,
      dots: [
        if (dots is List)
          for (final dot in dots.take(maxDots))
            if (dot case [final num x, final num y]) Offset(share(x), share(y)),
      ],
      strength: share(json['strength']),
      grain: share(json['grain']),
    );
  }
}
