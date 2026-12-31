import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// The pictures read from hosts, held once for all chats of the app.
final hostPictures = PictureCache();

/// Pictures by their ref, which is their hash: at most [limit] bytes of them,
/// the oldest dropped first. One on screen is never dropped, also when those
/// on screen are over the limit together, else they would be read without end.
/// One dropped leaves nothing in Flutter's image cache.
class PictureCache extends ChangeNotifier {
  PictureCache({this.limit = 24 * 1024 * 1024});

  final int limit;

  /// Oldest first.
  final _kept = <String, _Kept>{};
  final _onScreen = <String, int>{};
  bool _trimAsked = false;

  int get bytes => _kept.values.fold(0, (n, kept) => n + kept.bytes.length);

  /// The bytes of [ref], if kept. A [chat] that asks uses it from now on.
  Uint8List? of(String ref, [Object? chat]) {
    final kept = _kept[ref];
    if (chat != null) kept?.chats.add(chat);
    return kept?.bytes;
  }

  void put(String ref, Uint8List bytes, Object chat) {
    _kept.putIfAbsent(ref, () => _Kept(bytes)).chats.add(chat);
    _trim();
    notifyListeners();
  }

  /// [ref] is on screen until it is released as often as it was held.
  void hold(String ref) => _onScreen[ref] = (_onScreen[ref] ?? 0) + 1;

  void release(String ref) {
    final left = (_onScreen[ref] ?? 1) - 1;
    if (left > 0) {
      _onScreen[ref] = left;
    } else {
      _onScreen.remove(ref);
      _trimSoon();
    }
  }

  /// [chat] is gone: what no other chat uses goes with it.
  void forget(Object chat) {
    for (final kept in _kept.values) {
      kept.chats.remove(chat);
    }
    _trimSoon();
  }

  /// [ref] drawn [width] pixels wide. What draws it holds no bytes, and its
  /// key in the image cache is the ref.
  ImageProvider thumbnail(String ref, int width) {
    _kept[ref]?.widths.add(width);
    return ResizeImage(HostPicture(ref, this), width: width);
  }

  // After the frame's building: one list's chip lets go as another takes hold.
  void _trimSoon() {
    if (_trimAsked) return;
    _trimAsked = true;
    scheduleMicrotask(() {
      _trimAsked = false;
      if (_trim()) notifyListeners();
    });
  }

  bool _trim() {
    var over = bytes - limit;
    final drop = <String>[];
    for (final MapEntry(key: ref, value: kept) in _kept.entries) {
      if (_onScreen.containsKey(ref)) continue;
      if (kept.chats.isEmpty || over > 0) {
        drop.add(ref);
        over -= kept.bytes.length;
      }
    }
    for (final ref in drop) {
      final kept = _kept.remove(ref)!;
      final picture = HostPicture(ref, this);
      for (final width in kept.widths) {
        unawaited(ResizeImage(picture, width: width).evict());
      }
      for (final most in kept.whole) {
        unawaited(_within(picture, most).evict());
      }
    }
    return drop.isNotEmpty;
  }
}

class _Kept {
  _Kept(this.bytes);

  final Uint8List bytes;
  final chats = <Object>{};

  /// The widths of its thumbnails, and the sizes it was drawn whole at: each
  /// an image cache entry of its own.
  final widths = <int>{};
  final whole = <int>{};
}

ResizeImage _within(ImageProvider image, int most) => ResizeImage(
  image,
  width: most,
  height: most,
  policy: ResizeImagePolicy.fit,
);

/// [image] as a viewer draws it, no more than [most] pixels each way. A
/// host's picture is noted, to leave the image cache when it is dropped.
ImageProvider wholePicture(ImageProvider image, int most) {
  if (image is HostPicture) image.cache._kept[image.ref]?.whole.add(most);
  return _within(image, most);
}

/// A picture of [cache], whole. Named by its ref alone, so that neither what
/// draws it nor the image cache keeps its bytes.
class HostPicture extends ImageProvider<HostPicture> {
  const HostPicture(this.ref, this.cache);

  final String ref;
  final PictureCache cache;

  Uint8List? get bytes => cache.of(ref);

  @override
  Future<HostPicture> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    HostPicture key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final kept = bytes;
    if (kept == null) {
      // Not remembered as broken: it is read from the host again.
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(this));
      throw StateError('picture not kept');
    }
    return decode(await ui.ImmutableBuffer.fromUint8List(kept));
  }

  @override
  bool operator ==(Object other) =>
      other is HostPicture && other.ref == ref && other.cache == cache;

  @override
  int get hashCode => Object.hash(ref, cache);
}
