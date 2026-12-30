import 'package:flutter/widgets.dart';

/// Text that is there and takes no room: the characters stay, for a line to
/// break and a word to be picked by as they read.
const tuiUnseen = TextStyle(fontSize: 0.01, letterSpacing: 0, wordSpacing: 0);

/// Over zero width spaces: no tracking, which would give each of them room.
const tuiUnspaced = TextStyle(letterSpacing: 0);
