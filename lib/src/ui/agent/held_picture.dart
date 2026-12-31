import 'package:flutter/widgets.dart';

import '../../agent/agent_chat.dart';

/// A host's picture [ref] on screen: held in [chat]'s cache, so not dropped,
/// and asked of the host where it is not there. In a hidden tab nothing is
/// held, asked or drawn.
class HeldPicture extends StatefulWidget {
  const HeldPicture({
    super.key,
    required this.chat,
    required this.ref,
    required this.builder,
  });

  final AgentChat chat;
  final String ref;

  /// [kept] while the cache has it, to be drawn by its ref.
  final Widget Function(BuildContext context, bool kept) builder;

  @override
  State<HeldPicture> createState() => _HeldPictureState();
}

class _HeldPictureState extends State<HeldPicture> {
  ({AgentChat chat, String ref})? _held;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(HeldPicture old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final want = Visibility.of(context)
        ? (chat: widget.chat, ref: widget.ref)
        : null;
    if (want == _held) return;
    // Taken before the old one is let go, which may be the same picture.
    want?.chat.pictureCache.hold(want.ref);
    _release();
    _held = want;
    want?.chat.pictureOf(want.ref);
  }

  void _release() {
    final held = _held;
    held?.chat.pictureCache.release(held.ref);
    _held = null;
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _held == null
      ? const SizedBox.shrink()
      : ListenableBuilder(
          listenable: widget.chat.pictureCache,
          builder: (context, _) => widget.builder(
            context,
            widget.chat.pictureCache.of(widget.ref) != null,
          ),
        );
}
