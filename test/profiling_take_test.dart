// The last minute's profile (#1307): only 127.0.0.1, off unless built for it,
// and what arrives is a pprof with nothing but three labels.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/profiling/perfetto_pprof.dart';
import 'package:sshbox/src/profiling/profiling.dart';
import 'package:sshbox/src/profiling/pyroscope_take.dart';

Uint8List _msg(void Function(ProtoWriter) fill) {
  final w = ProtoWriter();
  fill(w);
  return w.take();
}

/// What the VM writes: interned names, frames and a stack, then one packet a
/// sample. The stack is main → build → paint, sampled [times] times.
Uint8List _trace({int times = 3, int startNanos = 5000000000}) {
  Uint8List named(int iid, String text) => _msg(
    (w) => w
      ..number(1, iid)
      ..bytes(2, utf8.encode(text)),
  );
  final interned = _msg((w) {
    w
      ..bytes(5, named(1, 'main'))
      ..bytes(5, named(2, 'Widget.build'))
      ..bytes(5, named(3, 'Box.paint'))
      ..bytes(17, named(1, 'package:app/box.dart:12:3'))
      ..bytes(
        19,
        _msg(
          (m) => m
            ..number(1, 1)
            ..number(7, 1),
        ),
      );
    for (var i = 1; i <= 3; i++) {
      w.bytes(
        6,
        _msg(
          (f) => f
            ..number(1, i)
            ..number(2, i)
            ..number(3, i == 3 ? 1 : 0),
        ),
      );
    }
    w.bytes(
      7,
      _msg(
        (c) => c
          ..number(1, 9)
          ..number(2, 1)
          ..number(2, 2)
          ..number(2, 3),
      ),
    );
  });
  return _msg((trace) {
    trace.bytes(1, _msg((p) => p.bytes(12, interned)));
    for (var i = 0; i < times; i++) {
      trace.bytes(
        1,
        _msg(
          (p) => p
            ..number(8, startNanos + i * 4000000)
            ..bytes(
              66,
              _msg(
                (s) => s
                  ..number(3, 259)
                  ..number(4, 9),
              ),
            ),
        ),
      );
    }
  });
}

/// The pprof's samples as `leaf<caller<…` → [count, nanoseconds].
Map<String, List<int>> _stacks(Uint8List pprof) {
  final strings = <String>[];
  final functions = <int, int>{};
  final locations = <int, int>{};
  final samples = <Uint8List>[];
  for (final (field, value) in protoFields(pprof)) {
    switch (field) {
      case 2:
        samples.add(value as Uint8List);
      case 4:
        var id = 0, function = 0;
        for (final (f, v) in protoFields(value as Uint8List)) {
          if (f == 1) id = v as int;
          if (f == 4) {
            function = protoFields(v as Uint8List).first.$2 as int;
          }
        }
        locations[id] = function;
      case 5:
        final fields = {
          for (final (f, v) in protoFields(value as Uint8List)) f: v as int,
        };
        functions[fields[1]!] = fields[2]!;
      case 6:
        strings.add(utf8.decode(value as Uint8List));
    }
  }
  return {
    for (final sample in samples)
      [
        for (final (f, v) in protoFields(sample))
          if (f == 1) strings[functions[locations[v as int]]!],
      ].join('<'): [
        for (final (f, v) in protoFields(sample))
          if (f == 2) v as int,
      ],
  };
}

Map<String, Object?> _reply(Uint8List trace) => {
  'samples': base64Encode(trace),
  'samplePeriod': 4000,
  'vmMicros': 6000000,
  'wallMicros': 1700000000000000,
};

