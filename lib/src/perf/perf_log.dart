import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// The performance log: a JSON object a line, in `perf.log` and the files it
/// is turned over into, `perf.log.1` the newest of those. What may be written
/// is the caller's to keep: numbers and fixed words, never a name.
class PerfLog {
  PerfLog(this.folder, {this.maxBytes = 5 * 1024 * 1024, this.maxFiles = 5});

  final Directory folder;
  final int maxBytes;
  final int maxFiles;

  Future<void> _writing = Future.value();

  File _file([int old = 0]) =>
      File('${folder.path}/perf.log${old == 0 ? '' : '.$old'}');

  /// Lines go to disk in the order given, without the caller waiting.
  Future<void> add(Map<String, Object?> line) =>
      _writing = _writing.then((_) => _write(line)).catchError((_) {
        // A full disk costs the line, not the app.
      });

  Future<void> _write(Map<String, Object?> line) async {
    var bytes = utf8.encode('${jsonEncode(line)}\n');
    await folder.create(recursive: true);
    // Read each time: another window of the app may write here too.
    var size = await _file().exists() ? await _file().length() : 0;
    if (size > 0 && size + bytes.length > maxBytes) {
      for (var old = maxFiles - 1; old >= 0; old--) {
        final file = _file(old);
        if (!await file.exists()) continue;
        if (old == maxFiles - 1) {
          await file.delete();
        } else {
          await file.rename(_file(old + 1).path);
        }
      }
      size = 0;
    }
    // A line cut short, by a full disk or a crash, is left by itself.
    if (size > 0 && await _byteAt(size - 1) != 0x0A) {
      bytes = Uint8List.fromList([0x0A, ...bytes]);
    }
    await _file().writeAsBytes(bytes, mode: FileMode.append);
  }

  Future<int> _byteAt(int position) async {
    final file = await _file().open();
    try {
      await file.setPosition(position);
      return await file.readByte();
    } finally {
      await file.close();
    }
  }
}
