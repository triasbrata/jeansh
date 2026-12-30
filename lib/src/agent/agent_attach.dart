import 'dart:async';
import 'dart:convert' show base64Encode;
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

/// What the agent composer takes besides text: pictures that go to Claude as
/// image blocks, other files that go up to the host and are named in the text
/// as `@path`, and `@` itself, which offers the project's files.

/// The most a picture may be, as picked, dropped or pasted.
const attachImageLimit = 20 * 1024 * 1024;

/// A picture is sent as it is when it is no wider than this and no larger than
/// [sendImageBytes]; else it is scaled down and sent as a PNG. Claude shrinks
/// anything past 1568 px on its long side anyway, and takes at most 5 MB of
/// base64 (3.75 MB of bytes) in a block.
const sendImageEdge = 1568;
const sendImageBytes = 3500 * 1000;

/// A picture on the host's side of nothing: the bytes, as they go in a block.
class AttachedImage {
  const AttachedImage({
    required this.name,
    required this.mediaType,
    required this.bytes,
  });

  final String name;
  final String mediaType;
  final Uint8List bytes;
}

/// Why a file was not taken.
class AttachException implements Exception {
  const AttachException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// `image/png`, `image/jpeg`, `image/gif` or `image/webp` by what [bytes]
/// start with, else null. Never by the name, which can say anything.
String? imageMediaType(Uint8List b) {
  bool at(int i, List<int> m) {
    if (b.length < i + m.length) return false;
    for (var k = 0; k < m.length; k++) {
      if (b[i + k] != m[k]) return false;
    }
    return true;
  }

  if (at(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
    return 'image/png';
  }
  if (at(0, [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
  if (at(0, [0x47, 0x49, 0x46, 0x38])) return 'image/gif';
  if (at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x57, 0x45, 0x42, 0x50])) {
    return 'image/webp';
  }
  return null;
}

/// [name] with its extension made to say what [mediaType] is.
String _named(String name, String mediaType) {
  final ext = switch (mediaType) {
    'image/png' => 'png',
    'image/jpeg' => 'jpg',
    'image/gif' => 'gif',
    _ => 'webp',
  };
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  return '${stem.isEmpty ? 'image' : stem}.$ext';
}

/// [bytes] as a picture to send: checked by its own header, refused when it is
/// no picture Claude reads or is past [attachImageLimit], and scaled down when
/// it is larger than a block should be.
Future<AttachedImage> prepareImage(Uint8List bytes, String name) async {
  if (bytes.length > attachImageLimit) {
    throw AttachException(
      '$name is bigger than ${attachImageLimit ~/ (1024 * 1024)} MB, the '
      'most a picture may be.',
    );
  }
  final type = imageMediaType(bytes);
  if (type == null) {
    throw AttachException(
      'Not a picture Claude can read: $name. A PNG, JPEG, GIF or WebP is.',
    );
  }
  final ui.ImageDescriptor descriptor;
  try {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
  } on Exception {
    throw AttachException('$name could not be read as a picture.');
  }
  try {
    final w = descriptor.width, h = descriptor.height;
    // Its size read from the header: a few big pixels cost memory, not bytes.
    if (w * h > 120 * 1000 * 1000) {
      throw AttachException('$name is $w × $h pixels, more than can be read.');
    }
    if (w <= sendImageEdge &&
        h <= sendImageEdge &&
        bytes.length <= sendImageBytes) {
      return AttachedImage(name: name, mediaType: type, bytes: bytes);
    }
    // Down to the edge, and again by a quarter of the area until it fits.
    var scale = (sendImageEdge / (w > h ? w : h)).clamp(0.0, 1.0);
    for (var round = 0; round < 6; round++) {
      final tw = (w * scale).round().clamp(1, w);
      final th = (h * scale).round().clamp(1, h);
      final codec = await descriptor.instantiateCodec(
        targetWidth: tw,
        targetHeight: th,
      );
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      codec.dispose();
      if (data == null) break;
      final png = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      if (png.length <= sendImageBytes) {
        return AttachedImage(
          name: _named(name, 'image/png'),
          mediaType: 'image/png',
          bytes: png,
        );
      }
      scale *= 0.7;
    }
    throw AttachException('$name is too large to send, even scaled down.');
  } finally {
    descriptor.dispose();
  }
}

/// The user message Claude Code takes for [text] with [images]: the pictures
/// first, then the words.
Map<String, Object?> userMessage(String text, List<AttachedImage> images) {
  final String? plain = images.isEmpty ? text : null;
  return {
    'type': 'user',
    'message': {
      'role': 'user',
      'content':
          plain ??
          [
            for (final image in images)
              {
                'type': 'image',
                'source': {
                  'type': 'base64',
                  'media_type': image.mediaType,
                  'data': base64Encode(image.bytes),
                },
              },
            if (text.trim().isNotEmpty) {'type': 'text', 'text': text},
          ],
    },
  };
}

/// A file above this goes up only after the user says so.
const confirmUploadBytes = 10 * 1024 * 1024;

/// Where a file attached to [project]'s agent is put on the host: a folder of
/// the project's own, `.jeansh/uploads`, so the agent finds it by a relative
/// `@path` and nothing is left in `/tmp`.
String uploadFolder(String project) =>
    '${project.endsWith('/') ? project.substring(0, project.length - 1) : project}'
    '/.jeansh/uploads';

/// [name] made safe to be a file's name on the host and a word in a message:
/// no directory, and nothing but letters, digits, `.`, `-` and `_`.
String uploadFileName(String name) {
  final base = name.split('/').last.split(r'\').last;
  final safe = base.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  return safe.isEmpty || safe == '.' || safe == '..' ? 'upload' : safe;
}

int _lastStamp = 0;

/// What goes before an uploaded file's name, so that two of one name never
/// meet on the host: the time of [now], moved on where the last one was given
/// the same or a later one.
String uploadStamp([DateTime? now]) {
  final at = (now ?? DateTime.now()).millisecondsSinceEpoch;
  _lastStamp = at > _lastStamp ? at : _lastStamp + 1;
  return _lastStamp.toRadixString(36);
}

/// A size as people read it: `830 B`, `1.4 MB`.
String humanSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// The project's files from the agent's `files` answer: one path a line, a
/// folder ending in `/`; the last line says when the list was cut.
class ProjectFiles {
  const ProjectFiles(this.paths, {this.truncated = false});

  factory ProjectFiles.parse(String out) {
    final lines = out.split('\n').where((l) => l.isNotEmpty).toList();
    final cut = lines.isNotEmpty && lines.last == '...TRUNCATED';
    if (cut) lines.removeLast();
    return ProjectFiles(lines, truncated: cut);
  }

  final List<String> paths;
  final bool truncated;

  /// Up to [limit] paths for [query], best first: names that start with it,
  /// then names that hold it, then paths that hold it; each by shorter first.
  List<String> matching(String query, {int limit = 8}) {
    final q = query.toLowerCase();
    if (q.isEmpty) {
      // The top of the tree: files and folders with no folder above them.
      return paths
          .where((p) => !p.substring(0, p.length - 1).contains('/'))
          .take(limit)
          .toList();
    }
    int rank(String p) {
      final trimmed = p.endsWith('/') ? p.substring(0, p.length - 1) : p;
      final name = trimmed.split('/').last.toLowerCase();
      if (name.startsWith(q)) return 0;
      if (name.contains(q)) return 1;
      if (p.toLowerCase().startsWith(q)) return 2;
      if (p.toLowerCase().contains(q)) return 3;
      return -1;
    }

    final hits = <({String path, int rank})>[];
    for (final p in paths) {
      final r = rank(p);
      if (r >= 0) hits.add((path: p, rank: r));
    }
    hits.sort((a, b) {
      final byRank = a.rank.compareTo(b.rank);
      return byRank != 0 ? byRank : a.path.length.compareTo(b.path.length);
    });
    return [for (final h in hits.take(limit)) h.path];
  }
}

/// An `@` being typed: the text from the `@` to the caret, which starts the
/// text or follows a space.
class MentionQuery {
  const MentionQuery(this.start, this.end, this.query);
  final int start;
  final int end;
  final String query;
}

MentionQuery? mentionAt(String text, int caret) {
  if (caret < 1 || caret > text.length) return null;
  var i = caret;
  while (i > 0) {
    final c = text[i - 1];
    if (c == '@') {
      if (i - 1 == 0 || RegExp(r'\s').hasMatch(text[i - 2])) {
        return MentionQuery(i - 1, caret, text.substring(i, caret));
      }
      return null;
    }
    if (RegExp(r'\s').hasMatch(c)) return null;
    i--;
  }
  return null;
}

/// [value] with the mention being typed replaced by `@path`; a file is
/// followed by a space, a folder is left open to go on into.
TextEditingValue applyMention(
  TextEditingValue value,
  MentionQuery mention,
  String path,
) {
  final quoted = RegExp(r'\s').hasMatch(path);
  final word = quoted ? '@"$path"' : '@$path';
  final tail = path.endsWith('/') ? '' : ' ';
  final text = value.text.replaceRange(
    mention.start,
    mention.end,
    '$word$tail',
  );
  return TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(
      offset: mention.start + word.length + tail.length,
    ),
  );
}

/// The files named by `@.jeansh/uploads/<name>` in a sent message, in order:
/// what the composer put there when a file was attached.
List<String> uploadMentions(String text) => [
  for (final m in RegExp(
    r'(?:^|\s)@(\.jeansh/uploads/[A-Za-z0-9._-]+)',
  ).allMatches(text))
    m[1]!,
];
