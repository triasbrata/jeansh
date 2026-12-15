import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_login.dart';
import 'package:sshbox/src/session/terminal_session.dart';

/// The save command run by a real sh under a throwaway HOME, as the host's
/// exec channel would: its stdin is what the app writes.
Future<CommandChannel> _sh(String command, String home) async {
  final p = await Process.start(
    '/bin/sh',
    ['-c', command],
    environment: {'HOME': home, 'PATH': '/usr/bin:/bin'},
    includeParentEnvironment: false,
  );
  final out = StreamController<Uint8List>();
  p.stdout.listen((b) => out.add(Uint8List.fromList(b)), onDone: out.close);
  return (
    output: out.stream,
    write: (Uint8List d) => p.stdin.add(d),
    close: () => p.kill(),
  );
}

void main() {
  test('the token is stored for jeansh-agent: mode 600 in a 700 folder, '
      'replacing a file that was readable by others, the value on stdin '
      'alone', () async {
    final home = Directory.systemTemp.createTempSync('jeansh-login');
    addTearDown(() => home.deleteSync(recursive: true));
    final dir = Directory('${home.path}/.config/jeansh')
      ..createSync(recursive: true);
    Process.runSync('chmod', ['755', dir.path]);
    final file = File('${dir.path}/claude.env')
      ..writeAsStringSync('CLAUDE_CODE_OAUTH_TOKEN=old\n');
    Process.runSync('chmod', ['644', file.path]);

    final problem = await saveClaudeToken(
      (c) => _sh(c, home.path),
      'sk-ant-oat01-LIVE_TOKEN',
    );
    expect(problem, isNull);
    expect(
      file.readAsStringSync(),
      'CLAUDE_CODE_OAUTH_TOKEN=sk-ant-oat01-LIVE_TOKEN\n',
    );
    String mode(String path) =>
        (Process.runSync('stat', [
                  Platform.isMacOS ? '-f' : '-c',
                  Platform.isMacOS ? '%Lp' : '%a',
                  path,
                ]).stdout
                as String)
            .trim();
    expect(mode(file.path), '600');
    expect(mode(dir.path), '700');
  });

  test('a token with a quote or a dollar is stored as it is, and runs '
      'nothing', () async {
    final home = Directory.systemTemp.createTempSync('jeansh-login');
    addTearDown(() => home.deleteSync(recursive: true));
    final problem = await saveClaudeToken(
      (c) => _sh(c, home.path),
      r"a'b$(touchpwned)`x`",
    );
    expect(problem, isNull);
    expect(
      File('${home.path}/.config/jeansh/claude.env').readAsStringSync(),
      "CLAUDE_CODE_OAUTH_TOKEN=a'b\$(touchpwned)`x`\n",
    );
    expect(File('${home.path}/pwned').existsSync(), isFalse);
  });
}
