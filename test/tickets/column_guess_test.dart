import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/tickets/column_guess.dart';

void main() {
  test('status names go to their column, whatever the capitals', () {
    const table = {
      'Todo': TicketColumn.todo,
      'TO DO': TicketColumn.todo,
      'Backlog': TicketColumn.todo,
      'ready': TicketColumn.todo,
      'In progress': TicketColumn.inProgress,
      'In Progress': TicketColumn.inProgress,
      'Doing': TicketColumn.inProgress,
      'In review': TicketColumn.inReview,
      'REVIEW': TicketColumn.inReview,
      'Done': TicketColumn.done,
      'Closed': TicketColumn.done,
      ' done ': TicketColumn.done,
    };
    table.forEach(
      (name, column) => expect(guessColumn(name), column, reason: name),
    );
  });

  test('another name goes to no column', () {
    for (final name in ['', 'Blocked', 'Needs design', 'Done?', 'Not ready']) {
      expect(guessColumn(name), isNull, reason: name);
    }
  });
}
