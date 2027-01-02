// Turns an SVG file into a drawing, and refuses one that asks for more than
// there is. No Flutter here: it runs in an isolate of its own.

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_graphics_compiler/vector_graphics_compiler.dart' as svg;
import 'package:xml/xml.dart';

/// A picture past a cap, in words to show.
class PictureRefused implements Exception {
  const PictureRefused(this.message);

  final String message;
}

const svgTooComplex = PictureRefused('This SVG is too complex to draw.');

const lfsPointer = PictureRefused(
  'This is a Git LFS pointer, not the picture itself.',
);

/// Whether [bytes] are what Git LFS keeps in a repository in a file's place.
bool isLfsPointer(Uint8List bytes) {
  const start = 'version https://git-lfs.github.com/spec/';
  return bytes.length >= start.length &&
      String.fromCharCodes(bytes, 0, start.length) == start;
}

/// At most [most] things at a time, the rest waiting their turn.
class Turns {
  Turns(this.most) : _free = most;

  final int most;
  int _free;
  final _waiting = <Completer<bool>>[];

  /// True once it is the caller's turn, after which [done] must be called;
  /// false where [cancelled] came first.
  Future<bool> take(Future<void> cancelled) {
    final turn = Completer<bool>();
    _waiting.add(turn);
    cancelled.then((_) {
      if (_waiting.remove(turn)) turn.complete(false);
    });
    _admit();
    return turn.future;
  }

  void done() {
    _free++;
    _admit();
  }

  void _admit() {
    while (_free > 0 && _waiting.isNotEmpty) {
      _free--;
      _waiting.removeAt(0).complete(true);
    }
  }
}

/// A drawing, the size the file gives it, the pictures it holds and how many
/// pixels its pattern tiles are painted into, all uses counted.
typedef CompiledSvg = ({
  Uint8List drawing,
  double width,
  double height,
  List<Uint8List> images,
  double tiles,
});

/// What a few hundred bytes of SVG may ask for. Elements, with what `<use>`
/// and `url(#…)` repeat counted every time and long path data as many.
const _mostWeight = 500 * 1000;
const _mostDepth = 256;

/// Hard caps on the expanded instruction stream produced by the compiler.
const _mostCommands = 50 * 1000;
const _mostPathVerbs = 250 * 1000;
const _mostTextChars = 200 * 1000;
const _mostTextCommands = 2 * 1000;
const _mostVertices = 250 * 1000;
const _mostDrawingBytes = 4 * 1024 * 1024;

/// Float32-safe bounds on the compiled SVG's viewport size.
const _minDimension = 1e-3;
const _maxDimension = 1e7;

/// Bounds on a single `<pattern>` tile's side length.
const _minPatternSide = 0.5;
const _maxPatternSide = 8192.0;

/// Each dash of a line is a piece of path of its own.
const _mostDashes = 100 * 1000;

/// A dash cycle shorter than this looks solid, and can be too short to move
/// along its line at all, which never ends.
const _shortestCycle = 0.01;
const _mostCoordinate = 1e7;

/// Each opacity group and mask is a layer painted apart.
const _mostLayers = 200;

/// Structural, geometry, and reference attributes that must not be smuggled
/// through `style="..."`.
const _nonStyleKeys = {
  'id',
  'href',
  'xlink:href',
  'd',
  'points',
  'clip-path',
  'mask',
  'filter',
  'width',
  'height',
  'viewBox',
};

/// Structural attributes where `'inherit'` is meaningless and would only
/// create a parser differential with `vector_graphics_compiler`.
const _nonInheritKeys = {
  'id',
  'href',
  'd',
  'points',
  'width',
  'height',
  'viewBox',
};

