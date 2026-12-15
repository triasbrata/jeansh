import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sshbox/src/models/host_profile.dart';
import 'package:sshbox/src/net/mac_discovery.dart';
import 'package:sshbox/src/net/wol.dart';

void main() {
  group('MAC addresses', () {
    test('any separator in, one spelling out, anything else refused', () {
      for (final s in [
        'AA:BB:CC:DD:EE:FF',
        'aa-bb-cc-dd-ee-ff',
        'aabb.ccdd.eeff',
        'aabbccddeeff',
        ' AA BB CC DD EE FF ',
      ]) {
        expect(normaliseMac(s), 'aa:bb:cc:dd:ee:ff', reason: s);
      }
      for (final s in [
        '',
        'aa:bb:cc:dd:ee',
        'aa:bb:cc:dd:ee:ff:00',
        'gg:bb:cc:dd:ee:ff',
        '00:00:00:00:00:00',
        'ff:ff:ff:ff:ff:ff',
        'not a mac',
      ]) {
        expect(normaliseMac(s), isNull, reason: s);
      }
    });

    test('a card has a unicast address, a tunnel may not', () {
      expect(isCardMac('ab:bb:cc:dd:ee:ff'), isFalse, reason: 'low bit set');
      expect(isCardMac('a8:bb:cc:dd:ee:ff'), isTrue);
      expect(isCardMac('00:1a:2b:3c:4d:5e'), isTrue);
    });

    test('the magic packet is six 0xFF and the MAC sixteen times', () {
      final p = magicPacket('01-23-45-67-89-AB');
      expect(p.length, 102);
      expect(p.sublist(0, 6), List.filled(6, 0xff));
      for (var i = 0; i < 16; i++) {
        expect(p.sublist(6 + i * 6, 12 + i * 6), [
          0x01,
          0x23,
          0x45,
          0x67,
          0x89,
          0xab,
        ]);
      }
      expect(() => magicPacket('nope'), throwsArgumentError);
    });
  });

  group('the network', () {
    test('private IPv4 addresses are told apart', () {
      for (final ok in [
        '10.0.0.1',
        '172.16.0.1',
        '172.31.255.1',
        '192.168.1.9',
      ]) {
        expect(isPrivateIPv4(ok), isTrue, reason: ok);
      }
      for (final no in [
        '8.8.8.8',
        '172.32.0.1',
        '172.15.0.1',
        '169.254.1.1',
        '127.0.0.1',
        '100.64.1.1',
        'fe80::1',
        '1.2.3',
        '',
      ]) {
        expect(isPrivateIPv4(no), isFalse, reason: no);
      }
    });

    test('targets are the limited broadcast and each private /24', () {
      expect(
        broadcastTargets([
          (address: '192.168.1.20', broadcast: null),
          (address: '10.0.5.7', broadcast: '10.0.7.255'),
        ]),
        ['255.255.255.255', '192.168.1.255', '10.0.7.255'],
      );
      expect(broadcastTargets([]), ['255.255.255.255']);
    });

    test('the debug override is host:port, never in a release', () {
      expect(wakeTargetOverride(define: '', release: false), isNull);
      expect(
        wakeTargetOverride(define: '127.0.0.1:40009', release: true),
        isNull,
      );
      final o = wakeTargetOverride(define: '10.0.2.2:40009', release: false)!;
      expect((o.host, o.port), ('10.0.2.2', 40009));
      expect(wakeTargetOverride(define: 'nonsense', release: false), isNull);
      expect(wakeTargetOverride(define: 'h:notaport', release: false), isNull);
    });
  });

  group('sending', () {
    final sent = <(List<int>, String, int)>[];
    Future<void> send(List<int> d, InternetAddress a, int port) async =>
        sent.add((d, a.address, port));
    setUp(sent.clear);

    test(
      'goes to each target on 9 and 7, repeated, and says how many',
      () async {
        // Interfaces are only read through their addresses; none is built here,
        // so the on-LAN case is given by the override-free path below.
        final n = await sendWake(
          'aa-bb-cc-dd-ee-f0',
          repeats: 2,
          interfaces: [
            _Iface('eth0', ['192.168.1.20']),
          ],
          send: send,
          gap: Duration.zero,
        );
        // 2 targets (limited + /24) x 2 ports x 2 repeats.
        expect(n, 8);
        expect(sent.length, 8);
        expect(
          {for (final s in sent) '${s.$2}:${s.$3}'},
          {
            '255.255.255.255:9',
            '255.255.255.255:7',
            '192.168.1.255:9',
            '192.168.1.255:7',
          },
        );
        expect(sent.every((s) => s.$1.length == 102), isTrue);
      },
    );

    test('off a local network nothing is sent', () async {
      await expectLater(
        sendWake(
          'aa-bb-cc-dd-ee-f0',
          interfaces: [
            _Iface('wwan0', ['100.64.3.3']),
          ],
          send: send,
        ),
        throwsA(isA<WakeNotOnLan>()),
      );
      expect(sent, isEmpty);
      expect(
        await onLocalNetwork(
          interfaces: [
            _Iface('lo', ['127.0.0.1']),
          ],
        ),
        isFalse,
      );
      expect(
        await onLocalNetwork(
          interfaces: [
            _Iface('e', ['10.1.1.1']),
          ],
        ),
        isTrue,
      );
      expect(const WakeNotOnLan().toString(), contains('same network'));
    });

    test('an override sends there alone, with no LAN needed', () async {
      final n = await sendWake(
        'aa-bb-cc-dd-ee-f0',
        repeats: 2,
        override: (host: '127.0.0.1', port: 40009),
        interfaces: [
          _Iface('wwan0', ['100.64.3.3']),
        ],
        send: send,
        gap: Duration.zero,
      );
      expect(n, 2);
      expect(sent.map((s) => '${s.$2}:${s.$3}'), [
        '127.0.0.1:40009',
        '127.0.0.1:40009',
      ]);
    });

    test(
      'a failure a sleeping machine gives, and not one an awake one does',
      () {
        expect(isWakeableFailure('Timed out reaching the host.'), isTrue);
        expect(
          isWakeableFailure('Cannot reach the host: Network is unreachable'),
          isTrue,
        );
        expect(
          isWakeableFailure('Cannot reach the host: Connection refused'),
          isFalse,
        );
        expect(
          isWakeableFailure(
            'Authentication rejected. Check the username and credentials.',
          ),
          isFalse,
        );
        expect(isWakeableFailure('The host key has changed'), isFalse);
        expect(isWakeableFailure(null), isFalse);
      },
    );

    test(
      'Home\'s Wake says what it did, and sends nothing off a LAN',
      () async {
        final mine = <String>[];
        final ok = await wakeNow(
          'box',
          'aa:bb:cc:dd:ee:f0',
          hooks: WakeHooks(
            onLan: () async => true,
            send: (m) async => mine.add(m),
          ),
        );
        expect((ok.sent, ok.message), (true, 'Wake packet sent to box.'));
        expect(mine, ['aa:bb:cc:dd:ee:f0']);
        final off = await wakeNow(
          'box',
          'aa:bb:cc:dd:ee:f0',
          hooks: WakeHooks(
            onLan: () async => false,
            send: (m) async => mine.add(m),
          ),
        );
        expect(off.sent, isFalse);
        expect(off.message, 'Wake-on-LAN needs the same network as box.');
        expect(mine, hasLength(1));
        final broken = await wakeNow(
          'box',
          'aa:bb:cc:dd:ee:f0',
          hooks: WakeHooks(
            onLan: () async => true,
            send: (m) async => throw const WakeNotOnLan(),
          ),
        );
        expect(broken.message, contains('same network'));
        final other = await wakeNow(
          'box',
          'aa:bb:cc:dd:ee:f0',
          hooks: WakeHooks(
            onLan: () async => true,
            send: (m) async => throw 'x',
          ),
        );
        expect(other.message, 'Could not send the wake packet.');
      },
    );
  });

  group('the host profile', () {
    test(
      'a host with no Wake-on-LAN saves nothing new and loads as before',
      () {
        const h = HostProfile(id: 'a', label: 'a', host: 'h', username: 'u');
        final j = h.toJson();
        expect(j.keys.any((k) => k.startsWith('wol')), isFalse);
        final back = HostProfile.fromJson(j);
        expect(
          (back.wol, back.wolAuto, back.wolMac, back.wolFound),
          (false, true, '', ''),
        );
        expect(back.canWake, isFalse);
      },
    );

    test(
      'a MAC, the source and the date round-trip, and Wake needs the MAC',
      () {
        const h = HostProfile(
          id: 'a',
          label: 'a',
          host: 'h',
          username: 'u',
          wol: true,
          wolAuto: false,
          wolMac: 'aa:bb:cc:dd:ee:f0',
          wolFound: '2026-12-15',
        );
        final back = HostProfile.fromJson(h.toJson());
        expect(
          (back.wol, back.wolAuto, back.wolMac, back.wolFound),
          (true, false, 'aa:bb:cc:dd:ee:f0', '2026-12-15'),
        );
        expect(back.canWake, isTrue);
        expect(h.copyWith(wolMac: '').canWake, isFalse);
        expect(h.copyWith(wol: false).canWake, isFalse);
        // A duplicate takes the lot.
        expect(h.copyWith(id: 'b').wolMac, 'aa:bb:cc:dd:ee:f0');
      },
    );
  });

  group('discovery from the host', () {
    String linux({String conn = '10.0.0.5', String dev = 'eth0'}) =>
        '''
@@conn 10.0.0.99 51234 $conn 22
@@uname
Linux
@@addr
1: lo    inet 127.0.0.1/8 scope host lo\\       valid_lft forever preferred_lft forever
2: eth0    inet 10.0.0.5/24 brd 10.0.0.255 scope global eth0\\       valid_lft forever
3: tailscale0    inet 100.101.1.2/32 scope global tailscale0\\       valid_lft forever
@@link
1: lo: <LOOPBACK,UP,LOWER_UP> mtu 65536 qdisc noqueue state UNKNOWN mode DEFAULT group default qlen 1000\\    link/loopback 00:00:00:00:00:00 brd 00:00:00:00:00:00
2: eth0: <BROADCAST,MULTICAST,UP,LOWER_UP> mtu 1500 qdisc fq_codel state UP mode DEFAULT group default qlen 1000\\    link/ether 52:54:00:12:34:56 brd ff:ff:ff:ff:ff:ff
3: tailscale0: <POINTOPOINT,MULTICAST,NOARP,UP,LOWER_UP> mtu 1280 qdisc pfifo_fast state UNKNOWN mode DEFAULT group default qlen 500\\    link/none
@@route
default via 10.0.0.1 dev $dev proto dhcp src 10.0.0.5 metric 100
@@end
''';

    test('Linux: the card that owns the address the client reached', () {
      expect(parseHostMac(linux()), '52:54:00:12:34:56');
    });

    test('Linux: reached over a tunnel, the default route\'s card', () {
      expect(parseHostMac(linux(conn: '100.101.1.2')), '52:54:00:12:34:56');
    });

    test('Linux: no card MAC anywhere is no answer', () {
      expect(
        parseHostMac(
          linux(dev: 'tailscale0').replaceAll('10.0.0.5 22', '100.101.1.2 22'),
        ),
        isNull,
      );
      expect(parseHostMac(''), isNull);
      expect(parseHostMac('@@conn\n@@end\n'), isNull);
    });

    test('macOS: the interface block that holds the address', () {
      const out = '''
@@conn 192.168.1.50 60000 192.168.1.20 22
@@uname
Darwin
@@addr
lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384
\tinet 127.0.0.1 netmask 0xff000000
en0: flags=8863<UP,BROADCAST,SMART,RUNNING,SIMPLEX,MULTICAST> mtu 1500
\tether a4:83:e7:11:22:33
\tinet 192.168.1.20 netmask 0xffffff00 broadcast 192.168.1.255
utun3: flags=8051<UP,POINTOPOINT,RUNNING,MULTICAST> mtu 1380
\tinet 100.64.0.9 --> 100.64.0.9 netmask 0xffffffff
@@link
@@route
   route to: default
destination: default
    gateway: 192.168.1.1
  interface: en0
@@end
''';
      expect(parseHostMac(out), 'a4:83:e7:11:22:33');
      // Over the tunnel: the default route's interface.
      expect(
        parseHostMac(out.replaceFirst('192.168.1.20 22', '100.64.0.9 22')),
        'a4:83:e7:11:22:33',
      );
    });

    test('Windows: the first adapter that is connected', () {
      const out = '''
"Connection Name","Network Adapter","Physical Address","Transport Name"
"Wi-Fi","Intel(R) Wi-Fi 6","N/A","Media disconnected"
"Ethernet","Intel(R) I219-V","A8-A1-59-12-34-56","\\Device\\Tcpip_{1234}"
"Ethernet 2","VirtualBox","0A-00-27-00-00-0C","\\Device\\Tcpip_{5678}"
''';
      expect(parseWindowsMac(out), 'a8:a1:59:12:34:56');
      expect(parseWindowsMac('"x","y","N/A","Media disconnected"\n'), isNull);
      expect(parseWindowsMac("'sh' is not recognized"), isNull);
    });
  });

  group('the neighbour table', () {
    test('every OS\'s spelling, by the address as a whole word', () {
      expect(
        parseNeighbour(
          '? (192.168.1.5) at aa:bb:cc:dd:ee:f0 on en0 ifscope [ethernet]\n'
              '? (192.168.1.50) at 11:22:33:44:55:66 on en0 ifscope [ethernet]\n',
          '192.168.1.5',
        ),
        'aa:bb:cc:dd:ee:f0',
      );
      expect(
        parseNeighbour(
          '192.168.1.5 dev eth0 lladdr a8:bb:cc:dd:ee:f0 REACHABLE\n',
          '192.168.1.5',
        ),
        'a8:bb:cc:dd:ee:f0',
      );
      expect(
        parseNeighbour(
          '  192.168.1.5           a8-bb-cc-dd-ee-f0     dynamic\n',
          '192.168.1.5',
        ),
        'a8:bb:cc:dd:ee:f0',
      );
      expect(
        parseNeighbour(
          '? (192.168.1.5) at (incomplete) on en0\n',
          '192.168.1.5',
        ),
        isNull,
      );
      expect(
        parseNeighbour(
          '192.168.1.50 dev eth0 lladdr a8:bb:cc:dd:ee:f0\n',
          '192.168.1.5',
        ),
        isNull,
      );
      expect(parseNeighbour('', '192.168.1.5'), isNull);
    });

    test(
      'is asked only for a private address, by the tools of the machine',
      () async {
        final asked = <String>[];
        Future<String> run(String exe, List<String> args) async {
          asked.add('$exe ${args.join(' ')}');
          if (exe == 'ip') throw const ProcessException('ip', []);
          return '? (192.168.1.5) at a8:bb:cc:dd:ee:f0 on en0\n';
        }

        expect(
          await neighbourMac('192.168.1.5', run: run),
          'a8:bb:cc:dd:ee:f0',
        );
        expect(asked.first, startsWith('ip'));
        asked.clear();
        expect(await neighbourMac('8.8.8.8', run: run), isNull);
        expect(asked, isEmpty, reason: 'a public address is not on this LAN');
        // A name that resolves to a private address.
        expect(
          await neighbourMac(
            'box.lan',
            run: run,
            lookup: (_) async => [InternetAddress('192.168.1.5')],
          ),
          'a8:bb:cc:dd:ee:f0',
        );
        expect(
          await neighbourMac(
            'box.lan',
            run: run,
            lookup: (_) async => throw const SocketException('no'),
          ),
          isNull,
        );
        expect(
          await neighbourMac(
            'box.lan',
            run: run,
            lookup: (_) async => [InternetAddress('8.8.8.8')],
          ),
          isNull,
        );
      },
    );
  });
}

class _Addr implements InterfaceAddress {
  _Addr(this.address);
  @override
  final String address;
  @override
  InternetAddressType get type => address.contains(':')
      ? InternetAddressType.IPv6
      : InternetAddressType.IPv4;
  @override
  InternetAddress? get broadcast => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Iface implements NetworkInterface {
  _Iface(this.name, List<String> ips)
    : addresses = [for (final i in ips) _Addr(i)];
  @override
  final String name;
  @override
  final List<InterfaceAddress> addresses;
  @override
  int get index => 0;
}
