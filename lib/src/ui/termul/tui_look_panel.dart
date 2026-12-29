// Jeansh's own, in termul's style: the Theme panel, where a profile's look is
// set, and the four controls it is made of. Each takes a mouse or a finger
// and the arrow keys, and names itself and its value to a screen reader.
//
// Each tells `onChanged` what a drag shows as it goes, and `onChangeEnd` what
// is chosen: at the end of a drag, or at once for a tap or a key.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/profile_look.dart';
import '../tui.dart' show tuiContrasted;
import 'termul_theme.dart';
import 'tui_swatch.dart';
import 'tui_tooltip.dart';

const _white = Color(0xFFFFFFFF);
const _black = Color(0xFF000000);

/// An arrow key's step of the field, and of a slider or a dial.
const _dotStep = .02;
const _valueStep = .05;

/// What a screen reader's swipe turns a dot by: ten degrees of hue.
const _turn = 10 * math.pi / 180;

/// [look]'s colours mixed, lightened or darkened until they show on the panel.
Color _shade(ProfileLook look, BuildContext context) =>
    tuiContrasted(look.mix, TermulThemeData.of(context).palette.panel, 3);

/// The colour field, the presets, the strength and the grain; without its
/// [texture], or for [oneColour] alone.
class TuiLookPanel extends StatelessWidget {
  const TuiLookPanel({
    super.key,
    required this.look,
    required this.onChanged,
    required this.onChangeEnd,
    this.texture = true,
    this.oneColour = false,
    this.footer,
  });

  final ProfileLook look;
  final ValueChanged<ProfileLook> onChanged;
  final ValueChanged<ProfileLook> onChangeEnd;

  /// Under the controls, inside the panel's frame.
  final Widget? footer;

  /// Whether there is a grain dial.
  final bool texture;

  /// Only the main dot, and none added or taken away.
  final bool oneColour;

  static const width = 320.0;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final shade = _shade(look, context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: width),
      child: Container(
        padding: const EdgeInsets.all(15),
        decoration: BoxDecoration(
          color: p.panel,
          border: Border.all(color: p.border),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TuiColourField(
              look: look,
              onChanged: onChanged,
              onChangeEnd: onChangeEnd,
              oneColour: oneColour,
            ),
            const SizedBox(height: 16),
            TuiPresetRow(
              look: look,
              onPick: (colour) => onChangeEnd(look.pick(colour)),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: TuiWaveSlider(
                    semanticLabel: 'Colour strength',
                    value: look.strength,
                    color: shade,
                    onChanged: (v) => onChanged(look.copyWith(strength: v)),
                    onChangeEnd: (v) => onChangeEnd(look.copyWith(strength: v)),
                  ),
                ),
                if (texture) ...[
                  const SizedBox(width: 12),
                  TuiGrainDial(
                    semanticLabel: 'Grain',
                    value: look.grain,
                    color: shade,
                    onChanged: (v) => onChanged(look.copyWith(grain: v)),
                    onChangeEnd: (v) => onChangeEnd(look.copyWith(grain: v)),
                  ),
                ],
              ],
            ),
            if (footer != null) ...[const SizedBox(height: 16), footer!],
          ],
        ),
      ),
    );
  }
}

/// A focusable control the arrow keys move: [onStep] takes one step right or
/// down as 1.
class _Arrows extends StatefulWidget {
  const _Arrows({required this.onStep, required this.builder});

  final void Function(int dx, int dy) onStep;
  final Widget Function(bool focused, VoidCallback focus) builder;

  @override
  State<_Arrows> createState() => _ArrowsState();
}

class _ArrowsState extends State<_Arrows> {
  final _node = FocusNode();
  bool _lit = false;

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final step = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => const (-1, 0),
      LogicalKeyboardKey.arrowRight => const (1, 0),
      LogicalKeyboardKey.arrowUp => const (0, -1),
      LogicalKeyboardKey.arrowDown => const (0, 1),
      _ => null,
    };
    if (step == null) return KeyEventResult.ignored;
    if (event is! KeyUpEvent) widget.onStep(step.$1, step.$2);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _node,
    onKeyEvent: _key,
    // Lit for the keyboard alone: a click focuses it too.
    onFocusChange: (focused) => setState(
      () => _lit =
          focused &&
          FocusManager.instance.highlightMode == FocusHighlightMode.traditional,
    ),
    child: widget.builder(_lit, _node.requestFocus),
  );
}

