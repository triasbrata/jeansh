import 'dart:async';

import 'package:flutter/material.dart';

import '../../agent/agent_chat.dart';
import '../../agent/picture_cache.dart';
import '../file_editor_page.dart' show showPicture;
import '../toast.dart';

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
    this.height,
    this.from,
    this.source,
    this.lets = false,
    required this.builder,
  });

  final AgentChat chat;
  final String ref;
  final int? width;

  /// With [width], the most pixels tall the thumbnail is.
  final int? height;

  /// What reads it, where it is not the host's kept pictures.
  final AgentPictures? from;

  /// What [from] reads through: see [AgentChat.pictureOf].
  final Object? source;

  /// With [width], whether the thumbnail is one frame that does not move and
  /// the bytes are let go of once it is drawn, so that the cache's limit holds
  /// them.
  final bool lets;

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
  ({ImageStream stream, ImageStreamListener listener})? _drawing;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _shown = Visibility.of(context);
    if (!_shown) _release();
  }

  @override
  void didUpdateWidget(HeldPicture old) {
    super.didUpdateWidget(old);
    if (_held?.key != widget.chat.pictureKey(widget.ref)) {
      _stopDrawing();
      _release();
    }
  }

  void _hold(PictureCache cache, PictureKey key) {
    if (_held?.key == key) return;
    _release();
    cache.hold(key);
    _held = (cache: cache, key: key);
  }

  void _stopDrawing() {
    final drawing = _drawing;
    drawing?.stream.removeListener(drawing.listener);
    _drawing = null;
  }

  /// Once [image] is decoded, or cannot be, its bytes are not held here.
  void _letGoWhenDrawn(BuildContext context, ImageProvider image) {
    if (_drawing != null) return;
    final chat = widget.chat;
    final ref = widget.ref;
    // After the frame, by when what draws it listens for itself.
    void done([String? why]) {
      WidgetsBinding.instance
        ..addPostFrameCallback((_) {
          if (!mounted || widget.ref != ref) return;
          if (why != null) chat.pictureBroken(ref, why);
          _stopDrawing();
          _release();
        })
        ..ensureVisualUpdate();
    }

    final stream = image.resolve(createLocalImageConfiguration(context));
    final listener = ImageStreamListener((info, _) {
      info.dispose();
      done();
    }, onError: (_, _) => done('Not a picture this app can open'));
    _drawing = (stream: stream, listener: listener);
    stream.addListener(listener);
  }

  void _release() {
    final held = _held;
    held?.cache.release(held.key);
    _held = null;
  }

  @override
  void dispose() {
    _stopDrawing();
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
        : cache.thumbnail(key, width, widget.height, widget.lets);
    if (width != null && _held == null && cache.decoded(image)) {
      return widget.builder(context, image, false);
    }
    _hold(cache, key);
    final there = chat.pictureOf(
      widget.ref,
      from: widget.from,
      source: widget.source,
    );
    if (widget.lets && width != null && there.bytes != null) {
      _letGoWhenDrawn(context, image);
    }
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

/// Opens the host's picture [ref], called [name], in the viewer: asked of the
/// host where it is not kept, and opened when it is there.
Future<void> openHeldPicture(
  BuildContext context,
  AgentChat chat,
  String ref,
  String name, {
  AgentPictures? from,
  Object? source,
}) async {
  final key = chat.pictureKey(ref);
  // Held from before it comes, so that it is not dropped on arrival.
  final cache = chat.pictureCache..hold(key);
  final bytes = await chat.retryPicture(ref, from: from, source: source);
  if (!context.mounted) {
    cache.release(key);
    return;
  }
  // Not over another tab, or over what was opened while it was read.
  final here =
      Visibility.of(context) && (ModalRoute.of(context)?.isCurrent ?? true);
  if (here && bytes != null) {
    unawaited(showPicture(context, HostPicture(key, cache), name));
    // The viewer holds it itself from the frame that builds it.
    WidgetsBinding.instance.addPostFrameCallback((_) => cache.release(key));
    return;
  }
  cache.release(key);
  if (here) {
    showToast(
      context,
      chat.pictureProblem(ref) == null
          ? 'Picture not loaded from the host. Tap it to try again.'
          : '${chat.pictureProblem(ref)}.',
      type: TuiToastType.warning,
      duration: const Duration(seconds: 5),
    );
  }
}
