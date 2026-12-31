import 'dart:async';

/// The rounds polls ask the hosts in. Polls of one period share a timer, so
/// they tick at one moment, and what one of them reads of a host in a round
/// answers the others that ask the same.
class PollRound {
  PollRound._(this._beat, this.number);

  final _Beat _beat;

  /// Which tick of its period this is.
  final int number;

  final _answers = <(String, String), Future<Object?>>{};

  static final _beats = <Duration, _Beat>{};

  /// How long another poll's answer is waited for.
  static const _patience = Duration(seconds: 5);

  /// The round of the tick that is asking; null elsewhere, and once the next
  /// tick has come.
  static PollRound? get current {
    final round = Zone.current[#pollRound] as PollRound?;
    return round != null && identical(round, round._beat.now) ? round : null;
  }

  /// Calls [tick] every [every], with every other poll of that period. Returns
  /// what ends it.
  static void Function() every(
    Duration every,
    void Function(PollRound round) tick,
  ) {
    final beat = _beats.putIfAbsent(every, () => _Beat(every));
    // Its own, so that one function asked for twice is called twice.
    void poll(PollRound round) => tick(round);
    beat.polls.add(poll);
    return () {
      if (!beat.polls.remove(poll) || beat.polls.isNotEmpty) return;
      beat.timer.cancel();
      _beats.remove(every);
    };
  }

  /// [ask]'s answer to [what] of [host]. In a round, the one another poll of
  /// it got or is getting. Outside one it is asked anew, and the answer is
  /// what the round's later polls get too. A null [host] is shared with none.
  static Future<T> shared<T>(
    String? host,
    String what,
    Future<T> Function() ask,
  ) {
    if (host == null) return ask();
    final key = (host, what);
    final round = current;
    if (round == null) {
      final answer = ask();
      for (final beat in _beats.values) {
        beat.now?._answers[key] = answer;
      }
      return answer;
    }
    final had = round._answers[key] as Future<T>?;
    if (had != null) return _join(had, ask);
    final answer = ask();
    round._answers[key] = answer;
    return answer;
  }

  /// [had], unless it fails or hangs, as on a connection gone quiet: that is
  /// another poll's trouble, so this one asks for itself.
  static Future<T> _join<T>(Future<T> had, Future<T> Function() ask) async {
    try {
      return await had.timeout(_patience);
    } catch (_) {
      return ask();
    }
  }
}

class _Beat {
  _Beat(Duration every) {
    var number = 0;
    timer = Timer.periodic(every, (_) {
      final round = now = PollRound._(this, ++number);
      for (final poll in polls.toList()) {
        // One ended by another's asking is not asked.
        if (!polls.contains(poll)) continue;
        runZoned(() => poll(round), zoneValues: {#pollRound: round});
      }
    });
  }

  late final Timer timer;
  final polls = <void Function(PollRound)>{};
  PollRound? now;
}
