// A git address is read with patterns and never with `Uri.parse`: a
// FormatException carries its source, and the source may hold a password.
final _forms = [
  // https://[user[:password]@]github.com[:port]/owner/repo, and ssh://
  RegExp(
    r'^(?:https|ssh)://(?:[^/?#]*@)?github\.com(?::\d+)?/([^/?#]+)/([^/?#]+?)/?$',
    caseSensitive: false,
  ),
  // [user@]github.com:owner/repo
  RegExp(
    r'^(?:[^/:@]+@)?github\.com:/?([^/?#]+)/([^/?#]+?)/?$',
    caseSensitive: false,
  ),
];

final _owner = RegExp(r'^[A-Za-z0-9_-]+$');
final _repo = RegExp(r'^[A-Za-z0-9._-]+$');

/// `owner/repo` of a git address on github.com, https or ssh, or null for any
/// other server and for what is no address. A user name or a password in it is
/// thrown away.
String? githubRepository(String address) {
  final text = address.trim();
  for (final form in _forms) {
    final match = form.firstMatch(text);
    if (match == null) continue;
    final owner = match[1]!;
    var repo = match[2]!;
    if (repo.toLowerCase().endsWith('.git')) {
      repo = repo.substring(0, repo.length - 4);
    }
    if (!_owner.hasMatch(owner) || !_repo.hasMatch(repo)) return null;
    if (repo == '.' || repo == '..') return null;
    return '$owner/$repo';
  }
  return null;
}
