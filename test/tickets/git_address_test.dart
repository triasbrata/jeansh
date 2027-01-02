import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/tickets/git_address.dart';

void main() {
  test('https and ssh forms of github.com give owner/repo', () {
    for (final address in [
      'https://github.com/acme/web',
      'https://github.com/acme/web.git',
      'https://github.com/acme/web/',
      'HTTPS://GitHub.com/acme/web.GIT',
      'https://github.com:443/acme/web.git',
      'git@github.com:acme/web.git',
      'git@github.com:acme/web',
      'github.com:acme/web.git',
      'ssh://git@github.com/acme/web.git',
      'ssh://git@github.com:22/acme/web',
      '  git@github.com:acme/web.git\n',
      'ssh://git@ssh.github.com:443/acme/web.git',
      'http://github.com/acme/web',
      'https://www.github.com/acme/web.git',
      'http://robin:s3cret@www.github.com/acme/web',
    ]) {
      expect(githubRepository(address), 'acme/web', reason: address);
    }
    expect(githubRepository('git@github.com:a-b_c/d.e_f-g'), 'a-b_c/d.e_f-g');
  });

  test('a user name and a password are thrown away', () {
    for (final address in [
      'https://robin@github.com/acme/web.git',
      'https://robin:s3cret@github.com/acme/web.git',
      'https://x-access-token:ghu_s3cret@github.com/acme/web',
      'https://robin:p@ss:w%20rd@github.com/acme/web',
      'ssh://robin:s3cret@github.com/acme/web',
    ]) {
      expect(githubRepository(address), 'acme/web', reason: address);
    }
  });

  test('another server, and what is no address, give nothing', () {
    for (final address in [
      '',
      'acme/web',
      'https://gitlab.com/acme/web',
      'git@gitlab.com:acme/web.git',
      'https://github.com.evil.example/acme/web',
      'https://notgithub.com/acme/web',
      'https://github.com@evil.example/acme/web',
      'https://evil.example/github.com/acme/web',
      'https://evil.example?@github.com/acme/web',
      'git@evil.example:github.com/acme/web',
      'https://ssh.github.com/acme/web',
      'ssh://git@ssh.github.com/acme/web',
      'ssh://git@ssh.github.com:22/acme/web',
      'git@ssh.github.com:acme/web',
      'ssh://git@www.github.com/acme/web',
      'https://www.github.com.evil.example/acme/web',
      'https://wwwxgithub.com/acme/web',
      'git://github.com/acme/web',
      'https://github.com/acme',
      'https://github.com/acme/web/issues',
      'https://github.com/acme/..',
      'https://github.com/ac me/web',
      'https://robin:s3cret@github.com/acme/w%eb',
      '/home/me/github.com/acme/web',
    ]) {
      expect(githubRepository(address), isNull, reason: address);
    }
  });
}