/// Throws [PictureRefused] past a limit, and whatever the parser or the
/// compiler threw for a file that is no SVG.
CompiledSvg compileSvg(Uint8List bytes) {
  // What is checked here is what gets compiled: the file is written out again
  // from what was read, without its DOCTYPE.
  final root = XmlDocument.parse(utf8.decode(bytes, allowMalformed: true))
      .rootElement;
  _checkExpanded(root);
  _sanitizeAttributes(root);
  _sized(root);
  _checkDashes(root);
  final xml = root.toXmlString();
  final found = svg.parseWithoutOptimizers(xml);
  if (!(found.width >= _minDimension &&
      found.width <= _maxDimension &&
      found.height >= _minDimension &&
      found.height <= _maxDimension)) {
    throw svgTooComplex;
  }
  if (found.commands.length > _mostCommands) throw svgTooComplex;
  var tiles = 0.0;
  var layers = 0;
  var pathVerbs = 0;
  var textChars = 0;
  var textCommands = 0;
  var vertices = 0;
  for (final command in found.commands) {
    switch (command.type) {
      case svg.DrawCommandType.path || svg.DrawCommandType.clip:
        pathVerbs += found.paths[command.objectId!].commands.length;
        if (pathVerbs > _mostPathVerbs) throw svgTooComplex;
      case svg.DrawCommandType.text:
        textCommands++;
        textChars += found.text[command.objectId!].text.length;
        if (textCommands > _mostTextCommands || textChars > _mostTextChars) {
          throw svgTooComplex;
        }
      case svg.DrawCommandType.vertices:
        vertices += found.vertices[command.objectId!].vertices.length;
        if (vertices > _mostVertices) throw svgTooComplex;
      case svg.DrawCommandType.pattern:
        final tile = found.patternData[command.patternDataId!];
        final w = tile.width;
        final h = tile.height;
        if (!(w >= _minPatternSide &&
            w <= _maxPatternSide &&
            h >= _minPatternSide &&
            h <= _maxPatternSide)) {
          throw svgTooComplex;
        }
        tiles += w.round() * h.round();
      case svg.DrawCommandType.saveLayer || svg.DrawCommandType.mask:
        layers++;
        if (layers > _mostLayers) throw svgTooComplex;
      default:
    }
  }
  final drawing = svg.encodeSvg(
    xml: xml,
    debugName: 'svg',
    enableClippingOptimizer: false,
    enableMaskingOptimizer: false,
    enableOverdrawOptimizer: false,
  );
  if (drawing.length > _mostDrawingBytes) throw svgTooComplex;
  return (
    drawing: drawing,
    width: found.width,
    height: found.height,
    images: [for (final image in found.images) image.data],
    tiles: tiles,
  );
}

/// The value of [name] as the compiler reads it: by its local name alone,
/// including entries unpacked from `style="..."` and skipping `'inherit'`.
String? _value(XmlElement element, String name) {
  String? value;
  for (final attribute in element.attributes) {
    final raw = attribute.value.trim();
    if (attribute.name.local == 'style') {
      for (final entry in raw.split(';')) {
        final colon = entry.indexOf(':');
        if (colon < 0) continue;
        final key = entry.substring(0, colon).trim();
        if (key != name) continue;
        final part = entry.substring(colon + 1).trim();
        if (part != 'inherit') value = part;
      }
    } else if (attribute.name.local == name && raw != 'inherit') {
      value = raw;
    }
  }
  return value;
}

/// Strips structural/geometry/reference keys out of `style="..."` and removes
/// non-presentation `'inherit'` attributes so the compiler cannot see anything
/// `_checkExpanded` did not account for.
void _sanitizeAttributes(XmlElement root) {
  for (final element in [root, ...root.descendantElements]) {
    for (final attribute in element.attributes.toList()) {
      final name = attribute.name.local;
      if (name == 'style') {
        final kept = <String>[];
        for (final entry in attribute.value.split(';')) {
          final trimmed = entry.trim();
          if (trimmed.isEmpty) continue;
          final colon = trimmed.indexOf(':');
          if (colon < 0) continue;
          final key = trimmed.substring(0, colon).trim();
          final val = trimmed.substring(colon + 1).trim();
          if (_nonStyleKeys.contains(key) || val == 'inherit') continue;
          kept.add('$key: $val');
        }
        if (kept.isEmpty) {
          element.attributes.remove(attribute);
        } else {
          attribute.value = kept.join(';');
        }
      } else if (_nonInheritKeys.contains(name) &&
          attribute.value.trim() == 'inherit') {
        element.attributes.remove(attribute);
      }
    }
  }
}

