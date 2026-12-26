import 'dart:async';

import 'package:flutter/material.dart';

import '../app_name.dart';
import '../dictation.dart';
import 'composer_chips.dart';
import 'settings_index.dart';
import 'settings_page.dart';
import 'termul/termul_theme.dart';
import 'termul/tui_button.dart';
import 'termul/tui_text.dart';
import 'toast.dart';

/// The microphone of a composer: a tap listens, asking once where speech
/// should become text; a long press or a right click picks another engine.
/// While it listens the same spot stops it. Nothing where the device has no
/// recogniser.
class DictationButton extends StatefulWidget {
  const DictationButton(this.dictation, {super.key, this.iconSize = 20});

  final Dictation dictation;
  final double iconSize;

  @override
  State<DictationButton> createState() => _DictationButtonState();
}

class _DictationButtonState extends State<DictationButton> {
  List<DictationEngine> _engines = const [];

  Dictation get _dictation => widget.dictation;

  @override
  void initState() {
    super.initState();
    dictationEngines().then((engines) {
      if (mounted) setState(() => _engines = engines);
    });
  }

  /// The chosen engine, if the device still has it.
  DictationEngine? get _chosen =>
      _engines.where((e) => e.id == dictationEngine.value).firstOrNull;

  Future<void> _tap() async {
    var engine = _chosen;
    if (engine == null) {
      engine = await _chooser();
      if (engine == null) return;
      await dictationEngine.choose(engine.id);
    }
    await _listen(engine);
  }

  Future<void> _listen(DictationEngine engine) async {
    try {
      await _dictation.start(engine);
    } on DictationDenied {
      if (mounted) await _refused();
    }
  }

