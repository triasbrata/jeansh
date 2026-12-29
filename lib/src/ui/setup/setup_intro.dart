import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app_name.dart';
import '../tui.dart';

/// The first start's four seconds: the icon, the name typed, what the app is,
/// and then it lifts away. A click or any key ends it.
class SetupIntro extends StatefulWidget {
  const SetupIntro({super.key, required this.onDone});

  final VoidCallback onDone;

  static const length = Duration(seconds: 4);
  static const tagline =
      'Your coding agents, terminals, files and databases, '
      'on your own machines.';

  @override
  State<SetupIntro> createState() => _SetupIntroState();
}

class _SetupIntroState extends State<SetupIntro>
    with SingleTickerProviderStateMixin {
  late final _time = AnimationController(
    vsync: this,
    duration: SetupIntro.length,
  );
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _time.forward().whenComplete(_end);
  }

  @override
  void dispose() {
    _time.dispose();
    super.dispose();
  }

  void _end() {
    if (_done || !mounted) return;
    _done = true;
    widget.onDone();
  }

  /// How far into the stretch from [from] to [to] seconds the time is.
  double _part(double from, double to) =>
      ((_time.value * SetupIntro.length.inMilliseconds / 1000 - from) /
              (to - from))
          .clamp(0, 1);

  @override
  Widget build(BuildContext context) => Focus(
    autofocus: true,
    onKeyEvent: (_, event) {
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      _end();
      return KeyEventResult.handled;
    },
    child: Semantics(
      container: true,
      button: true,
      label: '$appName. ${SetupIntro.tagline} Skip the intro',
      excludeSemantics: true,
      onTap: _end,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _end,
        child: AnimatedBuilder(
          animation: _time,
          builder: (context, _) {
            final icon = Curves.easeOut.transform(_part(0, .6));
            final typed = (appName.length * _part(.9, 1.6)).ceil();
            final away = Curves.easeIn.transform(_part(3.2, 4));
            return FractionalTranslation(
              translation: Offset(0, -.15 * away),
              child: Opacity(
                opacity: 1 - away,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Opacity(
                          opacity: icon,
                          child: Transform.scale(
                            scale: .85 + .15 * icon,
                            child: Image.asset(
                              'assets/branding/app_icon.png',
                              width: 112,
                              height: 112,
                            ),
                          ),
                        ),
                        const SizedBox(height: 20),
                        TuiPageHeading(
                          // Typed, the line keeping its height before it.
                          title: typed == 0
                              ? ' '
                              : appName.substring(0, typed),
                          detail: SetupIntro.tagline,
                          detailOpacity: _part(1.7, 2.2),
                          centered: true,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}
