@TestOn('!windows')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/agent/command_check.dart';

/// The launcher's question to the host, asked of real shells here.
void main() {
  test('the first word, as a shell would cut it', () {
    for (final (line, word) in const [
      ('cd dev', 'cd'),
      ('  htop', 'htop'),
      ('ls;rm x', 'ls'),
      ('ls|wc -l', 'ls'),
      ('echo "a; b"', 'echo'),
      ('(cd x)', ''),
      ('', ''),
    ]) {
      expect(CommandCheck.firstWord(line), word, reason: line);
    }
  });

  test('no answer is told from a no', () {
    expect(CommandCheck.parse(''), isNull);
    expect(CommandCheck.parse('sh is not a command\n'), isNull);
    expect(CommandCheck.parse('jeansh-command:done\n'), isFalse);
    expect(
      CommandCheck.parse('motd jeansh-command:yes\njeansh-command:done\n'),
      isTrue,
    );
  });

  group('asked of a real shell', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('jc');
      for (final f in ['bin/my-prog', 'work/go.sh', 'tool.sh']) {
        File('${dir.path}/$f')
          ..createSync(recursive: true)
          ..writeAsStringSync('#!/bin/sh\ntouch "${dir.path}/ran"\n');
        Process.runSync('chmod', ['+x', '${dir.path}/$f']);
      }
      File('${dir.path}/work/notes').writeAsStringSync('text');
      // What only the user's own shell knows: an alias of its start files.
      File('${dir.path}/.bash_profile').writeAsStringSync(
        'echo hello; shopt -s expand_aliases\nalias my-alias=ls\n'
        'PATH="\$HOME/bin:\$PATH"\n',
      );
      File('${dir.path}/.zshrc')
          .writeAsStringSync('alias my-alias=ls\npath=("\$HOME/bin" \$path)\n');
    });

    tearDown(() => dir.deleteSync(recursive: true));

    Future<bool?> ask(String shell, String word, [String folder = '~']) async {
      final r = await Process.run(
        '/bin/sh',
        ['-c', CommandCheck.command(word, folder)],
        environment: {
          'HOME': dir.path,
          'SHELL': shell,
          'PATH': '/usr/bin:/bin',
        },
        includeParentEnvironment: false,
        workingDirectory: dir.path,
      );
      return CommandCheck.parse('${r.stdout}');
    }

    for (final shell in const ['/bin/sh', '/bin/bash', '/bin/zsh']) {
      final there = File(shell).existsSync();
      test(
        '$shell: builtins, keywords and programs, and no other word',
        () async {
          for (final word in ['cd', 'if', 'ls']) {
            expect(await ask(shell, word), isTrue, reason: word);
          }
          expect(await ask(shell, 'no-such-program'), isFalse);
          expect(await ask(shell, '-v'), isFalse);
        },
        skip: there ? null : 'no $shell here',
      );
    }

    for (final shell in const ['/bin/bash', '/bin/zsh']) {
      final there = File(shell).existsSync();
      test(
        '$shell: an alias and a PATH of its own start files count',
        () async {
          expect(await ask(shell, 'my-alias'), isTrue);
          expect(await ask(shell, 'my-prog'), isTrue);
        },
        skip: there ? null : 'no $shell here',
      );
    }

    test('a path is one that can be run from the terminal\'s folder', () async {
      final work = '${dir.path}/work';
      expect(await ask('/bin/sh', './go.sh', work), isTrue);
      expect(await ask('/bin/sh', './go.sh', '~/work'), isTrue);
      expect(await ask('/bin/sh', './go.sh'), isFalse);
      expect(await ask('/bin/sh', '~/tool.sh', work), isTrue);
      expect(await ask('/bin/sh', '$work/go.sh'), isTrue);
      expect(await ask('/bin/sh', './notes', work), isFalse);
      expect(await ask('/bin/sh', './', work), isFalse, reason: 'a folder');
    });

    test('the word is data: nothing in it runs', () async {
      for (final word in [
        r'$(touch${IFS}pwned)',
        '`touch pwned`',
        "x';touch pwned;'",
        'x";touch pwned;"',
        r'./$(touch${IFS}pwned)',
        'my-prog',
        './tool.sh',
      ]) {
        for (final shell in ['/bin/sh', '/bin/bash']) {
          await ask(shell, word);
        }
        expect(File('${dir.path}/pwned').existsSync(), isFalse, reason: word);
        expect(File('${dir.path}/ran').existsSync(), isFalse, reason: word);
      }
    });
  });
}
