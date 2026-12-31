import 'dart:async';

/// The rounds polls ask the hosts in. Polls of one period share a timer, so
/// they tick at one moment, and what one of them reads of a host in a round
/// answers the others that ask the same.
class PollRound {
  PollRound._(this._beat, this.number);

  final _Beat _beat;

  /// Which tick of its period this is.
  final int number;

  final _answers = <(String, String), _Answer>{};

  static final _beats = <Duration, _Beat>{};

  /// How long another connection's answer is waited for: well inside what a
  /// caller waits, so there is time left to ask over its own.
  static const _patience = Duration(seconds: 1);

  /// The connections that did not answer for another in time. None of them
  /// asks for the others until it answers again.
  static final _quiet = Expando<bool>();

  /// The round of the tick that is asking; null elsewhere, and once the next
  /// tick has come.
  static PollRound? get current {
    final round = Zone.current[#pollRound] as PollRound?;
    return round != null && identical(round, round._beat.now) ? round : null;
  }

  /// Calls [tick] every [every], with every other poll of that period. In a
  /// round the [ahead] ones are called first, then those [onScreen], then the
  /// rest: the earlier a poll, the likelier it is the one that asks. Returns
  /// what ends it.
  static void Function() every(
    Duration every,
    void Function(PollRound round) tick, {
    bool ahead = false,
    bool Function()? onScreen,
  }) {
    final beat = _beats.putIfAbsent(every, () => _Beat(every));
    final poll = _Poll(tick, ahead, onScreen);
    beat.polls.add(poll);
    return () {
      if (!beat.polls.remove(poll) || beat.polls.isNotEmpty) return;
      beat.timer.cancel();
      _beats.remove(every);
    };
  }

  /// [ask]'s answer to [what] of [host], asked [over] one connection. In a
  /// round, the one another poll of it got or is getting. Outside one it is
  /// asked anew, and the answer is what the round's later polls get too.
  /// A connection that did not answer asks for itself alone until it does.
  /// A null [host] is shared with none.
  static Future<T> shared<T>(
    String? host,
    String what,
    Future<T> Function() ask, {
    required Object over,
  }) {
    if (host == null) return ask();
    final key = (host, what);
    Future<T> own() {
      final answer = ask();
      // Any answer, however late, and it may ask for the others again.
      answer.then((_) => _quiet[over] = null).ignore();
      return answer;
    }

    void offer(PollRound round, Future<T> answer) {
      if (_quiet[over] != true) round._answers[key] = _Answer(answer, over);
    }

    final round = current;
    if (round == null) {
      final answer = own();
      for (final beat in _beats.values) {
        if (beat.now case final now?) offer(now, answer);
      }
      return answer;
    }
    final had = round._answers[key];
    if (had != null) {
      final answer = had.answer as Future<T>;
      // Asking the same connection again would be no help.
      if (had.over == over) return answer;
      if (_quiet[had.over] != true) return _join(answer, had.over, own);
    }
    final answer = own();
    offer(round, answer);
    return answer;
  }

  /// [had], asked over another connection, unless it fails or hangs, as on
  /// one gone quiet: that is the other's trouble, so this one asks for itself.
  static Future<T> _join<T>(
    Future<T> had,
    Object theirs,
    Future<T> Function() own,
  ) async {
    try {
      return await had.timeout(_patience);
    } catch (_) {
      _quiet[theirs] = true;
      return own();
    }
  }
}

class _Answer {
  _Answer(this.answer, this.over);

  final Future<Object?> answer;
  final Object over;
}

class _Poll {
  _Poll(this.tick, this.ahead, this.onScreen);

  final void Function(PollRound round) tick;
  final bool ahead;
  final bool Function()? onScreen;

  int get turn => ahead
      ? 0
      : (onScreen?.call() ?? true)
      ? 1
      : 2;
}

class _Beat {
  _Beat(Duration every) {
    var number = 0;
    timer = Timer.periodic(every, (_) {
      final round = now = PollRound._(this, ++number);
      final turns = [for (final poll in polls) (poll.turn, poll)];
      for (var turn = 0; turn <= 2; turn++) {
        for (final (its, poll) in turns) {
          // One ended by another's asking is not asked.
          if (its != turn || !polls.contains(poll)) continue;
          try {
            runZoned(() => poll.tick(round), zoneValues: {#pollRound: round});
          } catch (error, stack) {
            // Told of, and the polls after it are still asked.
            Zone.current.handleUncaughtError(error, stack);
          }
        }
      }
    });
  }

  late final Timer timer;
  final polls = <_Poll>{};
  PollRound? now;
}