final _urls = RegExp(r'url\(#([^)]*)\)');

/// How much is drawn once every reference is followed.
///
/// ponytail: an upper bound, not a count. A reference on a group counts once
/// for every element under it, and one that leads back to itself is refused.
void _checkExpanded(XmlElement root) {
  // Without recursion, which the walk after this one does.
  final stack = [(root, 0)];
  while (stack.isNotEmpty) {
    final (element, depth) = stack.removeLast();
    if (depth > _mostDepth) throw svgTooComplex;
    for (final child in element.childElements) {
      stack.add((child, depth + 1));
    }
  }
  final ids = <String, XmlElement>{};
  for (final element in [root, ...root.descendantElements]) {
    if (_value(element, 'id') case final id?) ids[id.trim()] = element;
  }
  final known = <XmlElement, ({int weight, int leaves, bool hasPattern})>{};
  final open = <XmlElement>{};

  Iterable<XmlElement> urlsOf(XmlElement element) sync* {
    for (final attribute in element.attributes) {
      for (final match in _urls.allMatches(attribute.value)) {
        if (ids[match[1]] case final target?) yield target;
      }
    }
  }

  ({int weight, int leaves, bool hasPattern}) cost(
    XmlElement element,
    int depth,
  ) {
    if (known[element] case final cost?) return cost;
    if (depth > 2 * _mostDepth || !open.add(element)) throw svgTooComplex;
    final isPattern = element.name.local == 'pattern';
    var long =
        (_value(element, 'd')?.length ?? 0) +
        (_value(element, 'points')?.length ?? 0);
    for (final child in element.children) {
      if (child case XmlText(:final value) || XmlCDATA(:final value)) {
        long += value.length;
      }
    }
    var weight = 1 + long ~/ 16;
    var leaves = 0;
    var childPattern = false;
    void add(int more) {
      weight += more;
      if (weight > _mostWeight) throw svgTooComplex;
    }

    for (final child in element.childElements) {
      final under = cost(child, depth + 1);
      add(under.weight);
      leaves = math.min(leaves + under.leaves, _mostWeight);
      if (under.hasPattern) childPattern = true;
    }
    if (element.name.local == 'use') {
      final href = _value(element, 'href')?.trim() ?? '';
      final target = href.startsWith('#') ? ids[href.substring(1)] : null;
      if (target != null) {
        final used = cost(target, depth + 1);
        add(used.weight);
        leaves = math.min(leaves + used.leaves, _mostWeight);
        if (used.hasPattern) childPattern = true;
        // What it was given where it stands goes wherever it is used.
        for (
          var above = target.parentElement;
          above != null;
          above = above.parentElement
        ) {
          for (final ref in urlsOf(above)) {
            final refCost = cost(ref, depth + 1);
            add(refCost.weight * used.leaves);
            if (refCost.hasPattern) childPattern = true;
          }
        }
      }
    }
    leaves = math.max(1, leaves);
    for (final ref in urlsOf(element)) {
      final refCost = cost(ref, depth + 1);
      add(refCost.weight * leaves);
      if (refCost.hasPattern) childPattern = true;
    }
    if (isPattern && childPattern) throw svgTooComplex;
    open.remove(element);
    return known[element] = (
      weight: weight,
      leaves: leaves,
      hasPattern: isPattern || childPattern,
    );
  }

  cost(root, 0);
}

final _length = RegExp(
  r'^\s*\+?(\d+\.?\d*(?:[eE][+-]?\d+)?|\.\d+(?:[eE][+-]?\d+)?)'
  r'(px|pt|pc|mm|cm|in|em|ex)?\s*$',
);

/// The units the parser does not know, in pixels.
const _units = {'mm': 96 / 25.4, 'cm': 96 / 2.54, 'in': 96.0, 'pc': 16.0};

