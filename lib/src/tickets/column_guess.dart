/// The four columns of the ticket board.
enum TicketColumn { todo, inProgress, inReview, done }

const _names = {
  'todo': TicketColumn.todo,
  'to do': TicketColumn.todo,
  'backlog': TicketColumn.todo,
  'ready': TicketColumn.todo,
  'in progress': TicketColumn.inProgress,
  'doing': TicketColumn.inProgress,
  'in review': TicketColumn.inReview,
  'review': TicketColumn.inReview,
  'done': TicketColumn.done,
  'closed': TicketColumn.done,
};

/// The column a status of this name most likely belongs to, whatever its
/// capitals, or null for a name that says nothing.
TicketColumn? guessColumn(String status) => _names[status.trim().toLowerCase()];
