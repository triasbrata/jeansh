import 'dart:io';

import 'wol.dart';

/// Finding a host's MAC address (issue #521): from the host itself after a
/// connect, and failing that from this device's neighbour table.

/// The sh script the host runs: its own address as the client reached it,
/// then its addresses, links and default route, as `ip` or `ifconfig` and
/// `route` print them, under markers. Nothing is changed.
const macDiscoveryScript = r'''
echo "@@conn $SSH_CONNECTION"
echo "@@uname"; uname -s 2>/dev/null
echo "@@addr"; ip -o -4 addr show 2>/dev/null || ifconfig -a 2>/dev/null
echo "@@link"; ip -o link show 2>/dev/null
echo "@@route"; ip route show default 2>/dev/null || route -n get default 2>/dev/null
echo "@@end"
''';

/// What Windows prints for `getmac /v /fo csv`.
const windowsMacCommand = 'getmac /v /fo csv';

String _section(String out, String name) {
  final m = RegExp(
    '^@@$name\\b.*?\\n(.*?)(?=^@@|\\z)',
    multiLine: true,
    dotAll: true,
  ).firstMatch(out);
  return m?.group(1) ?? '';
}

final _macRe = RegExp(r'\b([0-9A-Fa-f]{2}(?:[:\-][0-9A-Fa-f]{2}){5})\b');

/// The MAC of the card the connection reached the host on, from the output of
/// [macDiscoveryScript]: the interface that owns the address the client
/// connected to, or when that one has no card's MAC (a tunnel's) the default
/// route's. Null when neither says.
String? parseHostMac(String out) {
  final conn = RegExp(
    r'^@@conn\s+\S+\s+\S+\s+(\S+)',
    multiLine: true,
  ).firstMatch(out)?.group(1);
  final addr = _section(out, 'addr');
  final link = _section(out, 'link');
  final route = _section(out, 'route');

  // Interface name -> its card MAC, from `ip -o link` or ifconfig blocks.
  final macs = <String, String>{};
  for (final m in RegExp(
    r'^\d+:\s+([^\s:@]+)[^\n]*?link/ether\s+(\S+)',
    multiLine: true,
  ).allMatches(link)) {
    final mac = normaliseMac(m.group(2)!);
    if (mac != null) macs[m.group(1)!] = mac;
  }
  // ifconfig: "en0: flags=…" blocks, an `ether aa:bb:…` line each, and the
  // inet lines that say which interface owns an address.
  final owners = <String, String>{};
  String? current;
  for (final line in addr.split('\n')) {
    final head = RegExp(r'^([A-Za-z0-9_.-]+):\s+flags=').firstMatch(line);
    if (head != null) {
      current = head.group(1);
      continue;
    }
    final inet = RegExp(r'^\s+inet\s+(\d+\.\d+\.\d+\.\d+)\b').firstMatch(line);
    if (inet != null && current != null) owners[inet.group(1)!] = current;
    final ether = RegExp(r'^\s+ether\s+(\S+)').firstMatch(line);
    if (ether != null && current != null) {
      final mac = normaliseMac(ether.group(1)!);
      if (mac != null) macs[current] = mac;
    }
    // `ip -o -4 addr`: "2: eth0    inet 10.0.0.5/24 brd …"
    final ipo = RegExp(r'^\d+:\s+(\S+)\s+inet\s+(\d+\.\d+\.\d+\.\d+)/')
        .firstMatch(line);
    if (ipo != null) owners[ipo.group(2)!] = ipo.group(1)!;
  }
  final viaAddress = conn == null ? null : owners[conn];
  final fromAddress = viaAddress == null ? null : macs[viaAddress];
  if (fromAddress != null && isCardMac(fromAddress)) return fromAddress;

  final dev =
      RegExp(r'\bdev\s+(\S+)').firstMatch(route)?.group(1) ??
      RegExp(r'interface:\s*(\S+)').firstMatch(route)?.group(1);
  final viaRoute = dev == null ? null : macs[dev];
  return viaRoute != null && isCardMac(viaRoute) ? viaRoute : null;
}

/// The first connected adapter's MAC from `getmac /v /fo csv`, a Windows
/// host's, where adapters have no IP on the line: the first one with a
/// transport (a disconnected one says "Media disconnected").
String? parseWindowsMac(String out) {
  for (final line in out.split('\n')) {
    if (line.toLowerCase().contains('disconnected') ||
        line.toLowerCase().contains('hardware not present')) {
      continue;
    }
    final m = _macRe.firstMatch(line);
    final mac = m == null ? null : normaliseMac(m.group(1)!);
    if (mac != null && isCardMac(mac)) return mac;
  }
  return null;
}

/// [ip]'s MAC in a neighbour table as `arp -an` (macOS, Linux), `ip neigh`
/// or Windows' `arp -a` prints it: the line naming [ip] as a whole word, its
/// first MAC. An incomplete entry has none.
String? parseNeighbour(String out, String ip) {
  final word = RegExp('(^|[^0-9.])${RegExp.escape(ip)}(?![0-9.])');
  for (final line in out.split('\n')) {
    if (!word.hasMatch(line) || line.contains('incomplete')) continue;
    final m = _macRe.firstMatch(line);
    final mac = m == null ? null : normaliseMac(m.group(1)!);
    if (mac != null && isCardMac(mac)) return mac;
  }
  return null;
}

/// Asks this device's neighbour table for [address]'s MAC, when the address
/// is a private IPv4 (or a name that resolves to one): the fallback when the
/// host would not say. Null when there is no entry.
Future<String?> neighbourMac(
  String address, {
  Future<String> Function(String exe, List<String> args)? run,
  Future<List<InternetAddress>> Function(String host)? lookup,
}) async {
  var ip = address;
  if (!RegExp(r'^\d+\.\d+\.\d+\.\d+$').hasMatch(ip)) {
    try {
      final found = await (lookup ?? _lookup)(address);
      ip = found.firstWhere((a) => isPrivateIPv4(a.address)).address;
    } catch (_) {
      return null;
    }
  }
  if (!isPrivateIPv4(ip)) return null;
  final ask = run ?? _run;
  for (final cmd
      in Platform.isWindows
          ? const [
              ('arp', <String>['-a']),
            ]
          : const [
              ('ip', <String>['neigh', 'show']),
              ('arp', <String>['-an']),
            ]) {
    try {
      final mac = parseNeighbour(await ask(cmd.$1, cmd.$2), ip);
      if (mac != null) return mac;
    } catch (_) {
      // No such tool here: the next.
    }
  }
  return null;
}

Future<List<InternetAddress>> _lookup(String host) =>
    InternetAddress.lookup(host, type: InternetAddressType.IPv4);

Future<String> _run(String exe, List<String> args) async {
  final r = await Process.run(exe, args);
  return '${r.stdout}';
}
