import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/chat/claude_chat.dart';
import 'package:sshbox/src/ui/chat_page.dart' show drawAgentEntry;

void main() {
  test('the line that goes on after a usage limit is one quiet row', () {
    const due = '[jeansh] the usage limit has reset. Go on where you stopped.';
    final row = relayRows('$due$relayNote')!.single;
    expect(row.text, 'Limit reset, continued automatically');
    expect(row.failed, isFalse);
    expect(relayRows('$due Or not.'), isNull);
    const asked =
        '[jeansh] continue after the usage limit. Go on where you stopped.';
    expect(
      relayRows('$asked$relayNote')!.single.text,
      'Continued after the limit',
    );
    // Without the relay's note they are a person's own words.
    expect(relayRows(due), isNull);
    expect(relayRows(asked), isNull);
  });

  testWidgets("a finished job's row keeps its log behind a tap", (
    tester,
  ) async {
    final row = relayRows(
      '[jeansh] job a1 finished, exit 3, log /tmp/a1.output$relayNote',
    )!.single;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: drawAgentEntry(row, onTapLink: (_, _, _) {})),
      ),
    );
    expect(find.text('Background command finished (exit 3) ›'), findsOneWidget);
    expect(find.text('/tmp/a1.output'), findsNothing);
    await tester.tap(find.textContaining('Background command'));
    await tester.pump();
    expect(find.text('/tmp/a1.output'), findsOneWidget);
    // A second tap, not the second half of a double tap.
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.textContaining('Background command'));
    await tester.pump();
    expect(find.text('/tmp/a1.output'), findsNothing);
  });
}