void main() {
  test('only http://127.0.0.1:PORT, and only in a profile build', () {
    expect(
      pyroscopeTarget('http://127.0.0.1:4040/', true),
      Uri.parse('http://127.0.0.1:4040'),
    );
    for (final no in [
      '',
      'http://localhost:4040',
      'http://0.0.0.0:4040',
      'http://10.0.0.1:4040',
      'https://127.0.0.1:4040',
      'http://127.0.0.1.example.com:4040',
      'http://127.0.0.1:4040@example.com',
      'http://127.0.0.1:4040/path',
      'http://127.0.0.1:0',
      'http://127.0.0.1:70000',
      'http://[::1]:4040',
    ]) {
      expect(pyroscopeTarget(no, true), isNull, reason: no);
    }
    expect(pyroscopeTarget('http://127.0.0.1:4040', false), isNull);
  });

  test('off unless the build says where to push', () {
    expect(pyroscopeTarget(), isNull);
    expect(canProfile, isFalse);
  });

  test('the VM\'s samples become pprof stacks, leaf first', () {
    final profile = perfettoToPprof(
      _trace(),
      periodMicros: 4000,
      vmNowMicros: 6000000,
      wallNowMicros: 1700000000000000,
    )!;
    expect(profile.samples, 3);
    // The first sample was one second before "now".
    expect(profile.fromMicros, 1700000000000000 - 1000000);
    expect(_stacks(profile.bytes), {
      'Box.paint<Widget.build<main': [3, 12000000],
    });
    final text = utf8.decode(profile.bytes, allowMalformed: true);
    expect(text, contains('package:app/box.dart'));
    expect(text, isNot(contains('box.dart:12')));

    expect(
      perfettoToPprof(
        _trace(times: 0),
        periodMicros: 4000,
        vmNowMicros: 0,
        wallNowMicros: 0,
      ),
      isNull,
    );
  });

  test('a push carries three labels and no format', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <(Uri, List<int>)>[];
    server.listen((request) async {
      final body = await request.fold<List<int>>([], (a, b) => a..addAll(b));
      seen.add((request.uri, body));
      await request.response.close();
    });
    final took = await pushSamples(
      Uri.parse('http://127.0.0.1:${server.port}'),
      _reply(_trace()),
      {'version': '2.0.0+1{x=y}', 'screen': 'terminal', 'asked': 'slow'},
    );
    expect(took.error, isNull);
    expect(took.samples, 3);
    final (uri, body) = seen.single;
    expect(uri.path, '/ingest');
    expect(uri.queryParameters.keys, {'name', 'from', 'until', 'spyName'});
    expect(
      uri.queryParameters['name'],
      'wren{version=2.0.0+1_x_y_,screen=terminal,asked=slow}',
    );
    expect(latin1.decode(body), contains('name="profile"'));
  });

  test('a refusing Pyroscope is said, a redirect not followed', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    var asked = 0;
    server.listen((request) async {
      asked++;
      await request.drain<void>();
      await request.response.redirect(Uri.parse('http://127.0.0.1:1/'));
    });
    final took = await pushSamples(
      Uri.parse('http://127.0.0.1:${server.port}'),
      _reply(_trace()),
      {},
    );
    expect(took.error, contains('302'));
    expect(asked, 1);
  });

  test('the samples are asked of a VM service on 127.0.0.1 alone', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final asked = <Map<Object?, Object?>>[];
    server.listen((request) async {
      expect(request.uri.path, '/token=/ws');
      final ws = await WebSocketTransformer.upgrade(request);
      ws.listen((data) {
        final call = jsonDecode(data as String) as Map;
        asked.add(call);
        ws.add(
          jsonEncode({
            'id': call['id'],
            'result': call['method'] == 'getVMTimelineMicros'
                ? {'timestamp': 90000000}
                : {'samples': 'AA==', 'samplePeriod': 4000},
          }),
        );
      });
    });
    final reply = await fetchSamples(
      Uri.parse('http://127.0.0.1:${server.port}/token=/'),
      'isolates/1',
      60000000,
    );
    expect(reply['vmMicros'], 90000000);
    expect(reply['samples'], 'AA==');
    expect(asked.last['method'], 'getPerfettoCpuSamples');
    expect(asked.last['params'], {
      'isolateId': 'isolates/1',
      'timeOriginMicros': 30000000,
      'timeExtentMicros': 60000000,
    });

    await expectLater(
      fetchSamples(Uri.parse('http://192.0.2.1:80/x/'), 'isolates/1', 1),
      throwsStateError,
    );
  });

  test('a VM with its profiler off is said so, without its address', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      final ws = await WebSocketTransformer.upgrade(request);
      ws.listen((data) {
        final call = jsonDecode(data as String) as Map;
        ws.add(
          jsonEncode({
            'id': call['id'],
            if (call['method'] == 'getVMTimelineMicros')
              'result': {'timestamp': 1}
            else
              'error': {'code': 100, 'message': 'Feature is disabled'},
          }),
        );
      });
    });
    await expectLater(
      fetchSamples(
        Uri.parse('http://127.0.0.1:${server.port}/token=/'),
        'isolates/1',
        1,
      ),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          allOf(contains('enable-dart-profiling'), isNot(contains('token'))),
        ),
      ),
    );
  });
}
