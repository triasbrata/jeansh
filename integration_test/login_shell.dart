/// Whether `ps -o tty=,comm=` lists a login shell: a shell with a terminal.
///
/// Any process ending in "sh" is not enough. The app runs commands on the
/// connection before it opens the shell (the install of `jeansh` and the
/// notification secret), and sshd runs each through the user's shell, with no
/// terminal: `??` on macOS, `?` on Linux. A check that took one of those for
/// the shell ended its wait before there was a shell at all (#1063).
bool hasLoginShell(String ps) => ps.split('\n').any((line) {
  final row = line.trim();
  final space = row.indexOf(' ');
  if (space < 0 || row.startsWith('?')) return false;
  final comm = row.substring(space).trim();
  return comm.endsWith('sh') && !comm.contains('sshd');
});
