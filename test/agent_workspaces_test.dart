import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_import.dart';
import 'package:sshbox/src/agent/agent_workspaces.dart';
import 'package:sshbox/src/agent/workspace.dart';

import 'fake_agent_host.dart';

void main() {
  late FakeAgentHost host;
  late AgentWorkspaces ws;
  setUp(() {
    host = FakeAgentHost();
    ws = AgentWorkspaces(AgentCli(host.run, device: 'mac'));
  });

  // On a slow host a question can be answered after one asked later (#1315).
  test('an older answer landing after a newer one changes nothing', () async {
    Completer<void>? gate;
    final slow = AgentWorkspaces(
      AgentCli((command) async {
        // Answered as the host is now, and held back.
        final out = host.run(command);
        if (command.endsWith('" list')) await gate?.future;
        return out;
      }),
    );
    final told = <int>[];
    slow.onStates = told.add;
    await slow.create(name: 'Shop', path: '/srv/shop');
    host.states['shop/main'] = 'running';
    final held = gate = Completer<void>();
    final older = slow.refreshStates();
    gate = null;
    host.states['shop/main'] = 'sleeping';
    expect(await slow.refreshStates(), isTrue);
    expect(slow.stateOf('shop', 'main'), 'sleeping');
    held.complete();
    expect(await older, isFalse);
    expect(slow.stateOf('shop', 'main'), 'sleeping');
    expect(told, hasLength(1));
  });

  test('a v1 file, one folder and its tabs, reads as one project named after '
      'the folder', () {
    final w = Workspace.fromJson({
      'v': 1,
      'id': 'old',
      'name': 'Old',
      'folder': '~/dev/blurface-app',
      'tabs': [
        {'id': 'main', 'name': 'main', 'session': 's1'},
      ],
      'updated': 'u',
      'by': 'x',
    })!;
    expect(w.projects.single.name, 'blurface-app');
    expect(w.projects.single.path, '~/dev/blurface-app');
    expect(w.projects.single.tabs.single.session, 's1');
    expect(w.toJson()['v'], 2);
  });

  test(
    'a new workspace is stored as v2 with its first project and tab main',
    () async {
      final made = await ws.create(
        name: 'Blur Face',
        path: '/srv/blurface-app',
      );
      expect(made!.id, 'blur-face');
      final file = host.files['blur-face']!;
      expect(file['v'], 2);
      expect(file['by'], 'mac');
      final project = (file['projects'] as List).single as Map;
      expect(project['name'], 'blurface-app');
      expect(project['path'], '/srv/blurface-app');
      expect(
        ((project['tabs'] as List).single as Map)['id'],
        'blurface-app-main',
      );
      expect(ws.selectedProjectId, 'blurface-app');
      expect(ws.selectedTabId, 'blurface-app-main');
    },
  );

  test('projects can be any folder; the workspace name shows all agents, a '
      'project only its own', () async {
    await ws.create(name: 'w', path: '/a/svc-auth');
    await ws.addProject('w', name: 'media', path: '/b/c/media');
    await ws.addTab('w', 'media', name: 'ui');
    ws.selectWorkspace('w');
    expect(
      [for (final v in ws.visibleTabs) '${v.project.name}/${v.tab.name}'],
      ['svc-auth/main', 'media/ui'],
    );
    ws.selectProject('w', 'svc-auth');
    expect([for (final v in ws.visibleTabs) v.tab.id], ['svc-auth-main']);
    ws.selectProject('w', 'media');
    expect([for (final v in ws.visibleTabs) v.tab.id], ['media-ui']);
  });

  test('a new agent starts in its project\'s folder and keeps its session id; '
      'reopening resumes that session', () async {
    await ws.create(name: 'w', path: '/a/svc');
    await ws.addTab('w', 'svc', name: 'backend', model: 'opus');
    final start = host.commands.firstWhere((c) => c.contains(' start '));
    expect(start, contains("--cwd '/a/svc'"));
    expect(start, contains("--tab 'svc-backend'"));
    expect(start, contains("--model 'opus'"));
    expect(start, isNot(contains('--resume')));
    final saved = ws.selected!.project('svc')!.tabs.last;
    expect(saved.session, 'sess-1');
    expect(host.files['w'].toString(), contains('sess-1'));

    host.commands.clear();
    await ws.ensureStarted('w', 'svc-backend');
    final again = host.commands.firstWhere((c) => c.contains(' start '));
    expect(again, contains("--resume 'sess-1'"));
    // The session id is not written again.
    expect(host.commands.where((c) => c.contains('ws put')), isEmpty);
  });

  test(
    'a write that lost the race reloads, says so, and changes nothing',
    () async {
      await ws.create(name: 'w', path: '/a/svc');
      host.beforePut = () =>
          host.otherDeviceWrites('w', (d) => d['name'] = 'Renamed');
      final ok = await ws.rename('w', 'Mine');
      expect(ok, isFalse);
      expect(ws.notice, contains('another device'));
      expect(ws.selected!.name, 'Renamed');
      expect(host.files['w']!['name'], 'Renamed');
    },
  );

  test(
    'removing a project and deleting a workspace stop their agents first',
    () async {
      await ws.create(name: 'w', path: '/a/svc');
      await ws.addProject('w', name: 'media', path: '/b/media');
      await ws.addTab('w', 'media', name: 'ui');
      await ws.ensureStarted('w', 'svc-main');
      expect(host.states.keys, containsAll(['w/svc-main', 'w/media-ui']));
      expect(await ws.removeProject('w', 'media'), isTrue);
      expect(host.states.containsKey('w/media-ui'), isFalse);
      expect(host.states.containsKey('w/svc-main'), isTrue);
      expect(ws.selected!.projects.map((p) => p.id), ['svc']);
      expect(await ws.delete('w'), isTrue);
      expect(host.states, isEmpty);
      expect(host.files, isEmpty);
      expect(ws.workspaces, isEmpty);
    },
  );

  test('deleting a workspace keeps it when an agent will not stop', () async {
    await ws.create(name: 'w', path: '/a/svc');
    await ws.ensureStarted('w', 'svc-main');
    host.unstoppable.add('w/svc-main');
    var notified = 0;
    ws.addListener(() => notified++);

    expect(await ws.delete('w'), isFalse);
    expect(host.files.containsKey('w'), isTrue);
    expect(ws.workspaces.map((w) => w.id), ['w']);
    expect(host.states.containsKey('w/svc-main'), isTrue);
    expect(ws.notice, contains('could not be stopped'));
    expect(ws.notice, contains('w'));
    expect(notified, greaterThan(0));
  });

  test('removing a project keeps it when an agent will not stop', () async {
    await ws.create(name: 'w', path: '/a/svc');
    await ws.addProject('w', name: 'media', path: '/b/media');
    await ws.addTab('w', 'media', name: 'ui');
    host.unstoppable.add('w/media-ui');
    var notified = 0;
    ws.addListener(() => notified++);

    expect(await ws.removeProject('w', 'media'), isFalse);
    expect(ws.selected!.projects.map((p) => p.id), ['svc', 'media']);
    expect(host.states.containsKey('w/media-ui'), isTrue);
    expect(ws.notice, contains('could not be stopped'));
    expect(ws.notice, contains('media'));
    expect(notified, greaterThan(0));
  });

  test('load keeps the selection and reads states', () async {
    await ws.create(name: 'w', path: '/a/svc');
    await ws.ensureStarted('w', 'svc-main');
    final other = AgentWorkspaces(AgentCli(host.run));
    await other.load();
    expect(other.selectedId, 'w');
    expect(other.selectedTabId, 'svc-main');
    expect(other.stateOf('w', 'svc-main'), 'running');
    expect(other.stateOf('w', 'nope'), isNull);
  });

  test('the permission an agent was made with is stored and passed again on '
      'resume; the default is neither stored nor passed', () async {
    await ws.create(name: 'w', path: '/a/svc');
    await ws.addTab('w', 'svc', name: 'edit', permissionMode: 'acceptEdits');
    await ws.addTab('w', 'svc', name: 'ask', permissionMode: 'default');
    String startOf(String tab) => host.commands.lastWhere(
      (c) => c.contains(' start ') && c.contains("--tab '$tab'"),
    );
    expect(startOf('svc-edit'), contains("--permission-mode 'acceptEdits'"));
    expect(startOf('svc-ask'), isNot(contains('--permission-mode')));
    final tabs = (host.files['w']!['projects'] as List).single['tabs'] as List;
    final edit = tabs.firstWhere((t) => t['id'] == 'svc-edit') as Map;
    final ask = tabs.firstWhere((t) => t['id'] == 'svc-ask') as Map;
    expect(edit['permission'], 'acceptEdits');
    expect(ask.containsKey('permission'), isFalse);

    // Another device, later: resuming keeps the mode.
    host.states.clear();
    final other = AgentWorkspaces(AgentCli(host.run));
    await other.load();
    await other.ensureStarted('w', 'svc-edit');
    expect(
      startOf('svc-edit'),
      allOf(
        contains("--resume 'sess-"),
        contains("--permission-mode 'acceptEdits'"),
      ),
    );
    await other.ensureStarted('w', 'svc-ask');
    expect(startOf('svc-ask'), isNot(contains('--permission-mode')));
  });

  test(
    'two starts of one agent at the same moment are one start on the host',
    () async {
      host.startDelay = const Duration(milliseconds: 20);
      await ws.create(name: 'w', path: '/a/svc');
      final both = await Future.wait([
        ws.ensureStarted('w', 'svc-main'),
        ws.ensureStarted('w', 'svc-main'),
      ]);
      expect(both[0], both[1]);
      expect(
        host.commands.where(
          (c) => c.contains(' start ') && c.contains("--tab 'svc-main'"),
        ),
        hasLength(1),
      );
      // And the next one, later, is a start of its own (resume, a no-op there).
      await ws.ensureStarted('w', 'svc-main');
      expect(host.commands.where((c) => c.contains(' start ')), hasLength(2));
    },
  );

  test(
    'adding an agent while its start is slow does not start it twice',
    () async {
      host.startDelay = const Duration(milliseconds: 20);
      await ws.create(name: 'w', path: '/a/svc');
      // What the window does: the selection the add makes starts the agent too.
      ws.addListener(() {
        final sel = ws.selectedTab;
        if (sel != null && sel.tab.name == 'second') {
          unawaited(ws.ensureStarted('w', sel.tab.id));
        }
      });
      final tab = await ws.addTab('w', 'svc', name: 'second');
      expect(tab, isNotNull);
      expect(
        host.commands.where(
          (c) => c.contains(' start ') && c.contains("--tab 'svc-second'"),
        ),
        hasLength(1),
      );
    },
  );

  group('an agent with no name', () {
    test('is Agent N, the first free one in the workspace, and is marked to be '
        'renamed', () async {
      await ws.create(name: 'w', path: '/a/svc');
      await ws.addProject('w', name: 'media', path: '/b/media');
      final one = await ws.addTab('w', 'svc');
      final two = await ws.addTab('w', 'media', name: '  ');
      expect([one!.name, two!.name], ['Agent 1', 'Agent 2']);
      expect([one.autoName, two.autoName], [true, true]);
      expect(host.files['w'].toString(), contains('auto_name: true'));
      // A name a person gave is the name, never marked.
      final typed = await ws.addTab('w', 'svc', name: 'Agent 3');
      expect(typed!.autoName, isFalse);
      // 3 is taken by it: the next free one is 4.
      final next = await ws.addTab('w', 'svc');
      expect(next!.name, 'Agent 4');
    });

    test('takes a short title from its first prompt, once', () async {
      await ws.create(name: 'w', path: '/a/svc');
      final tab = (await ws.addTab('w', 'svc'))!;
      expect(
        await ws.nameFromPrompt(
          'w',
          tab.id,
          'Please add a rate limit to the login endpoint and run the tests',
        ),
        isTrue,
      );
      final named = ws.selected!.allTabs.firstWhere((t) => t.id == tab.id);
      expect(named.name, 'Please add a rate limit to');
      expect(named.autoName, isFalse);
      expect(host.files['w'].toString(), isNot(contains('auto_name')));
      // Never again.
      expect(
        await ws.nameFromPrompt('w', tab.id, 'Something else entirely'),
        isFalse,
      );
      expect(
        ws.selected!.allTabs.firstWhere((t) => t.id == tab.id).name,
        'Please add a rate limit to',
      );
    });

    test('a name a person typed is not touched by a prompt', () async {
      await ws.create(name: 'w', path: '/a/svc');
      final tab = (await ws.addTab('w', 'svc', name: 'backend'))!;
      expect(await ws.nameFromPrompt('w', tab.id, 'Fix the build'), isFalse);
      expect(
        ws.selected!.allTabs.firstWhere((t) => t.id == tab.id).name,
        'backend',
      );
      // Nor the "main" a new workspace comes with.
      expect(
        await ws.nameFromPrompt('w', 'svc-main', 'Fix the build'),
        isFalse,
      );
    });

    test(
      'a prompt with nothing to name it by leaves the name for the next',
      () async {
        await ws.create(name: 'w', path: '/a/svc');
        final tab = (await ws.addTab('w', 'svc'))!;
        expect(await ws.nameFromPrompt('w', tab.id, '   \n  '), isFalse);
        expect(
          ws.selected!.allTabs.firstWhere((t) => t.id == tab.id).autoName,
          isTrue,
        );
      },
    );
  });

  group('the title of a first prompt', () {
    test('is its first line, about six words, trimmed', () {
      expect(agentTitleFrom('fix the login bug'), 'Fix the login bug');
      expect(
        agentTitleFrom(
          '  add a rate limit to the login endpoint and test it  ',
        ),
        'Add a rate limit to the',
      );
      expect(
        agentTitleFrom('Refactor the database layer.'),
        'Refactor the database layer',
      );
    });

    test('takes the first line that says something, of several', () {
      expect(
        agentTitleFrom('\n\n  \nWrite the migration for orders\nthen run it'),
        'Write the migration for orders',
      );
    });

    test('is made without markdown, links or code fences', () {
      expect(
        agentTitleFrom(
          '## **Fix** the `auth` bug in [the docs](http://x.io/a)',
        ),
        'Fix the auth bug in the',
      );
      expect(
        agentTitleFrom('1. review https://example.com/x now'),
        'Review now',
      );
      expect(
        agentTitleFrom(
          '```dart\nvoid main() {}\n```\nwhy does this not compile',
        ),
        'Why does this not compile',
      );
      // Only code: the code names it.
      expect(
        agentTitleFrom('```\nselect * from orders\n```'),
        'Select from orders',
      );
    });

    test('is at most 48 characters, cut at a word', () {
      final t = agentTitleFrom(
        'Internationalization-and-localization-of-everything-in-the-codebase now',
      );
      expect(t.length, lessThanOrEqualTo(48));
      expect(agentTitleFrom('x' * 200).length, 48);
    });

    test('is empty when there is nothing to go by', () {
      expect(agentTitleFrom(''), '');
      expect(agentTitleFrom('   \n \t'), '');
      expect(agentTitleFrom('```\n```'), '');
      expect(agentTitleFrom('https://example.com'), '');
    });

    test('the next free Agent N skips what is taken, any case', () {
      expect(nextAgentName(const []), 'Agent 1');
      expect(nextAgentName(['main', 'agent 1', 'AGENT 2']), 'Agent 3');
      expect(nextAgentName(['Agent 2']), 'Agent 1');
    });
  });
  group('renaming an agent', () {
    test(
      'writes the name into the workspace file, as a person\'s own',
      () async {
        await ws.create(name: 'w', path: '/a/svc');
        final tab = (await ws.addTab('w', 'svc'))!;
        expect(host.files['w'].toString(), contains('auto_name: true'));
        expect(await ws.renameTab('w', tab.id, '  Billing work '), isTrue);
        final stored = host.files['w'].toString();
        expect(stored, contains('name: Billing work'));
        expect(stored, isNot(contains('auto_name')));
        // What another device reads from the host has the name.
        final other = AgentWorkspaces(AgentCli(host.run));
        await other.load();
        expect(
          other.selected!.allTabs.firstWhere((t) => t.id == tab.id).name,
          'Billing work',
        );
      },
    );

    test('a first prompt whose title cannot be written says so and throws '
        'nothing: nobody waits on it', () async {
      await ws.create(name: 'w', path: '/a/svc');
      final tab = (await ws.addTab('w', 'svc'))!;
      final closing = AgentWorkspaces(
        AgentCli(
          (command) async =>
              command.contains('ws put') ? '' : await host.run(command),
        ),
      );
      await closing.load();
      expect(
        await closing.nameFromPrompt('w', tab.id, 'Fix the build'),
        isFalse,
      );
    });

    test('a blank name, an unknown agent and an unknown workspace change '
        'nothing', () async {
      await ws.create(name: 'w', path: '/a/svc');
      final tab = (await ws.addTab('w', 'svc'))!;
      final before = host.files['w'].toString();
      expect(await ws.renameTab('w', tab.id, '   '), isFalse);
      expect(await ws.renameTab('w', 'nope', 'x'), isFalse);
      expect(await ws.renameTab('nope', tab.id, 'x'), isFalse);
      expect(host.files['w'].toString(), before);
    });

    test(
      'a name set by a person is never replaced by the first prompt',
      () async {
        await ws.create(name: 'w', path: '/a/svc');
        final tab = (await ws.addTab('w', 'svc'))!;
        await ws.renameTab('w', tab.id, 'Mine');
        expect(await ws.nameFromPrompt('w', tab.id, 'Fix the build'), isFalse);
        expect(
          ws.selected!.allTabs.firstWhere((t) => t.id == tab.id).name,
          'Mine',
        );
      },
    );

    test('Reset to automatic gives the title from the first prompt, or '
        'Agent N to be titled by it later', () async {
      await ws.create(name: 'w', path: '/a/svc');
      final tab = (await ws.addTab('w', 'svc'))!;
      await ws.renameTab('w', tab.id, 'Mine');
      expect(
        await ws.resetTabName('w', tab.id, firstPrompt: 'Fix the build'),
        isTrue,
      );
      var now = ws.selected!.allTabs.firstWhere((t) => t.id == tab.id);
      expect([now.name, now.autoName], ['Fix the build', false]);
      await ws.renameTab('w', tab.id, 'Mine');
      expect(await ws.resetTabName('w', tab.id), isTrue);
      now = ws.selected!.allTabs.firstWhere((t) => t.id == tab.id);
      expect([now.name, now.autoName], ['Agent 1', true]);
      expect(host.files['w'].toString(), contains('auto_name: true'));
      // The first prompt now names it, as for a new agent.
      expect(await ws.nameFromPrompt('w', tab.id, 'Fix the build'), isTrue);
    });
  });

  test(
    'a host path is absolute, home-relative or a Windows drive or share',
    () {
      for (final ok in [
        '/srv/a',
        '~',
        '~/a',
        r'C:\Users\a',
        'd:/work',
        r'\\srv\share\x',
      ]) {
        expect(isHostPath(ok), isTrue, reason: ok);
      }
      for (final no in ['a/b', r'a\b', '', 'C:', 'C:a']) {
        expect(isHostPath(no), isFalse, reason: no);
      }
      expect(folderName(r'C:\Users\me\dev\api'), 'api');
      expect(folderName('/srv/svc'), 'svc');
      expect(folderName('~'), 'home');
    },
  );

  group('two copies of one host, as the sidebar and the card are', () {
    late AgentWorkspaces other;
    setUp(() async {
      await ws.create(name: 'w', path: '/a/svc');
      other = AgentWorkspaces(AgentCli(host.run, device: 'mac'));
      await other.load();
    });

    test('a change of one is kept under the other\'s next write', () async {
      final theirs = await other.addProject('w', name: 'media', path: '/b/x');
      // The same name: the ids are told apart on what the host has now.
      final mine = await ws.addProject('w', name: 'media', path: '/c/x');
      expect(mine!.id, isNot(theirs!.id));
      expect(ws.selected!.projects, hasLength(3));
      expect(ws.notice, isNull);

      await other.create(name: 'late', path: '/a/late');
      final second = await ws.create(name: 'late', path: '/a/more');
      expect(second!.id, isNot(other.selectedId));
      expect(host.files, hasLength(3));
      expect(ws.notice, isNull);
    });

    test('a change to what the other removed is said, not dropped', () async {
      await other.removeTab('w', 'svc-main');
      expect(await ws.renameTab('w', 'svc-main', 'Mine'), isFalse);
      expect(ws.notice, contains('another device'));

      ws.notice = null;
      await other.removeProject('w', 'svc');
      expect(await ws.addTab('w', 'svc'), isNull);
      expect(ws.notice, contains('another device'));
      expect(ws.selected!.projects, isEmpty);
    });

    test('removing a project stops an agent the other added to it', () async {
      final added = await other.addTab('w', 'svc', name: 'late');
      expect(await ws.removeProject('w', 'svc'), isTrue);
      expect(host.states.keys, isNot(contains('w/${added!.id}')));
    });

    test('deleting a workspace stops an agent the other added to it', () async {
      final added = await other.addTab('w', 'svc', name: 'late');
      expect(await ws.delete('w'), isTrue);
      expect(host.states.keys, isNot(contains('w/${added!.id}')));
      expect(host.files, isEmpty);
    });

    test('an import is kept beside a change of the other\'s', () async {
      await other.addProject('w', name: 'media', path: '/b/media');
      final out = await ws.importSessions([
        ImportSession(sessionId: 's', cwd: '/a/svc', name: 'n'),
      ], wsId: 'w');
      expect(out.error, isNull);
      expect(out.imported, 1);
      expect(ws.selected!.projects, hasLength(2));
    });

    test('an import into a workspace the other deleted says so', () async {
      await other.delete('w');
      final out = await ws.importSessions([
        ImportSession(sessionId: 's', cwd: '/a/svc', name: 'n'),
      ], wsId: 'w');
      expect(out.error, contains('another device'));
      expect(host.files, isEmpty);
    });

    test('listeners hear of a removal only once it is stored', () async {
      // Told in between, the card would start the agent again.
      final told = <int>[];
      ws.addListener(() => told.add(ws.workspaces.single.allTabs.length));
      expect(await ws.removeTab('w', 'svc-main'), isTrue);
      expect(told, isNotEmpty);
      expect(told, everyElement(0));
    });
  });
}
