// Jeansh's own: what a profile's look is drawn with.

import 'package:flutter/material.dart';

import '../../models/profile_look.dart';
import '../tui.dart' show tuiContrast;

/// A look ready to draw: the gradient under the frame and the sidebar, how
/// much of the grain lies over it (0 to 1, as an opacity), and the ink of
/// their words and icons.
typedef LookPaint = ({
  LinearGradient gradient,
  double grain,
  Color ink,
  Color secondary,
});

/// The grain at a full dial.
const _mostGrain = .08;

const _white = Color(0xFFFFFFFF);
const _black = Color(0xFF000000);
const _darkInk = Color(0xFF16161D);

/// What secondary words are of the ink.
const _secondary = .72;

LookPaint lookPaint(ProfileLook look, Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final base = dark ? const Color(0xFF1E1E26) : const Color(0xFFF4F3F8);
  final strong = look.strength * look.strength;
  final amount = dark ? strong : .05 + .55 * strong;
  final grain = look.grain * _mostGrain;
  var stops = [
    for (final colour in look.colours) Color.lerp(base, colour, amount)!,
  ];

  // White or dark, whichever reads better on the main colour.
  final ink =
      tuiContrast(_white, stops.first) >= tuiContrast(_darkInk, stops.first)
      ? _white
      : _darkInk;
  final away = ink == _white ? _black : _white;
  final secondary = ink.withValues(alpha: _secondary);

  // Over a grain speck of the ink's own shade, the worst there is.
  bool reads(Color stop) {
    final ground = Color.lerp(stop, ink, grain)!;
    return tuiContrast(secondary, ground, over: ground) >= 4.5;
  }

  Color off(Color stop) => Color.lerp(stop, away, .02)!;

  // One ink for the whole of it: a stop it cannot be read on gives way.
  Color readable(Color stop) {
    while (!reads(stop)) {
      stop = off(stop);
    }
    return stop;
  }

  stops = [for (final stop in stops) readable(stop)];
  // So do two stops with a colour between them that it cannot be read on.
  while (!lookBetween(stops).every(reads)) {
    stops = [for (final stop in stops) off(stop)];
  }

  return (
    gradient: LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: stops.length == 1 ? [stops.first, stops.first] : stops,
    ),
    grain: grain,
    ink: ink,
    secondary: secondary,
  );
}

/// Points along the gradient between [stops].
Iterable<Color> lookBetween(List<Color> stops) sync* {
  for (var i = 1; i < stops.length; i++) {
    for (var t = 1; t < 16; t++) {
      yield Color.lerp(stops[i - 1], stops[i], t / 16)!;
    }
  }
}
