/// The terminal a file browser is attached to, and what it may do to it.
///
/// Bundled rather than passed down as loose callbacks: a browser has both ways
/// into its shell or neither.
class TerminalLink {
  const TerminalLink({required this.typePath, required this.changeDirectory});

  /// Puts a path at the prompt, ready to be built into a command. Runs
  /// nothing.
  final void Function(String path) typePath;

  /// Sends the shell to a directory, if it is sitting at its prompt and not
  /// there already. Both are the terminal's to check: only it can ask the
  /// host.
  final void Function(String path) changeDirectory;
}
