import 'dart:async';

import 'package:flutter/material.dart';

import '../../files/transfers.dart';
import '../../telemetry/tap_log.dart';
import '../agent/permission_card.dart' show AskGate;
import '../termul/tui_transfer_row.dart';

/// What the window's one transfer bar has to say, from [source]: what runs,
/// what has just finished, and what failed and was not looked at yet. One for
/// a window, held apart from the bar, which is taken away and put back as the
/// sidebar hides.
class TransferNews extends ChangeNotifier {
  TransferNews(this.source, {required this.announce}) {
    for (final transfer in source.items) {
      _states[transfer.id] = transfer.state;
      if (transfer.state == TransferState.running) _batch.add(transfer);
    }
    source.addListener(_look);
    final bar = _bar;
    _subject = _subjectOf(bar);
    shown.value = bar != null;
  }

  /// How long "Uploaded name" stays.
  static const doneFor = Duration(seconds: 3);

  final Transfers source;

  /// Says a transfer's end to a screen reader.
  final void Function(String words) announce;

  /// The ends already said: two windows do not both say one.
  static final _said = <int>{};

  /// Whether there is a bar at all. It turns only as the bar comes and goes,
  /// so what makes room for it is not built again by progress.
  final shown = ValueNotifier<bool>(false);

  final _states = <int, TransferState>{};

  /// What runs, and what has finished beside it: every transfer since nothing
  /// ran, less the cancelled and the failed. The total is theirs, so one that
  /// ends does not take the percent back.
  final _batch = <Transfer>[];

  /// What the bar speaks for, and the wait after that turns: see [cancel].
  String _subject = '';
  Timer? _turned;

  /// Failed and not yet opened or dismissed, oldest first.
  final _failed = <Transfer>[];

  /// A failure takes the bar from what runs, until something newer starts.
  bool _failureNew = false;

  Transfer? _done;
  Timer? _timer;

  void _look() {
    final items = source.items;
    for (final transfer in items.reversed) {
      final before = _states[transfer.id];
      if (before == transfer.state) continue;
      _states[transfer.id] = transfer.state;
      switch (transfer.state) {
        case TransferState.running:
          _failureNew = false;
          _batch.add(transfer);
          // Tried again: the old failure is answered.
          _failed.removeWhere(
            (old) =>
                old.name == transfer.name &&
                old.host == transfer.host &&
                old.direction == transfer.direction,
          );
        case TransferState.done:
          _done = transfer;
          _timer?.cancel();
          _timer = Timer(doneFor, () {
            _done = null;
            _tell();
          });
          _sayOnce(transfer, _words(transfer));
        case TransferState.failed:
          _batch.remove(transfer);
          _failed.add(transfer);
          _failureNew = true;
          _sayOnce(transfer, _words(transfer));
        case TransferState.cancelled:
          _batch.remove(transfer);
      }
    }
    if (!source.anyRunning) _batch.clear();
    // Cleared from the Transfers page.
    final ids = {for (final item in items) item.id};
    _failed.removeWhere((old) => !ids.contains(old.id));
    _states.removeWhere((id, _) => !ids.contains(id));
    _tell();
  }

  void _sayOnce(Transfer transfer, String words) {
    if (_said.add(transfer.id)) announce(words);
  }

  static String _subjectOf(_Bar? bar) => bar == null
      ? ''
      : '${bar.status.name} ${[for (final t in bar.of) t.id].join(' ')}';

  void _tell() {
    final bar = _bar;
    final subject = _subjectOf(bar);
    if (subject != _subject) {
      _subject = subject;
      _turned?.cancel();
      _turned = Timer(AskGate.settles, () {});
    }
    shown.value = bar != null;
    notifyListeners();
  }

  /// The bar's ✕. Not heard just after the bar came to speak for something
  /// else: the second click of one meant for what was there would cancel it.
  void cancel(Transfer transfer) {
    if (_turned?.isActive ?? false) return;
    source.cancel(transfer);
  }

