/// What every ticket tracker answers, in the same words. Reading only.
///
/// A tracker is made with its address and a [TrackerToken]; it knows nothing
/// of a sign-in.
library;

/// Gives the token for one request. It is asked before every request, so that
/// whoever holds the sign-in can renew it.
///
/// It may throw any [TrackerException], which is passed on as it is. A network
/// error is taken as [TrackerOffline], anything else as [TrackerFailed]: only
/// [TrackerSignInAgain] tells the person to sign in.
typedef TrackerToken = Future<String> Function();

/// How place ids are compared: capitals make no difference. An id is shown,
/// and asked for, as the tracker spelled it.
String placeKey(String id) => id.toLowerCase();

/// The signed-in person. [id] is what tells whether a ticket is theirs; [name]
/// is only shown.
class TrackerUser {
  const TrackerUser({required this.id, required this.name});

  final String id;
  final String name;
}

/// Where tickets are kept: what a board's items belong to, and what can be
/// used instead of a board. [id] is what the tracker is asked with.
class Place {
  const Place({required this.id, required this.name});

  final String id;
  final String name;
}

/// The places the sign-in may read, and whose could not be read.
class PlaceList {
  const PlaceList({required this.places, this.unreadable = const []});

  final List<Place> places;

  /// The owners whose places are missing from [places] because the tracker
  /// refuses them for now.
  final List<String> unreadable;
}

/// A board of the tracker.
///
/// A saved link needs only [id] to be read again. A board with an empty [id]
/// is "no board": its [places] alone.
class Board {
  const Board({
    required this.id,
    this.name = '',
    this.owner = '',
    this.url = '',
    this.places = const [],
  });

  final String id;
  final String name;

  /// Who the board belongs to, or empty where boards have no owner to show.
  final String owner;

  /// The board's page, for a person to open.
  final String url;

  /// The ids of the places the board is linked to. Its items may be in others:
  /// see [Tracker.placesOf].
  final List<String> places;
}

/// The boards that can be chosen, each one once, and whose could not be read.
class BoardList {
  const BoardList({required this.boards, this.unreadable = const []});

  final List<Board> boards;
  final List<UnreadableBoards> unreadable;
}

/// An owner whose boards, or some of them, cannot be read. This is no failure:
/// the rest is there, and the owner's places can be used without a board.
class UnreadableBoards {
  const UnreadableBoards(this.owner, {required this.refused});

  final String owner;

  /// Whether the tracker said so. False where it only answered with nothing
  /// for a kind of owner whose boards it may keep back without a word.
  final bool refused;
}

/// One status a ticket of a board can have.
class BoardState {
  const BoardState({required this.id, required this.name, this.group});

  /// The id a ticket's state carries, which is what puts a ticket in a column.
  /// Where a board's columns hold values with ids of their own, those are not
  /// this one: they are matched to the field's values by name.
  final String id;
  final String name;

  /// The board's own column that holds this state, where the tracker puts
  /// states into columns itself. Guess a column from this before [name].
  final String? group;
}

/// The places a board's items are in, each with its number of items.
class BoardPlaces {
  const BoardPlaces({
    required this.places,
    this.hidden = 0,
    this.complete = true,
  });

  final Map<String, int> places;

  /// The number of items in the place [id], however it is spelled.
  int countOf(String id) {
    for (final MapEntry(:key, :value) in places.entries) {
      if (placeKey(key) == placeKey(id)) return value;
    }
    return 0;
  }

  /// Items the person may not see. They are in none of [places].
  final int hidden;

  /// False when the board holds more items than were read.
  final bool complete;
}

/// What makes a ticket an epic.
sealed class EpicRule {
  const EpicRule();
}

class NoEpicRule extends EpicRule {
  const NoEpicRule();

  @override
  bool operator ==(Object other) => other is NoEpicRule;

  @override
  int get hashCode => 0;
}

/// A ticket with this label is an epic.
class EpicLabel extends EpicRule {
  const EpicLabel(this.label);

  final String label;

  @override
  bool operator ==(Object other) => other is EpicLabel && other.label == label;

  @override
  int get hashCode => label.hashCode;
}

/// A ticket whose field [field] has the value [value] is an epic.
class EpicField extends EpicRule {
  const EpicField(this.field, this.value);

  final String field;
  final String value;

  @override
  bool operator ==(Object other) =>
      other is EpicField && other.field == field && other.value == value;

  @override
  int get hashCode => Object.hash(field, value);
}

/// What can be chosen as the epic rule of one place.
class EpicChoices {
  const EpicChoices({
    required this.place,
    this.choices = const [],
    this.filled = const NoEpicRule(),
    this.ownType = false,
    this.readable = true,
  });

  /// The id of the place these are for.
  final String place;

  /// What the place offers; "none" can always be chosen besides.
  final List<EpicRule> choices;

  /// What is filled in before the person chooses.
  final EpicRule filled;

  /// Whether the tracker also has a ticket type of its own named Epic there.
  final bool ownType;

  /// False where the place could not be read: the rest then says nothing.
  final bool readable;
}

/// Why a reading failed. No subclass holds a word of what was sent or
/// answered, so that none can carry a token into a message or a log.
sealed class TrackerException implements Exception {
  const TrackerException();
}

/// No answer: no network, a connection that broke, or one that took too long.
class TrackerOffline extends TrackerException {
  const TrackerOffline();

  @override
  String toString() => 'The tracker cannot be reached.';
}

/// The server's certificate is not trusted, so nothing was sent to it.
class TrackerUntrusted extends TrackerException {
  const TrackerUntrusted();

  @override
  String toString() => "The tracker's certificate is not trusted.";
}

class TrackerSignInAgain extends TrackerException {
  const TrackerSignInAgain();

  @override
  String toString() => 'Sign in to the tracker again.';
}

/// No access, or it is gone: trackers do not tell the two apart.
class TrackerNoAccess extends TrackerException {
  const TrackerNoAccess();

  @override
  String toString() => 'No access to this, or it is gone.';
}

class TrackerRateLimited extends TrackerException {
  const TrackerRateLimited(this.retryAt);

  /// Ask again no earlier than this.
  final DateTime retryAt;

  @override
  String toString() => 'The tracker was asked too often.';
}

class TrackerFailed extends TrackerException {
  const TrackerFailed([this.status]);

  /// The HTTP status, where that is what was wrong.
  final int? status;

  @override
  String toString() =>
      'The tracker gave no usable answer'
      '${status == null ? '' : ' (status $status)'}.';
}

/// A ticket tracker. Every method throws only a [TrackerException].
abstract interface class Tracker {
  Future<TrackerUser> whoAmI();

  /// Every place the sign-in may read.
  Future<PlaceList> places();

  /// The boards that go with [places], each board once however many of the
  /// places it goes with.
  Future<BoardList> boards(Iterable<Place> places);

  /// The states of [board], in the board's order; empty for a board that has
  /// none.
  Future<List<BoardState>> states(Board board);

  /// Counts every item of [board], finished ones too, not only open tickets:
  /// it says where a board's items are, not how much is to do.
  Future<BoardPlaces> placesOf(Board board);

  /// One answer for each place of [board]: those it is linked to and those its
  /// items are in.
  Future<List<EpicChoices>> epicChoices(Board board);

  /// Closes the connections. The tracker is not used after this.
  void close();
}
