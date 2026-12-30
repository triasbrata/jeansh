import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/terminal_names.dart';

/// Has tmux on host [hostId] push what runs in each session of [programs],
/// through a control client of the test's own, gone at the end of the test.
/// Returns what says it anew.
Future<void Function(Map<String, String>)> hearPrograms(
  String hostId,
  Map<String, String> programs,
) async {
  final names = TerminalNames.of(hostId);
  final output = StreamController<Uint8List>(sync: true);
  final owner = Object();
  late String watched;
  void line(String text) =>
      output.add(Uint8List.fromList(utf8.encode('$text\n')));
  void says(Map<String, String> programs) => line(
    '%subscription-changed jeansh-names \$0 - - - : '
    '${[for (final e in programs.entries) '${e.key}=${e.value}'].join(' ')} ',
  );
  names.listed(owner, [for (final s in programs.keys) '$s/ '].join('\n'), (
    command,
  ) async {
    watched = RegExp(r"sh '(.*)'$").firstMatch(command)![1]!;
    return (output: output.stream, write: (Uint8List _) {}, close: () {});
  });
  addTearDown(() => names.leave(owner));
  await Future<void>.value();
  await Future<void>.value();
  line('%session-changed \$0 $watched');
  says(programs);
  return says;
}