/// A drag that is the control's from the press, so a page under it does not
/// scroll away with it.
class _Held extends StatelessWidget {
  const _Held({
    required this.onDown,
    required this.onMove,
    required this.onUp,
    required this.child,
  });

  final ValueChanged<PointerDownEvent> onDown;
  final ValueChanged<PointerMoveEvent> onMove;
  final VoidCallback onUp;
  final Widget child;

  @override
  Widget build(BuildContext context) => RawGestureDetector(
    behavior: HitTestBehavior.opaque,
    gestures: {
      EagerGestureRecognizer:
          GestureRecognizerFactoryWithHandlers<EagerGestureRecognizer>(
            EagerGestureRecognizer.new,
            (_) {},
          ),
    },
    child: Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: onDown,
      onPointerMove: onMove,
      onPointerUp: (_) => onUp(),
      onPointerCancel: (_) => onUp(),
      child: child,
    ),
  );
}

/// The colour field: a dot's place is its colour, and − and + take a dot
/// away or add one. For [oneColour] there is the main dot alone.
class TuiColourField extends StatelessWidget {
  const TuiColourField({
    super.key,
    required this.look,
    required this.onChanged,
    required this.onChangeEnd,
    this.oneColour = false,
  });

  final ProfileLook look;
  final ValueChanged<ProfileLook> onChanged;
  final ValueChanged<ProfileLook> onChangeEnd;
  final bool oneColour;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final count = oneColour ? 1 : look.dots.length;
    final ground = Color.lerp(
      p.isLight ? _white : const Color(0xFF1B1C22),
      oneColour ? Color(look.main.argb) : look.mix,
      p.isLight ? .12 : .22,
    )!;
    return AspectRatio(
      aspectRatio: 1,
      child: LayoutBuilder(
        builder: (context, box) {
          final side = box.maxWidth;
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: CustomPaint(
                  painter: _Grid(ground, p.text.withValues(alpha: .14)),
                ),
              ),
              // The main one last, so it is on top.
              for (var i = count - 1; i >= 0; i--)
                _FieldDot(
                  key: ValueKey(i),
                  index: i,
                  side: side,
                  look: look,
                  onChanged: onChanged,
                  onChangeEnd: onChangeEnd,
                ),
              if (!oneColour)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 8,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      TuiIconButton(
                        icon: '−',
                        data: Icons.remove,
                        tooltip: 'Remove a colour',
                        size: 32,
                        onPressed: count > 1
                            ? () => onChangeEnd(look.remove())
                            : null,
                      ),
                      const SizedBox(width: 8),
                      TuiIconButton(
                        icon: '+',
                        data: Icons.add,
                        tooltip: 'Add a colour',
                        size: 32,
                        onPressed: count < ProfileLook.maxDots
                            ? () => onChangeEnd(look.add())
                            : null,
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _Grid extends CustomPainter {
  const _Grid(this.ground, this.speck);

  final Color ground;
  final Color speck;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12)),
      Paint()..color = ground,
    );
    final paint = Paint()..color = speck;
    for (var x = 8.0; x < size.width - 4; x += 8) {
      for (var y = 8.0; y < size.height - 4; y += 8) {
        canvas.drawCircle(Offset(x, y), 1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_Grid old) => old.ground != ground || old.speck != speck;
}

class _FieldDot extends StatefulWidget {
  const _FieldDot({
    super.key,
    required this.index,
    required this.side,
    required this.look,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final int index;
  final double side;
  final ProfileLook look;
  final ValueChanged<ProfileLook> onChanged;
  final ValueChanged<ProfileLook> onChangeEnd;

  @override
  State<_FieldDot> createState() => _FieldDotState();
}

class _FieldDotState extends State<_FieldDot> {
  /// The look and the pointer's place when the drag began: each move is taken
  /// from there, so a dot stopped at an edge comes back as it went.
  ProfileLook? _start;
  Offset _from = Offset.zero;
  ProfileLook? _now;

  Offset get _at => widget.look.dots[widget.index];

  void _up() {
    final now = _now;
    setState(() => _start = _now = null);
    if (now != null) widget.onChangeEnd(now);
  }

  String _say(Offset at) {
    final hsl = HSLColor.fromColor(
      widget.index == 0 && at == _at
          ? Color(widget.look.main.argb)
          : fieldColour(at),
    );
    return 'Hue ${hsl.hue.round() % 360}, '
        'saturation ${(hsl.saturation * 100).round()}%';
  }

  Offset _turned(double by) {
    const centre = Offset(.5, .5);
    final from = _at - centre;
    return centre + Offset.fromDirection(from.direction + by, from.distance);
  }

  /// Where a turn [by] would leave the dot: one next to another stays there.
  Offset _after(double by) =>
      widget.look.move(widget.index, _turned(by)).dots[widget.index];

  @override
  Widget build(BuildContext context) {
    final main = widget.index == 0;
    final size = main ? 36.0 : 20.0;
    final box = size + 8;
    final colour = main
        ? Color(widget.look.main.argb)
        : widget.look.colours[widget.index];
    return Positioned(
      left: _at.dx * widget.side - box / 2,
      top: _at.dy * widget.side - box / 2,
      width: box,
      height: box,
      child: _Arrows(
        onStep: (dx, dy) => widget.onChangeEnd(
          widget.look.move(
            widget.index,
            _at + Offset(dx.toDouble(), dy.toDouble()) * _dotStep,
          ),
        ),
        builder: (focused, focus) => Semantics(
          container: true,
          slider: true,
          label: '${const ['Main', 'Second', 'Third'][widget.index]} colour',
          value: _say(_at),
          increasedValue: _say(_after(_turn)),
          decreasedValue: _say(_after(-_turn)),
          onIncrease: () => widget.onChangeEnd(
            widget.look.move(widget.index, _turned(_turn)),
          ),
          onDecrease: () => widget.onChangeEnd(
            widget.look.move(widget.index, _turned(-_turn)),
          ),
          child: MouseRegion(
            cursor: _start == null
                ? SystemMouseCursors.grab
                : SystemMouseCursors.grabbing,
            child: _Held(
              onDown: (event) {
                focus();
                setState(() {
                  _start = widget.look;
                  _from = event.position;
                });
              },
              onMove: (event) {
                final start = _start;
                if (start == null) return;
                _now = start.move(
                  widget.index,
                  start.dots[widget.index] +
                      (event.position - _from) / widget.side,
                );
                widget.onChanged(_now!);
              },
              onUp: _up,
              child: Center(
                child: CustomPaint(
                  size: Size.square(size),
                  painter: _Dot(
                    colour: colour,
                    ring: _start != null || focused,
                    halo: TermulThemeData.of(context).palette.text
                        .withValues(alpha: .6),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A dot with its white edge, ringed while it is held.
class _Dot extends CustomPainter {
  const _Dot({required this.colour, required this.ring, required this.halo});

  final Color colour;
  final bool ring;
  final Color halo;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    final radius = size.width / 2;
    final edge = size.width > 24 ? 3.0 : 2.0;
    canvas.drawCircle(
      centre + const Offset(0, 2),
      radius,
      Paint()
        ..color = _black.withValues(alpha: .2)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4),
    );
    canvas.drawCircle(centre, radius, Paint()..color = _white);
    canvas.drawCircle(centre, radius - edge, Paint()..color = colour);
    if (ring) {
      canvas.drawCircle(
        centre,
        radius + 9,
        Paint()
          ..color = halo
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
  }

  @override
  bool shouldRepaint(_Dot old) =>
      old.colour != colour || old.ring != ring || old.halo != halo;
}

/// Nine presets to a page, with arrows to the other pages. The one picked
/// last is ringed, and shows the look's colours mixed.
class TuiPresetRow extends StatefulWidget {
  const TuiPresetRow({super.key, required this.look, required this.onPick});

  final ProfileLook look;
  final ValueChanged<ProfileColour> onPick;

  @override
  State<TuiPresetRow> createState() => _TuiPresetRowState();
}

class _TuiPresetRowState extends State<TuiPresetRow> {
  static const _per = ProfileColour.presetsPerPage;
  static final _pages = (ProfileColour.presets.length / _per).ceil();

  late int _page = _pageOf(widget.look.preset);

  static int _pageOf(ProfileColour colour) =>
      math.max(0, ProfileColour.presets.indexOf(colour)) ~/ _per;

  @override
  void didUpdateWidget(TuiPresetRow old) {
    super.didUpdateWidget(old);
    if (old.look.preset != widget.look.preset) {
      _page = _pageOf(widget.look.preset);
    }
  }

  void _turnPage(int by) => setState(() => _page = (_page + by) % _pages);

  void _step(int by) {
    const presets = ProfileColour.presets;
    final next = presets.indexOf(widget.look.preset) + by;
    widget.onPick(presets[next % presets.length]);
  }

  Widget _arrow(IconData data, String tooltip, int by) => TuiIconButton(
    icon: by < 0 ? '‹' : '›',
    data: data,
    tooltip: tooltip,
    size: 20,
    iconSize: 18,
    onPressed: () => _turnPage(by),
  );

  @override
  Widget build(BuildContext context) => _Arrows(
    onStep: (dx, _) {
      if (dx != 0) _step(dx);
    },
    builder: (_, focus) => Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Colour presets',
      value: widget.look.preset.label,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _arrow(Icons.chevron_left, 'Previous colours', -1),
            const SizedBox(width: 2),
            for (final colour
                in ProfileColour.presets.skip(_page * _per).take(_per))
              TuiSwatch(
                color: colour == widget.look.preset
                    ? widget.look.mix
                    : Color(colour.argb),
                label: colour.label,
                selected: colour == widget.look.preset,
                size: 27,
                ownRing: true,
                onTap: () {
                  focus();
                  widget.onPick(colour);
                },
              ),
            const SizedBox(width: 2),
            _arrow(Icons.chevron_right, 'More colours', 1),
          ],
        ),
      ),
    ),
  );
}

String _percent(double value) => '${(value * 100).round()}%';

/// What the slider and the dial say of themselves to a screen reader.
Widget _value({
  required String label,
  required double value,
  required ValueChanged<double> onChangeEnd,
  required Widget child,
}) {
  final more = math.min(1.0, value + _valueStep);
  final less = math.max(0.0, value - _valueStep);
  return Semantics(
    container: true,
    slider: true,
    label: label,
    value: _percent(value),
    increasedValue: _percent(more),
    decreasedValue: _percent(less),
    onIncrease: () => onChangeEnd(more),
    onDecrease: () => onChangeEnd(less),
    child: child,
  );
}

/// How strong the colours are: a high wave up to the handle, a flat one past
/// it.
class TuiWaveSlider extends StatefulWidget {
  const TuiWaveSlider({
    super.key,
    required this.value,
    required this.color,
    required this.onChanged,
    required this.onChangeEnd,
    required this.semanticLabel,
  });

  final double value;
  final Color color;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final String semanticLabel;

  static const height = 40.0;
  static const thumb = 16.0;

  @override
  State<TuiWaveSlider> createState() => _TuiWaveSliderState();
}

class _TuiWaveSliderState extends State<TuiWaveSlider> {
  double? _now;

  void _end() {
    final now = _now;
    _now = null;
    if (now != null) widget.onChangeEnd(now);
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return _Arrows(
      onStep: (dx, dy) => widget.onChangeEnd(
        (widget.value + (dx - dy) * _valueStep).clamp(0.0, 1.0),
      ),
      builder: (focused, focus) => _value(
        label: widget.semanticLabel,
        value: widget.value,
        onChangeEnd: widget.onChangeEnd,
        child: LayoutBuilder(
          builder: (context, box) {
            double at(Offset local) =>
                ((local.dx - TuiWaveSlider.thumb / 2) /
                        (box.maxWidth - TuiWaveSlider.thumb))
                    .clamp(0.0, 1.0);
            void drag(Offset local) => widget.onChanged(_now = at(local));
            return MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                excludeFromSemantics: true,
                onTapUp: (tap) {
                  focus();
                  widget.onChangeEnd(at(tap.localPosition));
                },
                onHorizontalDragStart: (drag) => focus(),
                onHorizontalDragUpdate: (d) => drag(d.localPosition),
                onHorizontalDragEnd: (_) => _end(),
                onHorizontalDragCancel: _end,
                child: CustomPaint(
                  size: Size(box.maxWidth, TuiWaveSlider.height),
                  painter: _Wave(
                    value: widget.value,
                    color: widget.color,
                    flat: TermulInputs.strong(p),
                    edge: focused ? p.accent : p.border,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Wave extends CustomPainter {
  const _Wave({
    required this.value,
    required this.color,
    required this.flat,
    required this.edge,
  });

  final double value;
  final Color color;
  final Color flat;
  final Color edge;

  @override
  void paint(Canvas canvas, Size size) {
    final mid = size.height / 2;
    const half = TuiWaveSlider.thumb / 2;
    final x = half + value * (size.width - TuiWaveSlider.thumb);
    canvas.drawRRect(
      RRect.fromLTRBR(
        0,
        mid - 5,
        size.width,
        mid + 5,
        const Radius.circular(5),
      ),
      Paint()..color = flat.withValues(alpha: .4),
    );
    void wave(
      double from,
      double to,
      double height,
      double length,
      double width,
      Color color,
    ) {
      if (to <= from) return;
      double y(double i) => mid + math.sin(i / length * 2 * math.pi) * height;
      final path = Path()..moveTo(from, y(from));
      for (var i = from + 1; i <= to; i++) {
        path.lineTo(i, y(i));
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round,
      );
    }

    wave(x, size.width - 4, 3, 24, 3, flat);
    wave(3, x, 14, 40, 5, color);
    final thumb = RRect.fromLTRBR(
      x - half,
      0,
      x + half,
      size.height,
      const Radius.circular(half),
    );
    canvas.drawRRect(thumb, Paint()..color = _white);
    canvas.drawRRect(
      thumb,
      Paint()
        ..color = edge
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(_Wave old) =>
      old.value != value ||
      old.color != color ||
      old.flat != flat ||
      old.edge != edge;
}

/// How much grain: a knob turned clockwise from the top, a ring of dots lit
/// up to it.
class TuiGrainDial extends StatefulWidget {
  const TuiGrainDial({
    super.key,
    required this.value,
    required this.color,
    required this.onChanged,
    required this.onChangeEnd,
    required this.semanticLabel,
  });

  final double value;
  final Color color;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;
  final String semanticLabel;

  static const side = 56.0;

  @override
  State<TuiGrainDial> createState() => _TuiGrainDialState();
}

class _TuiGrainDialState extends State<TuiGrainDial> {
  double? _now;

  /// The share of a turn from the top to where [local] is.
  double _at(Offset local) {
    final from = local - const Offset(1, 1) * (TuiGrainDial.side / 2);
    return (math.atan2(from.dx, -from.dy) / (2 * math.pi)) % 1;
  }

  void _turn(double to) => widget.onChanged(_now = to);

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return _Arrows(
      onStep: (dx, dy) => widget.onChangeEnd(
        (widget.value + (dx - dy) * _valueStep).clamp(0.0, 1.0),
      ),
      builder: (focused, focus) => _value(
        label: widget.semanticLabel,
        value: widget.value,
        onChangeEnd: widget.onChangeEnd,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: _Held(
            onDown: (event) {
              focus();
              _turn(_at(event.localPosition));
            },
            onMove: (event) {
              final last = _now;
              if (last == null) return;
              final to = _at(event.localPosition);
              // Past the top it stops, rather than start again.
              _turn(
                last > .75 && to < .25
                    ? 1
                    : last < .25 && to > .75
                    ? 0
                    : to,
              );
            },
            onUp: () {
              final now = _now;
              _now = null;
              if (now != null) widget.onChangeEnd(now);
            },
            child: CustomPaint(
              size: const Size.square(TuiGrainDial.side),
              painter: _Knob(
                value: widget.value,
                color: widget.color,
                unlit: TermulInputs.strong(p),
                tick: p.isLight ? p.text : _white,
                ring: focused ? p.accent : null,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Knob extends CustomPainter {
  const _Knob({
    required this.value,
    required this.color,
    required this.unlit,
    required this.tick,
    this.ring,
  });

  final double value;
  final Color color;
  final Color unlit;
  final Color tick;
  final Color? ring;

  static const _dots = 16;
  static const _knob = 15.0;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = size.center(Offset.zero);
    Offset at(double turn, double radius) =>
        centre + Offset.fromDirection((turn - .25) * 2 * math.pi, radius);
    for (var i = 0; i < _dots; i++) {
      canvas.drawCircle(
        at(i / _dots, size.width / 2 - 2),
        1.5,
        Paint()..color = i < (value * _dots).round() ? color : unlit,
      );
    }
    canvas.drawCircle(centre, _knob, Paint()..color = const Color(0xFFC9C9CE));
    // The knob's grain: the same specks every time.
    final random = math.Random(7);
    for (var i = 0; i < 220; i++) {
      final speck =
          centre +
          Offset.fromDirection(
            random.nextDouble() * 2 * math.pi,
            math.sqrt(random.nextDouble()) * (_knob - 1),
          );
      canvas.drawCircle(
        speck,
        .5,
        Paint()..color = (i.isEven ? _white : const Color(0xFF6E6E76)),
      );
    }
    canvas.drawLine(
      at(value, _knob + 1),
      at(value, size.width / 2 - 2),
      Paint()
        ..color = tick
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round,
    );
    if (ring != null) {
      canvas.drawCircle(
        centre,
        _knob + 2,
        Paint()
          ..color = ring!
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
  }

  @override
  bool shouldRepaint(_Knob old) =>
      old.value != value ||
      old.color != color ||
      old.unlit != unlit ||
      old.tick != tick ||
      old.ring != ring;
}
