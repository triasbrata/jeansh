import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/tui.dart';

/// What the sidebar's commit box and branch field changed in TuiInput and
/// TuiButton.
void main() {
  Future<void> show(WidgetTester tester, Widget child) => tester.pumpWidget(
    MaterialApp(
      theme: jeanshTheme(TermulPalette.mocha),
      home: Scaffold(
        body: Center(child: SizedBox(width: 300, child: child)),
      ),
    ),
  );

  double left(WidgetTester tester) =>
      tester.getTopLeft(find.byType(TextField)).dx -
      tester.getTopLeft(find.byType(TuiInput)).dx;

  testWidgets('an empty prompt takes no room, a widget can stand in its place, '
      'and a field can start taller', (tester) async {
    await show(tester, const TuiInput(prompt: '/'));
    final prompted = left(tester);
    final oneLine = tester.getSize(find.byType(TuiInput)).height;

    await show(tester, const TuiInput(prompt: '', minLines: 2, maxLines: 4));
    expect(left(tester), lessThan(prompted));
    expect(tester.getSize(find.byType(TuiInput)).height, greaterThan(oneLine));

    await show(
      tester,
      const TuiInput(prompt: '/', leading: Icon(Icons.star, size: 15)),
    );
    expect(find.byIcon(Icons.star), findsOneWidget);
    expect(find.text('/'), findsNothing);
  });

  testWidgets('a centred button given a width to fill has its label in the '
      'middle', (tester) async {
    await show(
      tester,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TuiButton(label: 'Commit', centered: true, onPressed: () {}),
        ],
      ),
    );
    expect(
      tester.getCenter(find.text('Commit')).dx,
      moreOrLessEquals(tester.getCenter(find.byType(TuiButton)).dx, epsilon: 2),
    );
  });
}
