@TestOn('!windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_terminals.dart';

import 'support/test_tmux.dart';

/// The terminals of no project against a real tmux (#1110): those of a project
/// that is gone are among them, and one is renamed for every device.
void main() {
  late Directory dir;
  late Map<String, String> env;
  late TestTmux server;
  late String wrapper;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('jl');
    server = TestTmux(dir, path: '/usr/bin:/bin');
    env = server.env;
    wrapper = env['SSHBOX_TMUX'] ?? '';
  });

  Future<String> sh(String command) async {
    final r = await Process.run(
      '/bin/sh',
      ['-c', command],
      environment: env,
      includeParentEnvironment: false,
      workingDirectory: dir.path,
    );
    return '${r.stdout}'.trim();
  }

  tearDown(() async {
    await server.killServer();
    dir.deleteSync(recursive: true);
  });

  Future<List<String>> sessions() async =>
      (await sh("'$wrapper' list-sessions -F '#{session_name}'")).split('\n')
        ..sort();

  group('against a real tmux', skip: realTmux == null ? 'no tmux here' : null, () {
    test('a removed project\'s terminals are of no project, and can be ended; '
        'an archived one\'s stay its own', () async {
      for (final name in [
        'ade_shop__1',
        'ade_shop_api_1',
        'ade_shop_api_2',
        'ade_shop_gone_1',
        'ade_shop_old_1',
      ]) {
        expect(await sh(terminalCreateCommand(name, dir.path)), 'ok');
      }
      // Moved to a project that is gone since.
      expect(await sh(terminalMoveCommand('ade_shop_api_2', 'left')), 'ok');

      // `old` is archived: still one of the workspace's.
      final loose = AgentTerminals(sh, 'shop', '', '~')
        ..known = () => {'api', 'old'};
      addTearDown(loose.dispose);
      await loose.refresh();
      expect([
        for (final t in loose.tabs) t.session,
      ], unorderedEquals(['ade_shop__1', 'ade_shop_api_2', 'ade_shop_gone_1']));
      // Three of them are numbered 1 or 2 by their names, told apart all the
      // same.
      expect({for (final t in loose.tabs) t.n}, hasLength(3));

      await loose.close(
        loose.tabs.singleWhere((t) => t.session == 'ade_shop_gone_1'),
      );
      expect(await sessions(), [
        'ade_shop__1',
        'ade_shop_api_1',
        'ade_shop_api_2',
        'ade_shop_old_1',
      ]);
      expect(loose.tabs, hasLength(2));
    });

    test('a terminal of no project is renamed for every device', () async {
      expect(await sh(terminalCreateCommand('ade_shop__1', dir.path)), 'ok');
      final here = AgentTerminals(sh, 'shop', '', '~');
      final there = AgentTerminals(sh, 'shop', '', '~');
      addTearDown(here.dispose);
      addTearDown(there.dispose);
      await here.refresh();

      const title = r"it's $HOME #S";
      expect(await here.rename(here.tabs.single, title), isTrue);
      await there.refresh();
      expect(there.tabs.single.label, title);
      expect(here.tabs.single.label, title);

      expect(await here.rename(here.tabs.single, ''), isTrue);
      await there.refresh();
      expect(there.tabs.single.label, 'Terminal 1');

      // Ended meanwhile: the host says no.
      final gone = here.tabs.single;
      await there.close(there.tabs.single);
      expect(await here.rename(gone, 'late'), isFalse);
    });
  });
}
