/// What a line such as `ssh dev@box -p 2222` says, as [parseSshTarget] reads
/// it. [user] and [port] are null where the line does not say.
typedef SshTarget = ({String? user, String host, int? port});

/// The target of a pasted `ssh` command, a `user@host:port`, or an
/// `ssh://` address. Null for a bare host name, which says nothing more than
/// itself, and for anything else.
SshTarget? parseSshTarget(String text) {
  var words = text.trim().split(RegExp(r'\s+'));
  if (words.isEmpty || words.first.isEmpty) return null;
  String? user;
  int? port;
  String? target;
  final command = words.first == 'ssh';
  if (command) {
    words = words.sublist(1);
    for (var i = 0; i < words.length; i++) {
      final word = words[i];
      if (word == '-p' || word == '-l') {
        if (i + 1 >= words.length) return null;
        final value = words[++i];
        if (word == '-p') port = int.tryParse(value);
        if (word == '-l') user = value;
      } else if (word.startsWith('-p') &&
          int.tryParse(word.substring(2)) != null) {
        port = int.parse(word.substring(2));
      } else if (!word.startsWith('-')) {
        // The first word that is no option is where to; what follows it is
        // the command to run there.
        target ??= word;
        if (port != null) break;
      }
    }
  } else if (words.length == 1) {
    target = words.first;
  }
  if (target == null) return null;
  if (target.startsWith('ssh://')) {
    target = target.substring(6).split('/').first;
  }
  final at = target.lastIndexOf('@');
  if (at >= 0) {
    user = target.substring(0, at);
    target = target.substring(at + 1);
  }
  // `[::1]:22`, or `host:22`. An address with more than one colon and no
  // brackets is IPv6 as it is.
  final bracket = RegExp(r'^\[([^\]]+)\](?::(\d+))?$').firstMatch(target);
  if (bracket != null) {
    target = bracket.group(1)!;
    port ??= int.tryParse(bracket.group(2) ?? '');
  } else if (':'.allMatches(target).length == 1) {
    final parts = target.split(':');
    final number = int.tryParse(parts[1]);
    if (number == null) return null;
    target = parts[0];
    port ??= number;
  }
  if (target.isEmpty || (user != null && user.isEmpty)) return null;
  if (port != null && (port < 1 || port > 65535)) return null;
  // Typed or pasted on its own, a name is just the host.
  if (!command && user == null && port == null && words.first == target) {
    return null;
  }
  return (user: user, host: target, port: port);
}