  /// The failures were seen, or put away.
  void dismiss() {
    _failed.clear();
    _tell();
  }

  static String _words(Transfer transfer) {
    final up = transfer.direction == TransferDirection.upload;
    return transfer.state == TransferState.failed
        ? '${up ? 'Upload' : 'Download'} failed: ${transfer.name}'
        : '${up ? 'Uploaded' : 'Downloaded'} ${transfer.name}';
  }

  _Bar? get _bar {
    final running = [
      for (final transfer in source.items)
        if (transfer.state == TransferState.running) transfer,
    ];
    if (_failed.isNotEmpty && (_failureNew || running.isEmpty)) {
      final last = _failed.last;
      return _Bar(
        TuiTransferStatus.failed,
        [..._failed],
        _failed.length == 1
            ? _words(last)
            : '${_failed.length} transfers failed',
      );
    }
    if (running.isNotEmpty) {
      return _Bar(
        TuiTransferStatus.running,
        [..._batch],
        _batch.length == 1 ? _batch.single.name : '${_batch.length} transfers',
      );
    }
    final done = _done;
    if (done == null) return null;
    return _Bar(TuiTransferStatus.done, [done], _words(done));
  }

  @override
  void dispose() {
    source.removeListener(_look);
    _timer?.cancel();
    _turned?.cancel();
    shown.dispose();
    super.dispose();
  }
}

class _Bar {
  _Bar(this.status, this.of, this.words);

  final TuiTransferStatus status;

  /// The transfers it speaks for.
  final List<Transfer> of;
  final String words;
}

/// The window's transfer bar: at the foot of the sidebar, or of the page
/// where there is none. It follows [news] by itself and is nothing while
/// there is nothing to say.
class TransferDockBar extends StatelessWidget {
  const TransferDockBar({
    super.key,
    required this.news,
    required this.onOpen,
    this.padding = EdgeInsets.zero,
  });

  final TransferNews news;

  /// The bar was pressed: the Transfers page.
  final VoidCallback onOpen;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: news,
    builder: (context, _) {
      final bar = news._bar;
      if (bar == null) return const SizedBox.shrink();
      final of = bar.of;
      final one = of.length == 1 ? of.single : null;
      final running = bar.status == TuiTransferStatus.running;
      final ups = of.where((t) => t.direction == TransferDirection.upload);
      // A total not known leaves the bar without a percent.
      double? share;
      bool ended(Transfer t) => t.state == TransferState.done;
      if (running && of.every((t) => ended(t) || t.total > 0)) {
        final total = of.fold(0, (sum, t) => sum + t.total);
        final done = of.fold(
          0,
          (sum, t) => sum + (ended(t) ? t.total : t.done),
        );
        if (total > 0) share = (done / total).clamp(0, 1).toDouble();
      }
      final percent = share == null ? null : (share * 100).floor();
      final direction = ups.length == of.length
          ? TuiTransferDirection.upload
          : TuiTransferDirection.download;
      final phase = one?.phase;
      final said = [
        running && one != null ? '${direction.verb} ${bar.words}' : bar.words,
        ?phase,
        if (percent != null) '$percent percent',
      ].join(', ');
      return Padding(
        padding: padding,
        child: TuiTransferRow.compact(
          key: const ValueKey('transfer-dock'),
          name: bar.words,
          direction: direction,
          both: ups.isNotEmpty && ups.length != of.length,
          status: bar.status,
          progress: share,
          phase: running ? phase : null,
          cancelling: one?.cancelling ?? false,
          boxed: true,
          semanticLabel: said,
          onTap: () {
            logTap(context, 'Transfer bar', 'button');
            onOpen();
          },
          onCancel: running && one != null ? () => news.cancel(one) : null,
          onDismiss: bar.status == TuiTransferStatus.failed
              ? news.dismiss
              : null,
        ),
      );
    },
  );
}
