import 'package:flutter_test/flutter_test.dart';
import 'package:modsync/utils/tailscale_helper.dart';

void main() {
  group('Tailscale download targets', () {
    test('Android targets Google Play', () {
      final target = detectTailscaleDownloadTarget(
        isAndroid: true,
        isWindows: false,
      );
      expect(target.label, 'Android (Google Play)');
      expect(target.actionLabel, 'Open Google Play');
      expect(target.url, tailscaleAndroidUrl);
      expect(
        target.url,
        'https://play.google.com/store/apps/details?id=com.tailscale.ipn',
      );
    });

    test('Windows targets the official Windows download page', () {
      final target = detectTailscaleDownloadTarget(
        isAndroid: false,
        isWindows: true,
      );
      expect(target.label, 'Windows (PC)');
      expect(target.actionLabel, 'Open Download Page');
      expect(target.url, tailscaleWindowsUrl);
      expect(target.url, 'https://tailscale.com/download/windows');
    });

    test('other platforms use the general download page', () {
      final target = detectTailscaleDownloadTarget(
        isAndroid: false,
        isWindows: false,
      );
      expect(target.label, 'Tailscale');
      expect(target.actionLabel, 'Open Download Page');
      expect(target.url, tailscaleDownloadUrl);
      expect(target.url, 'https://tailscale.com/download');
    });

    test('detectTailscaleDownloadTarget matches the current host platform', () {
      final target = detectTailscaleDownloadTarget();
      expect(
        target.url,
        anyOf(tailscaleAndroidUrl, tailscaleWindowsUrl, tailscaleDownloadUrl),
      );
    });
  });

  group('isTailscaleIp', () {
    test('accepts the 100.64.0.0/10 CGNAT Tailscale range boundaries', () {
      expect(isTailscaleIp('100.64.0.0'), isTrue);
      expect(isTailscaleIp('100.64.0.1'), isTrue);
      expect(isTailscaleIp('100.100.100.100'), isTrue);
      expect(isTailscaleIp('100.127.255.254'), isTrue);
      expect(isTailscaleIp('100.127.255.255'), isTrue);
      expect(isTailscaleIp('  100.101.102.103  '), isTrue);
    });

    test('rejects addresses outside the Tailscale CGNAT range', () {
      expect(isTailscaleIp('100.63.255.255'), isFalse);
      expect(isTailscaleIp('100.128.0.0'), isFalse);
      expect(isTailscaleIp('192.168.1.10'), isFalse);
      expect(isTailscaleIp('10.0.0.1'), isFalse);
      expect(isTailscaleIp('172.16.0.1'), isFalse);
      expect(isTailscaleIp('100.64.0.256'), isFalse);
      expect(isTailscaleIp('100.64.1'), isFalse);
      expect(isTailscaleIp('100.64.1.2.3'), isFalse);
      expect(isTailscaleIp('100.64.1.-1'), isFalse);
      expect(isTailscaleIp('100.64.1.x'), isFalse);
      expect(isTailscaleIp(''), isFalse);
      expect(isTailscaleIp('fd7a:115c:a1e0::1'), isFalse);
    });
  });

  group('buildLanAddress', () {
    test('formats host:port and trims whitespace', () {
      expect(
        buildLanAddress('100.101.102.103', 54321),
        '100.101.102.103:54321',
      );
      expect(
        buildLanAddress('  play.example.net  ', 25565),
        'play.example.net:25565',
      );
      expect(buildLanAddress('100.64.0.0', 1), '100.64.0.0:1');
      expect(
        buildLanAddress('100.127.255.255', 65535),
        '100.127.255.255:65535',
      );
    });

    test('brackets IPv6 hosts', () {
      expect(
        buildLanAddress('fd7a:115c:a1e0::1', 25565),
        '[fd7a:115c:a1e0::1]:25565',
      );
      expect(buildLanAddress('[fd7a::1]', 25565), '[fd7a::1]:25565');
    });

    test('rejects invalid ports and empty hosts', () {
      expect(() => buildLanAddress('100.64.0.1', 0), throwsArgumentError);
      expect(() => buildLanAddress('100.64.0.1', -1), throwsArgumentError);
      expect(() => buildLanAddress('100.64.0.1', 65536), throwsArgumentError);
      expect(() => buildLanAddress('   ', 25565), throwsArgumentError);
    });
  });

  group('Tailscale LAN address helpers', () {
    test('detects Tailscale host inside host:port addresses', () {
      expect(isTailscaleLanAddress('100.101.102.103:25565'), isTrue);
      expect(isTailscaleLanAddress(' 100.64.0.0:54321 '), isTrue);
      expect(isTailscaleLanAddress('bore.pub:34812'), isFalse);
      expect(isTailscaleLanAddress('192.168.1.5:25565'), isFalse);
      expect(isTailscaleLanAddress(''), isFalse);
    });

    test('extracts hosts from IPv4, hostname and IPv6 addresses', () {
      expect(lanAddressHost('100.64.0.1:25565'), '100.64.0.1');
      expect(lanAddressHost('play.example.net:25565'), 'play.example.net');
      expect(lanAddressHost('[fd7a::1]:25565'), 'fd7a::1');
      expect(lanAddressHost('  '), isNull);
    });

    test('detectLocalTailscaleIp returns null or a 100.64/10 IPv4', () async {
      final ip = await detectLocalTailscaleIp();
      if (ip != null) {
        expect(isTailscaleIp(ip), isTrue);
      }
    });
  });
}
