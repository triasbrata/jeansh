// Jeansh's own, in termul's style: the card a first start is asked a question
// on, as the v2 design draws it. A heading, what is asked for, and one action
// under it that stays in sight: where the window is short, what is above it
// scrolls.

import 'package:flutter/material.dart';

import 'termul_theme.dart';

class TuiSetupCard extends StatelessWidget {
  const TuiSetupCard({
    super.key,
    required this.title,
    required this.message,
    required this.children,
    required this.action,
  });

  final String title;
  final String message;
  final List<Widget> children;
  final Widget action;

  static const width = 420.0;

  @override
  Widget build(BuildContext context) {
    final p = TermulThemeData.of(context).palette;
    return SizedBox(
      // Narrower where the window is.
      width: width,
      child: TuiRaised(
        radius: TermulCards.setupRadius,
        base: true,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 30, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                // Its own group, so Tab goes through all of it before the
                // action, scrolled or not.
                child: FocusTraversalGroup(
                  child: SingleChildScrollView(
                    child: Column(
                      children: [
                        Semantics(
                          container: true,
                          header: true,
                          child: Text(
                            title,
                            textAlign: TextAlign.center,
                            style: TermulCards.title(p).copyWith(fontSize: 22),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          message,
                          textAlign: TextAlign.center,
                          style: TermulCards.body(p).copyWith(color: p.dim),
                        ),
                        const SizedBox(height: 20),
                        ...children,
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              action,
            ],
          ),
        ),
      ),
    );
  }
}
