import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/ui/ssh_target.dart';

void main() {
  test('takes an ssh command or an address apart', () {
    for (final (text, user, host, port) in [
      ('ssh dev@10.0.0.12 -p 22', 'dev', '10.0.0.12', 22),
      ('ssh -p 2222 dev@box', 'dev', 'box', 2222),
      ('ssh -p2222 -l dev box uptime', 'dev', 'box', 2222),
      ('  dev@box:2200 ', 'dev', 'box', 2200),
      ('box:2200', null, 'box', 2200),
      ('[fe80::1]:2200', null, 'fe80::1', 2200),
      ('ssh://dev@box:2200/srv', 'dev', 'box', 2200),
      ('dev@box', 'dev', 'box', null),
      ('ssh box', null, 'box', null),
    ]) {
      expect(parseSshTarget(text), (
        user: user,
        host: host,
        port: port,
      ), reason: text);
    }
  });

  test('leaves a bare host, and what is not one, as it is', () {
    for (final text in [
      '',
      'box',
      '10.0.0.12',
      'fe80::1',
      'box:0',
      'box:70000',
      'ssh',
      'ssh -p 22',
      'dev@',
      'two words',
    ]) {
      expect(parseSshTarget(text), isNull, reason: text);
    }
  });
}
