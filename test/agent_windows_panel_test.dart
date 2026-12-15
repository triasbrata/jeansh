import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/agent_cli.dart';
import 'package:sshbox/src/agent/agent_git.dart';
import 'package:sshbox/src/files/local_file_browser.dart';

void main() {
  test('the git panel asks the agent on Windows and sh elsewhere', () async {
    final asked = <String>[];
    Future<String> run(String c) async {
      asked.add(c);
      return 'NOGIT\n';
    }

    final win = AgentGit(run, r'C:\proj', windows: true);
    await win.refresh();
    await win.diff('a.txt');
    expect(asked[0], AgentCommands.gitProbe(r'C:\proj'));
    expect(asked[1], AgentCommands.gitDiff(r'C:\proj', 'a.txt'));
    asked.clear();
    final posix = AgentGit(run, '/srv/p');
    await posix.refresh();
    await posix.diff('a.txt');
    expect(asked[0], gitProbeCommand('/srv/p'));
    expect(asked[1], gitDiffCommand('/srv/p', 'a.txt'));
    expect(asked.any((c) => c.contains('gitprobe')), isFalse);
  });

  test('this machine\'s files are named /C:/… and read as C:\\…', () async {
    expect(windowsNativePath('/C:/Users/me/a.txt'), r'C:\Users\me\a.txt');
    expect(windowsNativePath('/C:'), r'C:\');
    expect(windowsNativePath('/d:/x'), r'd:\x');
    expect(windowsNativePath('/home/me'), '/home/me');
    expect(windowsNativePath(r'C:\x'), r'C:\x');
    final b = windowsLocalBrowser(profile: r'C:\Users\me');
    expect(await b.resolveHome(), '/C:/Users/me');
    expect(
      await windowsLocalBrowser(profile: '/home/x').resolveHome(),
      '/home/x',
    );
  });
}
