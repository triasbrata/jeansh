// What the desktop e2e takes for the user's login shell on the sshd of the
// job (integration_test/login_shell.dart).

import 'package:flutter_test/flutter_test.dart';

import '../integration_test/login_shell.dart';

void main() {
  test(
    'an exec channel\'s shell, with no terminal, is not the login shell',
    () {
      // macOS, then Linux: what runs while the app prepares the connection.
      expect(
        hasLoginShell(
          '??       sshd-session: e2e@notty\n'
          '??       zsh\n'
          '??       sh\n',
        ),
        isFalse,
      );
      expect(hasLoginShell('?        sshd\n?        bash\n'), isFalse);
    },
  );

  test('a shell on a terminal is', () {
    expect(hasLoginShell('??       zsh\nttys001  -zsh\n'), isTrue);
    expect(hasLoginShell('?        sshd\npts/0    bash\n'), isTrue);
  });

  test('nothing else on a terminal is, nor no process at all', () {
    expect(hasLoginShell('ttys001  login\nttys001  sleep\n'), isFalse);
    expect(hasLoginShell('??       sshd-session: e2e@ttys001\n'), isFalse);
    expect(hasLoginShell(''), isFalse);
  });
}
