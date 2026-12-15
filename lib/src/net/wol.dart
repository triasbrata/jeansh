import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Wake-on-LAN (issue #521): a host's MAC address, the magic packet, and
/// sending it on this device's own network. Nothing here is sent unless the
/// user pressed Wake.

/// [input] as `aa:bb:cc:dd:ee:ff`, or null when it is not a MAC address: any
/// of `:`, `-`, `.` or a space between the pairs (or none), either case. The
/// all-zero and the all-ones addresses are no machine's.
String? normaliseMac(String input) {
  final hex = input.trim().replaceAll(RegExp(r'[:\-.\s]'), '').toLowerCase();
  if (!RegExp(r'^[0-9a-f]{12}$').hasMatch(hex)) return null;
  if (hex == '000000000000' || hex == 'ffffffffffff') return null;
  return [for (var i = 0; i < 12; i += 2) hex.substring(i, i + 2)].join(':');
}

/// Whether [mac] (normalised) can be a network card's: not multicast (the
/// low bit of the first byte), which a tunnel or a virtual link may carry.
bool isCardMac(String mac) {
  final first = int.tryParse(mac.substring(0, 2), radix: 16);
  return first != null && first & 1 == 0;
}

/// The magic packet: six 0xFF and the MAC sixteen times, 102 bytes.
Uint8List magicPacket(String mac) {
  final normal = normaliseMac(mac);
  if (normal == null) throw ArgumentError.value(mac, 'mac', 'not a MAC');
  final bytes = [for (final p in normal.split(':')) int.parse(p, radix: 16)];
  return Uint8List.fromList([
    for (var i = 0; i < 6; i++) 0xff,
    for (var i = 0; i < 15; i++) ...bytes, // MUTATION (never merged)
  ]);
}

/// Whether [a] is a private IPv4 address (10/8, 172.16/12, 192.168/16).
bool isPrivateIPv4(String a) {
  final p = a.split('.').map(int.tryParse).toList();
  if (p.length != 4 || p.any((x) => x == null || x < 0 || x > 255)) {
    return false;
  }
  return p[0] == 10 ||
      (p[0] == 172 && p[1]! >= 16 && p[1]! <= 31) ||
      (p[0] == 192 && p[1] == 168);
}

/// An IPv4 address of this device on a private network, and that network's
/// broadcast address when the system says it.
typedef LanAddress = ({String address, String? broadcast});

/// The addresses of this device's private networks, loopback and link-local
/// left out: where it is on a local network, if it is.
List<LanAddress> lanAddresses(Iterable<NetworkInterface> interfaces) => [
  for (final i in interfaces)
    for (final a in i.addresses)
      if (a.type == InternetAddressType.IPv4 && isPrivateIPv4(a.address))
        (address: a.address, broadcast: a.broadcast?.address),
];

/// Where a packet goes: the limited broadcast and each private network's own
/// broadcast, or its /24's where the system gave none.
List<String> broadcastTargets(List<LanAddress> lan) => {
  '255.255.255.255',
  for (final a in lan)
    a.broadcast ?? '${a.address.substring(0, a.address.lastIndexOf('.'))}.255',
}.toList();

const _wakeTargetDefine = String.fromEnvironment('JEANSH_WOL_TARGET');

/// `host:port` to send to instead of broadcasting, from
/// `--dart-define=JEANSH_WOL_TARGET=…`. Debug and profile builds only, never a
/// release, and nothing from a host or a user reaches it: it is how a test
/// has its own listener receive the packet.
({String host, int port})? wakeTargetOverride({
  String define = _wakeTargetDefine,
  bool release = kReleaseMode,
}) {
  if (release || define.isEmpty) return null;
  final i = define.lastIndexOf(':');
  final port = i < 0 ? null : int.tryParse(define.substring(i + 1));
  if (port == null) return null;
  return (host: define.substring(0, i), port: port);
}

/// What sending a magic packet needs of the world, for tests to stand in for.
typedef SendUdp = Future<void> Function(
  List<int> data,
  InternetAddress address,
  int port,
);

Future<void> _sendUdp(List<int> data, InternetAddress address, int port) async {
  final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  try {
    socket.broadcastEnabled = true;
    socket.send(data, address, port);
  } finally {
    socket.close();
  }
}

/// Sends [mac]'s magic packet to the broadcast addresses of this device's
/// network, ports 9 and 7, [repeats] times, and says how many datagrams it
/// sent. Throws [WakeNotOnLan] when this device has no private network. With
/// [override] (see [wakeTargetOverride]) the packet goes there alone.
Future<int> sendWake(
  String mac, {
  int repeats = 3,
  Iterable<NetworkInterface>? interfaces,
  SendUdp send = _sendUdp,
  ({String host, int port})? override,
  Duration gap = const Duration(milliseconds: 150),
}) async {
  final packet = magicPacket(mac);
  var sent = 0;
  if (override != null) {
    final target = (await InternetAddress.lookup(
      override.host,
      type: InternetAddressType.IPv4,
    )).first;
    for (var i = 0; i < repeats; i++) {
      await send(packet, target, override.port);
      sent++;
      if (i < repeats - 1) await Future<void>.delayed(gap);
    }
    return sent;
  }
  final lan = lanAddresses(
    interfaces ?? await NetworkInterface.list(type: InternetAddressType.IPv4),
  );
  if (lan.isEmpty) throw const WakeNotOnLan();
  final targets = broadcastTargets(lan);
  for (var i = 0; i < repeats; i++) {
    for (final t in targets) {
      for (final port in const [9, 7]) {
        await send(packet, InternetAddress(t), port);
        sent++;
      }
    }
    if (i < repeats - 1) await Future<void>.delayed(gap);
  }
  return sent;
}

/// This device is on no local network, so a broadcast would reach nothing.
class WakeNotOnLan implements Exception {
  const WakeNotOnLan();
  @override
  String toString() => 'Wake-on-LAN needs the same network as the host.';
}

/// Whether this device is on a local network now.
Future<bool> onLocalNetwork({Iterable<NetworkInterface>? interfaces}) async =>
    lanAddresses(
      interfaces ?? await NetworkInterface.list(type: InternetAddressType.IPv4),
    ).isNotEmpty;

/// Whether a failed connect's [error] (the words the connect sheet shows) is
/// one a sleeping machine gives: nothing answered, or no route. A refusal or a
/// wrong password says the machine is up, and waking it would change nothing.
bool isWakeableFailure(String? error) {
  if (error == null) return false;
  final e = error.toLowerCase();
  if (e.contains('refused') ||
      e.contains('authentication') ||
      e.contains('host key')) {
    return false;
  }
  return e.startsWith('timed out reaching the host') ||
      e.startsWith('cannot reach the host');
}

/// What the connect sheet and Home's menu need of Wake-on-LAN, for tests to
/// stand in for: are we on a local network, send the packet, and how long
/// and how often a woken host is retried.
class WakeHooks {
  const WakeHooks({
    this.onLan,
    this.send,
    this.window = const Duration(seconds: 90),
    this.pause = const Duration(seconds: 5),
    this.resendAfter = const Duration(seconds: 30),
  });

  final Future<bool> Function()? onLan;
  final Future<void> Function(String mac)? send;
  final Duration window;
  final Duration pause;
  final Duration resendAfter;

  Future<bool> isOnLan() => (onLan ?? () => _onLan())();
  Future<void> wake(String mac) => (send ?? _wake)(mac);

  static Future<bool> _onLan() async =>
      wakeTargetOverride() != null || await onLocalNetwork();
  static Future<void> _wake(String mac) async {
    await sendWake(mac, override: wakeTargetOverride());
  }
}

/// Wakes [host] from Home's menu: the packet, and what to tell the user.
/// Returns that sentence (and whether it went), nothing sent off a LAN.
Future<({bool sent, String message})> wakeNow(
  String name,
  String mac, {
  WakeHooks hooks = const WakeHooks(),
}) async {
  if (!await hooks.isOnLan() && wakeTargetOverride() == null) {
    return (
      sent: false,
      message: 'Wake-on-LAN needs the same network as $name.',
    );
  }
  try {
    await hooks.wake(mac);
  } on WakeNotOnLan catch (e) {
    return (sent: false, message: '$e');
  } catch (_) {
    return (sent: false, message: 'Could not send the wake packet.');
  }
  return (sent: true, message: 'Wake packet sent to $name.');
}
