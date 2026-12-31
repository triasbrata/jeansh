// Jeansh's own: a panel laid over the page from the window's left edge.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

/// [child] over the page, [inset] from the left, the top and the foot. It
/// slides in from behind the window's left edge as it fades in, and leaves the
/// same way, taking no clicks and gone for a screen reader; turned round
/// half-way it goes on from where it is. Once out it is gone from the tree.
/// With animations off it is there, or gone, at once.
class TuiSlideOver extends StatefulWidget {
  const TuiSlideOver({
    super.key,
    required this.shown,
    required this.width,
    this.inset = 0,
    this.scrim,
    this.onArrived,
    this.onGone,
    required this.builder,
    required this.child,
  });

  static const enter = Duration(milliseconds: 150);
  static const leave = Duration(milliseconds: 100);

  final bool shown;

  /// The panel's, all of which starts out left of the window.
  final double width;
  final double inset;

  /// Behind the panel, fading with it.
  final Widget? scrim;

  /// It has come to its place. With animations off this is called during a
  /// build, so it must not ask for another.
  final VoidCallback? onArrived;

  /// It has left. Like [onArrived] this can be called during a build: with
  /// animations off, and when it is sent back before it has moved.
  final VoidCallback? onGone;

  /// What is drawn round [child], given how far the panel is from its place
  /// (0 at rest, less on the way). Built on every frame of the slide, which
  /// [child] is not.
  final Widget Function(BuildContext context, double offset, Widget child)
  builder;

  final Widget child;

  @override
  State<TuiSlideOver> createState() => TuiSlideOverState();
}

class TuiSlideOverState extends State<TuiSlideOver>
    with SingleTickerProviderStateMixin {
  /// How much of the way in: the slide's and the fade's alike, the curve being
  /// each run's own, so a run turned round starts from what is seen.
  late final _slide = AnimationController(vsync: this)
    ..addStatusListener(_onStatus);

  bool _still = false;

  /// How far the panel is from its place, to the left.
  double get offset => (widget.width + widget.inset) * (_slide.value - 1);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = MediaQuery.disableAnimationsOf(context);
    _go();
  }

  @override
  void didUpdateWidget(TuiSlideOver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.shown != widget.shown) _go();
  }

  void _go() {
    if (widget.shown ? _slide.isCompleted : _slide.isDismissed) return;
    if (_still) {
      _slide.value = widget.shown ? 1 : 0;
    } else if (widget.shown) {
      _slide.animateTo(
        1,
        duration: TuiSlideOver.enter,
        curve: Curves.easeOutCubic,
      );
    } else {
      _slide.animateBack(
        0,
        duration: TuiSlideOver.leave,
        curve: Curves.easeInCubic,
      );
    }
  }

  void _onStatus(AnimationStatus status) {
    if (status.isCompleted) widget.onArrived?.call();
    if (status.isDismissed) {
      setState(() {});
      widget.onGone?.call();
    }
  }

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.shown && _slide.isDismissed) return const SizedBox.shrink();
    return IgnorePointer(
      ignoring: !widget.shown,
      child: ExcludeSemantics(
        excluding: !widget.shown,
        child: ExcludeFocus(
          excluding: !widget.shown,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (widget.scrim case final scrim?)
                AnimatedBuilder(
                  animation: _slide,
                  child: scrim,
                  builder: (context, child) =>
                      TuiFade(opacity: _slide.value, child: child),
                ),
              Positioned(
                left: widget.inset,
                top: widget.inset,
                bottom: widget.inset,
                child: AnimatedBuilder(
                  animation: _slide,
                  child: widget.child,
                  builder: (context, child) => Transform.translate(
                    offset: Offset(offset, 0),
                    child: TuiFade(
                      opacity: _slide.value,
                      child: widget.builder(context, offset, child!),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// [child] at [opacity]. An [Opacity] keeps a layer of its own when full too;
/// this one has none then, so at rest nothing is drawn off the screen (#1293).
class TuiFade extends SingleChildRenderObjectWidget {
  const TuiFade({super.key, required this.opacity, super.child});

  final double opacity;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderFade(opacity);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) =>
      (renderObject as _RenderFade).opacity = opacity;
}

class _RenderFade extends RenderProxyBox {
  _RenderFade(this._opacity);

  double _opacity;

  set opacity(double value) {
    if (value == _opacity) return;
    final composited = alwaysNeedsCompositing;
    _opacity = value;
    if (composited != alwaysNeedsCompositing) markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  int get _alpha => (_opacity * 255).round();

  @override
  bool get alwaysNeedsCompositing =>
      child != null && _alpha > 0 && _alpha < 255;

  @override
  void paint(PaintingContext context, Offset offset) {
    final alpha = _alpha;
    if (child == null || alpha == 0) {
      layer = null;
    } else if (alpha == 255) {
      layer = null;
      super.paint(context, offset);
    } else {
      layer = context.pushOpacity(
        offset,
        alpha,
        super.paint,
        oldLayer: layer as OpacityLayer?,
      );
    }
  }
}
