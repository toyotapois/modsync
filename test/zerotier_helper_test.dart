import 'package:flutter_test/flutter_test.dart';
import 'package:modsync/utils/zerotier_helper.dart';

void main() {
  group('ZeroTier download targets', () {
    test('detects Android Play Store target', () {
      final target = detectZeroTierDownloadTarget(
        isAndroid: true,
        isWindows: false,
      );
      expect(target.label, 'Android (Google Play)');
      expect(target.actionLabel, 'Open Google Play');
      expect(target.url, zeroTierAndroidUrl);
      expect(target.url, contains('com.zerotier.one'));
    });

    test('detects Windows official download target', () {
      final target = detectZeroTierDownloadTarget(
        isAndroid: false,
        isWindows: true,
      );
      expect(target.label, 'Windows (PC)');
      expect(target.actionLabel, 'Open Download Page');
      expect(target.url, zeroTierWindowsUrl);
      expect(target.url, 'https://www.zerotier.com/download/');
    });

    test('falls back to the general download page', () {
      final target = detectZeroTierDownloadTarget(
        isAndroid: false,
        isWindows: false,
      );
      expect(target.label, 'ZeroTier');
      expect(target.url, zeroTierDownloadUrl);
      expect(target.url, 'https://www.zerotier.com/download/');
    });
  });

  group('ZeroTier interface matching', () {
    test('matches common ZeroTier adapter names', () {
      expect(isZeroTierInterfaceName('ZeroTier One [abc]'), isTrue);
      expect(isZeroTierInterfaceName('ZeroTier'), isTrue);
      expect(isZeroTierInterfaceName('zt0'), isTrue);
      expect(isZeroTierInterfaceName('zt3'), isTrue);
      expect(isZeroTierInterfaceName('ZTABC'), isTrue);
    });

    test('does not match unrelated interfaces', () {
      expect(isZeroTierInterfaceName('eth0'), isFalse);
      expect(isZeroTierInterfaceName('Wi-Fi'), isFalse);
      expect(isZeroTierInterfaceName('Tailscale'), isFalse);
      expect(isZeroTierInterfaceName('wlan0'), isFalse);
    });
  });

  group('ZeroTier Network ID', () {
    test('accepts 16-character hex IDs', () {
      expect(isValidZeroTierNetworkId('0123456789abcdef'), isTrue);
      expect(isValidZeroTierNetworkId('ABCDEF0123456789'), isTrue);
      expect(isValidZeroTierNetworkId('aBcDeF0123456789'), isTrue);
    });

    test('rejects invalid IDs', () {
      expect(isValidZeroTierNetworkId(''), isFalse);
      expect(isValidZeroTierNetworkId('0123456789abcde'), isFalse);
      expect(isValidZeroTierNetworkId('0123456789abcdef0'), isFalse);
      expect(isValidZeroTierNetworkId('0123456789abcdeg'), isFalse);
      expect(isValidZeroTierNetworkId(' 0123456789abcdef'), isFalse);
      expect(isValidZeroTierNetworkId('8056c2e21c000001 '), isFalse);
    });
  });

  group('IPv4 validation', () {
    test('accepts valid IPv4 including private and CGNAT ranges', () {
      expect(isValidIpv4('10.147.20.5'), isTrue);
      expect(isValidIpv4('192.168.1.10'), isTrue);
      expect(isValidIpv4('172.16.0.1'), isTrue);
      expect(isValidIpv4('100.64.0.1'), isTrue);
      expect(isValidIpv4('8.8.8.8'), isTrue);
      expect(isValidIpv4('0.0.0.0'), isTrue);
      expect(isValidIpv4('255.255.255.255'), isTrue);
      expect(isValidIpv4(' 10.0.0.1 '), isTrue);
    });

    test('rejects invalid IPv4', () {
      expect(isValidIpv4(''), isFalse);
      expect(isValidIpv4('10.0.0'), isFalse);
      expect(isValidIpv4('10.0.0.256'), isFalse);
      expect(isValidIpv4('10.0.0.-1'), isFalse);
      expect(isValidIpv4('10.0.0.a'), isFalse);
      expect(isValidIpv4('10.0.0.1.2'), isFalse);
      expect(isValidIpv4('001.002.003.004'), isTrue);
      expect(isValidIpv4('1000.0.0.1'), isFalse);
      expect(isValidIpv4('host.example.com'), isFalse);
    });
  });

  group('buildLanAddress', () {
    test('builds host:port addresses', () {
      expect(buildLanAddress('10.147.20.5', 25565), '10.147.20.5:25565');
      expect(buildLanAddress(' 10.0.0.1 ', 1), '10.0.0.1:1');
      expect(buildLanAddress('example.com', 65535), 'example.com:65535');
    });

    test('brackets IPv6 hosts', () {
      expect(buildLanAddress('fd00::1', 25565), '[fd00::1]:25565');
    });

    test('rejects out-of-range ports and empty hosts', () {
      expect(() => buildLanAddress('10.0.0.1', 0), throwsArgumentError);
      expect(() => buildLanAddress('10.0.0.1', 65536), throwsArgumentError);
      expect(() => buildLanAddress('', 25565), throwsArgumentError);
      expect(() => buildLanAddress('   ', 25565), throwsArgumentError);
    });
  });

  group('LAN address helpers', () {
    test('extracts hosts and spots IPv4 ZeroTier-style addresses', () {
      expect(lanAddressHost('10.147.20.5:25565'), '10.147.20.5');
      expect(lanAddressHost('[fd00::1]:25565'), 'fd00::1');
      expect(lanAddressHost('bore.pub:34812'), 'bore.pub');
      expect(isZeroTierLanAddress('10.147.20.5:25565'), isTrue);
      expect(isZeroTierLanAddress('192.168.1.2:25565'), isTrue);
      expect(isZeroTierLanAddress('bore.pub:34812'), isFalse);
    });
  });

  group('ZeroTier note encoding', () {
    test('round-trips Network ID with and without a note', () {
      const id = '0123456789abcdef';
      final withIdOnly = encodeZeroTierNote(null, id);
      expect(withIdOnly, 'ZT:$id');
      final parsedOnly = parseZeroTierNote(withIdOnly);
      expect(parsedOnly.networkId, id);
      expect(parsedOnly.note, isNull);

      final withNote = encodeZeroTierNote('1.20.1 Fabric', id);
      final parsed = parseZeroTierNote(withNote);
      expect(parsed.networkId, id);
      expect(parsed.note, '1.20.1 Fabric');
    });

    test('ignores invalid Network IDs and preserves plain notes', () {
      expect(encodeZeroTierNote('plain', null), 'plain');
      expect(encodeZeroTierNote('plain', 'bad'), 'plain');
      expect(encodeZeroTierNote(null, null), isNull);
      final parsed = parseZeroTierNote('plain');
      expect(parsed.networkId, isNull);
      expect(parsed.note, 'plain');
    });

    test('stays within the note length limit', () {
      final encoded = encodeZeroTierNote('x' * 200, '0123456789abcdef');
      expect(encoded, isNotNull);
      expect(encoded!.length, lessThanOrEqualTo(80));
      final parsed = parseZeroTierNote(encoded);
      expect(parsed.networkId, '0123456789abcdef');
      expect(parsed.note, isNotNull);
    });
  });
}
