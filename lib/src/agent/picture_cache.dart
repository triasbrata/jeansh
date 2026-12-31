import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// The pictures read from hosts, held once for all chats of the app.
final hostPictures = PictureCache();

/// A picture of one host. A host names its pictures by their hash, but only
/// its own word says so: one host's picture never stands for another's.
typedef PictureKey = ({String? host, String ref});

/// At most [limit] bytes of hosts' pictures, the one used longest ago dropped
/// first. One on screen is never dropped, also when those on screen are over
/// the limit together, else they would be read without end.
///
/// Flutter's image cache keeps what it decoded, under [PictureKey]s, so it
/// never holds a picture's file: a thumbnail stays when the bytes go, and a
/// picture drawn whole goes with them.
class PictureCache extends ChangeNotifier {
  PictureCache({this.limit = 24 * 1024 * 1024});

  final int limit;

  /// The one used longest ago first.
  final _kept = <PictureKey, _Kept>{};
  final _onScreen = <PictureKey, int>{};

  /// How long each picture ever kept was, for a chip to say after it is gone.
  final _sizes = <PictureKey, int>{};
  bool _trimAsked = false;

  int get bytes => _kept.values.fold(0, (n, kept) => n + kept.bytes.length);

  /// The bytes of [key], if kept. A [chat] that asks uses it from now on.
  Uint8List? of(PictureKey key, [Object? chat]) {
    final kept = _kept[key];
    if (chat != null) kept?.chats.add(chat);
    return kept?.bytes;
  }

  int? sizeOf(PictureKey key) => _sizes[key];

  void put(PictureKey key, Uint8List bytes, Object chat) {
    _sizes[key] = bytes.length;
    _kept.putIfAbsent(key, () => _Kept(bytes)).chats.add(chat);
    _trim();
    notifyListeners();
  }

  /// Whether [key] is held.
  bool held(PictureKey key) => _onScreen.containsKey(key);

  /// [key] is on screen until it is released as often as it was held.
  void hold(PictureKey key) {
    _onScreen[key] = (_onScreen[key] ?? 0) + 1;
    // Used now: the last to go.
    final kept = _kept.remove(key);
    if (kept != null) _kept[key] = kept;
  }

  void release(PictureKey key) {
    final left = (_onScreen[key] ?? 1) - 1;
    if (left > 0) {
      _onScreen[key] = left;
    } else {
      _onScreen.remove(key);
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

  /// [key] drawn [width] pixels wide, or with [height] no wider nor taller
  /// than the two, with [still] its first frame alone. What draws it holds no
  /// bytes.
  ImageProvider thumbnail(
    PictureKey key,
    int width, [
    int? height,
    bool still = false,
  ]) => ResizeImage(
    HostPicture(key, this, still: still),
    width: width,
    height: height,
    policy: height == null ? ResizeImagePolicy.exact : ResizeImagePolicy.fit,
  );

  /// Whether the image cache has [image] decoded, to be drawn with no bytes.
  bool decoded(ImageProvider image) {
    var has = false;
    // A key of ours and its resized one are there at once.
    unawaited(
      image.obtainKey(ImageConfiguration.empty).then((key) {
        final status = PaintingBinding.instance.imageCache.statusForKey(key);
        has = status.keepAlive || status.live;
      }),
    );
    return has;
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
    final drop = <PictureKey>[];
    for (final MapEntry(:key, value: kept) in _kept.entries) {
      if (_onScreen.containsKey(key)) continue;
      if (kept.chats.isEmpty || over > 0) {
        drop.add(key);
        over -= kept.bytes.length;
      }
    }
    for (final key in drop) {
      final picture = HostPicture(key, this);
      for (final most in _kept.remove(key)!.whole) {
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

  /// The sizes it was drawn whole at, each an image cache entry of its own.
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
  if (image is HostPicture) image.cache._kept[image.picture]?.whole.add(most);
  return _within(image, most);
}

/// A picture of [cache]. Named by its host and ref alone, so that neither
/// what draws it nor the image cache keeps its bytes.
class HostPicture extends ImageProvider<HostPicture> {
  const HostPicture(this.picture, this.cache, {this.still = false});

  final PictureKey picture;
  final PictureCache cache;

  /// The first frame of one that moves, so that it does not move.
  final bool still;

  Uint8List? get bytes => cache.of(picture);

  @override
  Future<HostPicture> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    HostPicture key,
    ImageDecoderCallback decode,
  ) => still
      ? OneFrameImageStreamCompleter(_first(decode))
      : MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1);

  Future<ImageInfo> _first(ImageDecoderCallback decode) async {
    final codec = await _load(decode);
    try {
      return ImageInfo(image: (await codec.getNextFrame()).image);
    } finally {
      codec.dispose();
    }
  }

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final kept = bytes;
    if (kept == null) throw StateError('picture not kept');
    return decode(await ui.ImmutableBuffer.fromUint8List(kept));
  }

  @override
  bool operator ==(Object other) =>
      other is HostPicture &&
      other.picture == picture &&
      other.cache == cache &&
      other.still == still;

  @override
  int get hashCode => Object.hash(picture, cache, still);
}
