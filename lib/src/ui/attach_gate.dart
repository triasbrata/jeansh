import 'dart:async';
import 'dart:ui';

/// The pastes and attachments still on their way into a message. A send made
/// meanwhile waits for them, so that what they bring goes in the same message,
/// and gives up if one of them fails.
class AttachGate {
  AttachGate(this._changed);

  /// Draws Send again: [busy] or [waiting] turned.
  final VoidCallback _changed;

  int _running = 0;
  Completer<void>? _idle;

  /// Which waiting send is the one still wanted; [cancel] moves it on.
  int _ticket = 0;
  bool _waiting = false;
  bool _failed = false;

  /// Something is still being read, prepared or uploaded.
  bool get busy => _running > 0;

  /// A send is waiting for it.
  bool get waiting => _waiting;

  /// Counts [work] as on its way until it ends.
  Future<T> hold<T>(Future<T> Function() work) async {
    // In a microtask: work may start while a widget is being built.
    if (_running++ == 0) scheduleMicrotask(_changed);
    try {
      return await work();
    } finally {
      if (--_running == 0) {
        scheduleMicrotask(_changed);
        _idle?.complete();
        _idle = null;
      }
    }
  }

  /// Something could not be attached. True when a send was waiting on it,
  /// which now will not go.
  bool fail() {
    if (_waiting) _failed = true;
    return _waiting;
  }

  /// Calls [send] once nothing is on its way, unless something failed
  /// meanwhile or [cancel] was called. A second call while one waits does
  /// nothing: one Enter is one message.
  Future<void> sendAfter(VoidCallback send) async {
    if (_waiting) return;
    final ticket = ++_ticket;
    _waiting = true;
    _failed = false;
    _changed();
    while (_running > 0) {
      await (_idle ??= Completer<void>()).future;
    }
    if (ticket != _ticket) return;
    _waiting = false;
    _changed();
    if (!_failed) send();
  }

  /// The waiting send is not wanted any more: the box it was made in now
  /// writes to somebody else.
  void cancel() {
    if (!_waiting) return;
    _ticket++;
    _waiting = false;
    _changed();
  }
}
