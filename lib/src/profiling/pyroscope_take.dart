/// "Save the last minute" (#1307): reads the CPU samples the Dart VM still holds
/// for the UI isolate and pushes them to a Pyroscope on this machine.
///
/// Only a profile build made with
/// `--dart-define=WREN_PYROSCOPE=http://127.0.0.1:4040` has a target, and the
/// samples are there only with the engine's `enable-dart-profiling` switch
/// (docs/profiling.md).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'perfetto_pprof.dart';

/// What asked for the profile.
enum Asked { hand, slow }

/// Where profiles go, or null for nowhere: the build's `WREN_PYROSCOPE`, only
/// `http://127.0.0.1:PORT`, and only in a profile build.
Uri? pyroscopeTarget([
  String value = const String.fromEnvironment('WREN_PYROSCOPE'),
  bool profile = kProfileMode,
]) {
  const prefix = 'http://127.0.0.1:';
  if (!profile || !value.startsWith(prefix)) return null;
  var port = value.substring(prefix.length);
  while (port.endsWith('/')) {
    port = port.substring(0, port.length - 1);
  }
  if (!RegExp(r'^[0-9]{1,5}$').hasMatch(port)) return null;
  final n = int.parse(port);
  if (n < 1 || n > 65535) return null;
  return Uri(scheme: 'http', host: '127.0.0.1', port: n);
}

/// One profile taken. [error] is null when Pyroscope has it.
class Take {
  const Take({this.samples = 0, this.error});

  final int samples;
  final String? error;
}

/// Takes the last [window] of the UI isolate's samples and pushes them to
/// [target]. Nothing but the VM's own work runs on the UI isolate: the request,
/// the decoding and the push each have an isolate of their own.
///
/// The VM stops the isolate while it gathers its samples (about half a second
/// at 250 Hz): [fetched] is called once that is over.
Future<Take> takeProfile({
  required Uri target,
  required String version,
  required String screen,
  required Asked asked,
  Duration window = const Duration(seconds: 60),
  VoidCallback? fetched,
  @visibleForTesting Future<Uri?> Function() vm = _serviceUri,
}) async {
  try {
    // Asking the VM stops the app: not for a Pyroscope that is not there.
    if (!await _listening(target)) {
      return const Take(error: 'Pyroscope is not running');
    }
    final service = await vm();
    final isolate = Service.getIsolateId(Isolate.current);
    if (service == null || isolate == null) {
      return const Take(error: 'no VM service in this build');
    }
    final micros = window.inMicroseconds;
    final Map<String, Object?> reply;
    try {
      reply = await Isolate.run(() => fetchSamples(service, isolate, micros));
    } finally {
      fetched?.call();
    }
    final labels = {'version': version, 'screen': screen, 'asked': asked.name};
    return await Isolate.run(() => pushSamples(target, reply, labels));
  } on StateError catch (e) {
    // These are this file's own words.
    return Take(error: e.message);
  } catch (e) {
    // The service's address holds its token: the error's type alone.
    return Take(error: '${e.runtimeType}');
  }
}

Future<Uri?> _serviceUri() async => (await Service.getInfo()).serverUri;

Future<bool> _listening(Uri target) async {
  try {
    final socket = await Socket.connect(
      target.host,
      target.port,
      timeout: const Duration(seconds: 2),
    );
    socket.destroy();
    return true;
  } on SocketException {
    return false;
  }
}

/// Asks the VM service at [service] for [isolate]'s samples of the last
/// [micros], in Perfetto's format (a tenth the size of the JSON one).
@visibleForTesting
Future<Map<String, Object?>> fetchSamples(
  Uri service,
  String isolate,
  int micros,
) async {
  if (service.host != '127.0.0.1') {
    throw StateError('the VM service is not on 127.0.0.1');
  }
  final http = HttpClient()..findProxy = (_) => 'DIRECT';
  final ws = await WebSocket.connect(
    service.replace(scheme: 'ws', path: '${service.path}ws').toString(),
    customClient: http,
  ).timeout(const Duration(seconds: 10));
  try {
    final replies = StreamIterator<Object?>(ws);
    var id = 0;
    Future<Map<String, Object?>> call(
      String method, [
      Map<String, Object?> params = const {},
    ]) async {
      final mine = '${++id}';
      ws.add(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': mine,
          'method': method,
          'params': params,
        }),
      );
      while (await replies.moveNext().timeout(const Duration(seconds: 30))) {
        final m = jsonDecode(replies.current! as String) as Map;
        if (m['id'] != mine) continue;
        if (m['error'] != null) {
          // What it says of the samples when the switch was left out.
          throw StateError(
            'the VM refused $method: was it started with '
            'enable-dart-profiling?',
          );
        }
        return (m['result'] as Map).cast<String, Object?>();
      }
      throw StateError('the VM service closed');
    }

    final now = (await call('getVMTimelineMicros'))['timestamp']! as int;
    // The same moment on the wall: reading the samples takes a while.
    final wall = DateTime.now().microsecondsSinceEpoch;
    final reply = await call('getPerfettoCpuSamples', {
      'isolateId': isolate,
      'timeOriginMicros': now - micros,
      'timeExtentMicros': micros,
    });
    return {...reply, 'vmMicros': now, 'wallMicros': wall};
  } finally {
    await ws.close();
    http.close(force: true);
  }
}

/// Turns a [fetchSamples] reply into pprof and posts it.
@visibleForTesting
Future<Take> pushSamples(
  Uri target,
  Map<String, Object?> reply,
  Map<String, String> labels, {
  Duration wait = const Duration(seconds: 10),
}) async {
  final profile = perfettoToPprof(
    base64Decode(reply['samples']! as String),
    periodMicros: reply['samplePeriod']! as int,
    vmNowMicros: reply['vmMicros']! as int,
    wallNowMicros: reply['wallMicros']! as int,
  );
  if (profile == null) return const Take(error: 'no samples');

  final name = [
    for (final e in labels.entries) '${e.key}=${labelValue(e.value)}',
  ].join(',');
  final url = target.replace(
    path: '/ingest',
    queryParameters: {
      'name': 'wren{$name}',
      'from': '${profile.fromMicros ~/ 1000000}',
      'until': '${(reply['wallMicros']! as int) ~/ 1000000}',
      'spyName': 'dartspy',
    },
  );
  final http = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = wait;
  try {
    // No `format` in the query: with format=pprof the server reads the whole
    // body as the profile and never looks for the part.
    const bound = 'wren-profile-boundary';
    final request = await http.postUrl(url);
    request.followRedirects = false;
    request.headers.contentType = ContentType(
      'multipart',
      'form-data',
      parameters: {'boundary': bound},
    );
    request.add(
      utf8.encode(
        '--$bound\r\n'
        'Content-Disposition: form-data; name="profile"; filename="p.pprof"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n',
      ),
    );
    request.add(profile.bytes);
    request.add(utf8.encode('\r\n--$bound--\r\n'));
    final response = await request.close().timeout(wait);
    await response.drain<void>().timeout(wait);
    return Take(
      samples: profile.samples,
      error: response.statusCode == 200
          ? null
          : 'Pyroscope said ${response.statusCode}',
    );
  } finally {
    http.close(force: true);
  }
}

/// A label's value with nothing Pyroscope's `name{k=v}` form would read.
@visibleForTesting
String labelValue(String value) {
  final clean = value.replaceAll(RegExp(r'[^A-Za-z0-9._+-]'), '_');
  return clean.isEmpty ? 'unknown' : clean;
}
