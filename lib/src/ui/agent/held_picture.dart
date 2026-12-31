import 'package:flutter/widgets.dart';

import '../../agent/agent_chat.dart';
import '../../agent/picture_cache.dart';

/// A host's picture [ref] on screen: whole, or with [width] a thumbnail. Its
/// bytes are held in [chat]'s cache, so not dropped, and asked of the host
/// where they are not there; a thumbnail already decoded needs neither. In a
/// hidden tab nothing is held, asked or drawn.
class HeldPicture extends StatefulWidget {
  const HeldPicture({
    super.key,
    required this.chat,
    required this.ref,
    this.width,
    required this.builder,
  });

  final AgentChat chat;
  final String ref;
  final int? width;

  /// With no [image] yet, [loading] tells one still being read from one that
  /// cannot be had.
  final Widget Function(
    BuildContext context,
    ImageProvider? image,
    bool loading,
  )
  builder;

  @override
  State<HeldPicture> createState() => _HeldPictureState();
}

class _HeldPictureState extends State<HeldPicture> {
  ({PictureCache cache, PictureKey key})? _held;
  bool _shown = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shown = Visibility.of(context);
    if (!_shown) _release();
  }

  @override
  void didUpdateWidget(HeldPicture old) {
    super.didUpdateWidget(old);
    if (_held?.key != widget.chat.pictureKey(widget.ref)) _release();
  }

  void _hold(PictureCache cache, PictureKey key) {
    if (_held?.key == key) return;
    _release();
    cache.hold(key);
    _held = (cache: cache, key: key);
  }

  void _release() {
    final held = _held;
    held?.cache.release(held.key);
    _held = null;
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  Widget _picture(BuildContext context) {
    final chat = widget.chat;
    final cache = chat.pictureCache;
    final key = chat.pictureKey(widget.ref);
    final width = widget.width;
    final image = width == null
        ? HostPicture(key, cache)
        : cache.thumbnail(key, width);
    if (width != null && _held == null && cache.decoded(image)) {
      return widget.builder(context, image, false);
    }
    _hold(cache, key);
    final there = chat.pictureOf(widget.ref);
    return widget.builder(
      context,
      there.bytes == null ? null : image,
      there.bytes == null && !there.gone && !there.unread,
    );
  }

  @override
  Widget build(BuildContext context) => !_shown
      ? const SizedBox.shrink()
      : ListenableBuilder(
          listenable: Listenable.merge([widget.chat, widget.chat.pictureCache]),
          builder: (context, _) => _picture(context),
        );
}