  Future<DictationEngine?> _chooser() {
    // Only an engine whose audio stays here is picked ahead of the user.
    var picked = _engines.where((e) => !e.leavesDevice).firstOrNull;
    return showComposerPopup<DictationEngine>(
      context,
      anchor: context,
      builder: (context, close) => StatefulBuilder(
        builder: (context, setSheet) => Column(
          key: const ValueKey('dictation-chooser'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const TuiText('Where should speech become text?', bold: true),
            const SizedBox(height: 10),
            DictationOptions(
              engines: _engines,
              chosen: picked?.id,
              onPick: (e) => setSheet(() => picked = e),
            ),
            const TuiText(
              'Change later in Settings › Dictation, or hold the mic.',
              size: 11,
              tone: TuiTextTone.dim,
            ),
            const SizedBox(height: 10),
            _Actions(
              no: 'Not now',
              yes: 'Continue',
              onNo: () => close(),
              onYes: picked == null ? null : () => close(picked),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _refused() async {
    final open = await showComposerPopup<bool>(
      context,
      anchor: context,
      width: 320,
      builder: (context, close) => Column(
        key: const ValueKey('dictation-denied'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const TuiText('Microphone is off for $appName', bold: true),
          const SizedBox(height: 8),
          const TuiText(
            'Turn on microphone access in system settings to dictate. You can '
            'keep typing.',
            size: 12,
            tone: TuiTextTone.muted,
          ),
          const SizedBox(height: 12),
          _Actions(
            no: 'Not now',
            yes: 'Open settings',
            onNo: () => close(),
            onYes: () => close(true),
          ),
        ],
      ),
    );
    if (open ?? false) {
      await dictationChannel.invokeMethod<void>('openSettings');
    }
  }

  Future<void> _menu() async {
    if (_engines.isEmpty) return;
    final navigator = Navigator.of(context);
    final picked = await showComposerPopup<String>(
      context,
      anchor: context,
      width: 280,
      builder: (context, close) {
        final p = TermulThemeData.of(context).palette;
        return Column(
          key: const ValueKey('dictation-menu'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const TuiText('DICTATION', size: 11, tone: TuiTextTone.dim),
            const SizedBox(height: 4),
            for (final e in _engines)
              InkWell(
                key: ValueKey('dictation-use-${e.id}'),
                onTap: () => close(e.id),
                borderRadius: BorderRadius.circular(6),
                child: Padding(
                  padding: const EdgeInsets.all(8),
                  child: Row(
                    children: [
                      Expanded(
                        child: TuiText(
                          e.leavesDevice
                              ? '${e.label} · may leave device'
                              : e.label,
                          tone: e.leavesDevice
                              ? TuiTextTone.yellow
                              : TuiTextTone.normal,
                        ),
                      ),
                      if (e.id == dictationEngine.value)
                        Icon(Icons.check, size: 16, color: p.accent),
                    ],
                  ),
                ),
              ),
            const Divider(height: 8),
            InkWell(
              key: const ValueKey('dictation-settings'),
              onTap: () => close(_settings),
              borderRadius: BorderRadius.circular(6),
              child: const Padding(
                padding: EdgeInsets.all(8),
                child: TuiText('Dictation settings…', tone: TuiTextTone.accent),
              ),
            ),
          ],
        );
      },
    );
    if (picked == null) return;
    if (picked != _settings) return dictationEngine.choose(picked);
    await settingsSection.choose('dictation');
    openSettings(navigator);
  }

  static const _settings = 'settings';

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return ListenableBuilder(
      listenable: Listenable.merge([_dictation, dictationEngine]),
      builder: (context, _) {
        if (_dictation.busy) {
          final listening = _dictation.state == DictationState.listening;
          return _StopDictation(
            onPressed: listening ? () => unawaited(_dictation.finish()) : null,
          );
        }
        if (_engines.isEmpty) return const SizedBox.shrink();
        final chosen = _chosen;
        return GestureDetector(
          onSecondaryTap: _menu,
          child: IconButton(
            key: const ValueKey('mic-button'),
            tooltip: _dictation.denied
                ? 'Microphone is off'
                : chosen == null
                ? 'Dictate'
                : 'Dictate · ${chosen.label}',
            visualDensity: VisualDensity.compact,
            iconSize: widget.iconSize,
            color: _dictation.denied ? p.dim : null,
            onPressed: () => unawaited(_tap()),
            onLongPress: () => unawaited(_menu()),
            icon: Icon(_dictation.denied ? Icons.mic_off : Icons.mic_none),
          ),
        );
      },
    );
  }
}

class _Actions extends StatelessWidget {
  const _Actions({
    required this.no,
    required this.yes,
    required this.onNo,
    required this.onYes,
  });

  final String no;
  final String yes;
  final VoidCallback onNo;
  final VoidCallback? onYes;

  @override
  Widget build(BuildContext context) => Wrap(
    alignment: WrapAlignment.end,
    spacing: 8,
    runSpacing: 8,
    children: [
      TuiButton(
        label: no,
        variant: TuiButtonVariant.secondary,
        onPressed: onNo,
      ),
      TuiButton(label: yes, onPressed: onYes),
    ],
  );
}

/// The round button that ends dictation, pulsing while it listens; still and
/// off while the last words are read.
class _StopDictation extends StatefulWidget {
  const _StopDictation({required this.onPressed});

  final VoidCallback? onPressed;

  @override
  State<_StopDictation> createState() => _StopDictationState();
}

class _StopDictationState extends State<_StopDictation>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _move();
  }

  @override
  void didUpdateWidget(_StopDictation old) {
    super.didUpdateWidget(old);
    _move();
  }

  void _move() {
    if (widget.onPressed == null || MediaQuery.disableAnimationsOf(context)) {
      _pulse.reset();
    } else if (!_pulse.isAnimating) {
      _pulse.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final on = widget.onPressed != null;
    final colour = on ? p.accent : p.dim;
    return Tooltip(
      message: 'Stop dictation',
      child: AnimatedBuilder(
        animation: _pulse,
        builder: (context, child) => DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              width: 2,
              color: colour.withValues(alpha: 0.6 - 0.5 * _pulse.value),
            ),
          ),
          child: child,
        ),
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: Material(
            color: colour,
            shape: const CircleBorder(),
            child: InkWell(
              key: const ValueKey('dictation-stop'),
              onTap: widget.onPressed,
              customBorder: const CircleBorder(),
              child: SizedBox.square(
                dimension: 28,
                child: Icon(Icons.stop_rounded, size: 18, color: p.bg),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The toolbar's middle while dictating: the level line, filling from the
/// right, and where the audio goes.
class DictationMeter extends StatelessWidget {
  const DictationMeter(this.dictation, {super.key});

  final Dictation dictation;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    final engine = dictation.engine;
    final tone = engine?.leavesDevice ?? false ? p.yellow : p.green;
    return Row(
      children: [
        const SizedBox(width: 8),
        Expanded(
          child: CustomPaint(
            key: const ValueKey('dictation-meter'),
            size: const Size(double.infinity, 24),
            painter: _Levels(dictation, p.accent, p.dim),
          ),
        ),
        const SizedBox(width: 8),
        if (engine != null)
          Flexible(
            child: Container(
              key: const ValueKey('dictation-marker'),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                border: Border.all(
                  color: engine.leavesDevice ? p.yellow : p.border,
                ),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.circle, size: 6, color: tone),
                  const SizedBox(width: 6),
                  Flexible(
                    child: TuiText(
                      engine.marker,
                      size: 11,
                      tone: TuiTextTone.muted,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(width: 8),
      ],
    );
  }
}

class _Levels extends CustomPainter {
  _Levels(this.dictation, this.heard, this.quiet)
    : super(repaint: dictation.meter);

  final Dictation dictation;
  final Color heard;
  final Color quiet;

  static const _step = 6.0;

  @override
  void paint(Canvas canvas, Size size) {
    final levels = dictation.levels;
    final middle = size.height / 2;
    final dot = Paint()..color = quiet;
    final bar = Paint()
      ..color = heard
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i * _step < size.width; i++) {
      final x = size.width - i * _step - 1;
      if (i < levels.length) {
        final half = 1 + levels[levels.length - 1 - i] * (middle - 2);
        canvas.drawLine(
          Offset(x, middle - half),
          Offset(x, middle + half),
          bar,
        );
      } else {
        canvas.drawCircle(Offset(x, middle), 1, dot);
      }
    }
  }

  @override
  bool shouldRepaint(_Levels old) => old.heard != heard || old.quiet != quiet;
}

/// The engines as cards to pick from, each saying where the audio goes: the
/// chooser's and Settings'.
class DictationOptions extends StatelessWidget {
  const DictationOptions({
    super.key,
    required this.engines,
    required this.chosen,
    required this.onPick,
  });

  final List<DictationEngine> engines;
  final String? chosen;
  final ValueChanged<DictationEngine> onPick;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final e in engines)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Semantics(
              inMutuallyExclusiveGroup: true,
              checked: e.id == chosen,
              child: Material(
                color: e.id == chosen ? p.selection : Colors.transparent,
                shape: RoundedRectangleBorder(
                  side: BorderSide(color: e.id == chosen ? p.accent : p.border),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: InkWell(
                  key: ValueKey('dictation-engine-${e.id}'),
                  onTap: () => onPick(e),
                  borderRadius: BorderRadius.circular(10),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          e.id == chosen
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                          size: 16,
                          color: e.id == chosen ? p.accent : p.dim,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TuiText(e.label, bold: true),
                              const SizedBox(height: 4),
                              TuiText(
                                e.about,
                                size: 12,
                                tone: e.leavesDevice
                                    ? TuiTextTone.yellow
                                    : TuiTextTone.muted,
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Says why dictation ended.
void dictationProblem(BuildContext context, String message) =>
    showToast(context, message, type: TuiToastType.warning);
