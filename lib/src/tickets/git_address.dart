// A git address is read with patterns and never with `Uri.parse`: a
// FormatException carries its source, and the source may hold a password.
const _path = r'/([^/?#]+)/([^/?#]+?)/?$';
const _user = r'(?:[^/?#]*@)?';

final _forms = [
  // http and https, with or without www, and ssh
  '^https?://$_user(?:www\\.)?github\\.com(?::\\d+)?$_path',
  '^ssh://$_user'
      r'github\.com(?::\d+)?'
      '$_path',
  // ssh over the HTTPS port, which GitHub documents
  '^ssh://$_user'
      r'ssh\.github\.com:443'
      '$_path',
  // [user@]github.com:owner/repo
  r'^(?:[^/:@]+@)?github\.com:/?([^/?#]+)/([^/?#]+?)/?$',
].map((form) => RegExp(form, caseSensitive: false)).toList();

final _owner = RegExp(r'^[A-Za-z0-9_-]+$');
final _repo = RegExp(r'^[A-Za-z0-9._-]+$');

/// `owner/repo` of a git address on github.com, web or ssh, or null for any
/// other server and for what is no address. A user name or a password in it is
/// thrown away. The spelling is the address's own: compare it with `placeKey`.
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
