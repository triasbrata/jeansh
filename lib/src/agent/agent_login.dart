import '../models/os_info.dart';

/// Whether [event], one of Claude's own stream events, says it is not signed
/// in. Read from the event's structure, never from what the model wrote: an
/// assistant message carrying `error: authentication_failed`, or a `result`
/// that is an error and whose `result` text or `api_error_status` says
/// "Not logged in" / 401.
bool eventIsNotLoggedIn(Map<String, dynamic> event) {
  switch (event['type']) {
    case 'assistant':
      return event['error'] == 'authentication_failed';
    case 'result':
      if (event['is_error'] != true) return false;
      if (event['api_error_status'] == 401) return true;
      final text = event['result'];
      return text is String && text.trimLeft().startsWith('Not logged in');
  }
  return false;
}

/// What a person does about it, by the host's OS.
enum LoginHost { mac, other }

LoginHost loginHostOf(OsInfo? os) {
  if (os == null) return LoginHost.other;
  return os.id == 'macos' || os.kernel == 'Darwin'
      ? LoginHost.mac
      : LoginHost.other;
}

/// A macOS host keeps Claude Code's sign-in in the login Keychain, which is
/// locked in an SSH session: unlocking it in the project's terminal, where the
/// person types the account password themselves. The app never sees it.
const macUnlockCommand =
    'security unlock-keychain ~/Library/Keychains/login.keychain-db';

/// Anywhere else, Claude signs in interactively in a terminal.
const signInCommand = 'claude';

/// What the card offers to type into the terminal for [host].
String loginCommandFor(LoginHost host) =>
    host == LoginHost.mac ? macUnlockCommand : signInCommand;

/// The one line about the other way on a Mac.
const macTokenNote =
    'Or run `claude setup-token` in the terminal for a long-lived token.';