/// A file that says no size of its own gets the usual one, as a browser does.
void _sized(XmlElement root) {
  if ((_value(root, 'viewBox') ?? '').trim().isNotEmpty) return;
  for (final (name, usual) in const [('width', '300'), ('height', '150')]) {
    final said = _length.firstMatch(_value(root, name) ?? '');
    if (said == null || !(double.parse(said[1]!) > 0)) {
      root.setAttribute(name, usual);
    } else if (_units[said[2]] case final unit?) {
      root.setAttribute(name, '${double.parse(said[1]!) * unit}');
    }
  }
}

final _dash = RegExp(r'^\+?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?(px)?$');

/// The dashes a unit of length makes and the length of one cycle, or null for
/// an array that is not plain numbers, none below zero and not all zero: a
/// browser draws such a line solid, and the compiler may never come back from
/// one.
({double rate, double cycle})? _cycle(String value) {
  var count = 0;
  var cycle = 0.0;
  for (final part in value.trim().split(RegExp(r'[ ,]+'))) {
    if (!_dash.hasMatch(part)) return null;
    final length = double.parse(part.replaceAll('px', ''));
    if (!length.isFinite) return null;
    cycle += length;
    count++;
  }
  return cycle > 0 ? (rate: count / cycle, cycle: cycle) : null;
}

/// Takes out every dash array under [root] that [keep] does not want.
void _eachDash(XmlElement root, bool Function(String value) keep) {
  for (final element in [root, ...root.descendantElements]) {
    for (final attribute in element.attributes.toList()) {
      final name = attribute.name.local;
      if (name == 'stroke-dasharray') {
        if (!keep(attribute.value)) element.attributes.remove(attribute);
      } else if (name == 'style' && attribute.value.contains('dasharray')) {
        attribute.value = [
          for (final style in attribute.value.split(';'))
            if (style.split(':') case [final key, final value, ...]
                when key.trim() != 'stroke-dasharray' || keep(value))
              style,
        ].join(';');
      }
    }
  }
}

/// Refuses dashes by the million before the compiler makes them, and takes
/// out the ones that cannot be bounded.
void _checkDashes(XmlElement root) {
  var rate = 0.0;
  var kept = false;
  _eachDash(root, (value) {
    final said = value.trim();
    if (said == 'none' || said == 'inherit' || said.isEmpty) return true;
    final cycle = _cycle(said);
    if (cycle == null || cycle.cycle < _shortestCycle) return false;
    rate = math.max(rate, cycle.rate);
    return kept = true;
  });
  if (!kept) return;
  // A pattern's lines are written once however often they are dashed, so
  // they cannot be measured below.
  if (root.descendantElements.any((e) => e.name.local == 'pattern')) {
    _eachDash(root, (_) => false);
    return;
  }
  // Measured where the compiler dashes them, after every transform, from a
  // copy with no dashes at all.
  final plain = root.copy();
  _eachDash(plain, (_) => false);
  final found = svg.parseWithoutOptimizers(plain.toXmlString());
  var length = 0.0;
  var far = 0.0;
  for (final command in found.commands) {
    if (command.type != svg.DrawCommandType.path ||
        found.paints[command.paintId!].stroke == null) {
      continue;
    }
    var x = 0.0, y = 0.0, startX = 0.0, startY = 0.0;
    void to(double nextX, double nextY) {
      final dx = nextX - x, dy = nextY - y;
      length += math.sqrt(dx * dx + dy * dy);
      far = math.max(far, math.max(nextX.abs(), nextY.abs()));
      x = nextX;
      y = nextY;
    }

    for (final step in found.paths[command.objectId!].commands) {
      switch (step) {
        case svg.MoveToCommand():
          x = startX = step.x;
          y = startY = step.y;
          far = math.max(far, math.max(x.abs(), y.abs()));
        case svg.LineToCommand():
          to(step.x, step.y);
        // Its control points' line is never shorter than the curve.
        case svg.CubicToCommand():
          to(step.x1, step.y1);
          to(step.x2, step.y2);
          to(step.x3, step.y3);
        case svg.CloseCommand():
          to(startX, startY);
      }
    }
  }
  // Written so that a length or a place that is no number is refused too.
  if (!(length * rate <= _mostDashes && far <= _mostCoordinate)) {
    throw svgTooComplex;
  }
}
