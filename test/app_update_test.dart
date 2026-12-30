import 'package:flutter_test/flutter_test.dart';
import 'package:modsync/models/cloud_models.dart';
import 'package:modsync/services/live_popup_queue.dart';
import 'package:modsync/utils/app_update.dart';

InboxItem _item(String id) {
  return InboxItem(
    recipientRowId: id,
    transferId: 't-$id',
    senderId: 'u-bob',
    senderUsername: 'bob',
    fileName: '$id.jar',
    fileSize: 10,
    loader: 'Forge',
    mcVersion: '1.20.1',
    storagePath: 't-$id/$id.jar',
    createdAt: null,
  );
}

void main() {
  group('Version parsing and comparison', () {
    test('parses integers, optional v prefix and strips +build metadata', () {
      expect(parseAppVersion('1.2.3'), [1, 2, 3]);
      expect(parseAppVersion('v1.2.3'), [1, 2, 3]);
      expect(parseAppVersion('V1.2.3+45'), [1, 2, 3]);
      expect(parseAppVersion('  2.3+9  '), [2, 3]);
      expect(parseAppVersion('1.0.0+1'), [1, 0, 0]);
    });

    test('rejects malformed versions safely', () {
      for (final raw in <String>[
        '',
        '   ',
        'v',
        'abc',
        '1..2',
        '1.2.',
        '.1.2',
        '1.2.x',
        '1.0.0-beta',
        '1.0.0+1+2',
        '-1.0.0',
      ]) {
        expect(parseAppVersion(raw), isNull, reason: raw);
      }
      expect(compareAppVersions('abc', '1.0.0'), isNull);
      expect(compareAppVersions('1.0.0', ''), isNull);
      expect(isNewerVersion('not-a-version', '1.0.0'), isFalse);
      expect(isNewerVersion('2.0.0', 'garbage'), isFalse);
    });

    test('compares numeric segments, not lexicographically', () {
      expect(compareAppVersions('1.0.1', '1.0.0'), greaterThan(0));
      expect(compareAppVersions('1.10.0', '1.2.0'), greaterThan(0));
      expect(compareAppVersions('1.2.0', '1.10.0'), lessThan(0));
      expect(compareAppVersions('1.2', '1.2.0'), 0);
      expect(compareAppVersions('1.2.0', '1.2'), 0);
      expect(isNewerVersion('1.0.1', '1.0.0'), isTrue);
      expect(isNewerVersion('1.10.0', '1.2.0'), isTrue);
      expect(isNewerVersion('v1.0.1', '1.0.0'), isTrue);
      expect(isNewerVersion('1.0.0+9', '1.0.0+1'), isFalse);
      expect(isNewerVersion('v1.0.1+7', '1.0.0+1'), isTrue);
      expect(isNewerVersion('1.0.0', '1.0.1'), isFalse);
    });

    test('displayVersion strips v prefix and +build', () {
      expect(displayVersion('v1.4.2+9'), '1.4.2');
      expect(displayVersion(' 1.4.2 '), '1.4.2');
    });
  });

  group('Update URL validation and ABI selection', () {
    test('accepts only non-empty http/https URLs with a host', () {
      expect(isValidUpdateUrl('https://example.com/app.apk'), isTrue);
      expect(isValidUpdateUrl('http://example.com/app.apk'), isTrue);
      expect(isValidUpdateUrl('  https://example.com/x.zip  '), isTrue);
      expect(isValidUpdateUrl(''), isFalse);
      expect(isValidUpdateUrl(null), isFalse);
      expect(isValidUpdateUrl('ftp://example.com/app.apk'), isFalse);
      expect(isValidUpdateUrl('javascript:alert(1)'), isFalse);
      expect(isValidUpdateUrl('example.com/app.apk'), isFalse);
      expect(isValidUpdateUrl('https://'), isFalse);
      expect(isValidUpdateUrl('https://example.com/app file.apk'), isFalse);
    });

    test('selects arm64 first, then armv7, and falls back to arm64', () {
      const arm64 = 'https://example.com/arm64.apk';
      const armv7 = 'https://example.com/armv7.apk';

      expect(
        selectAndroidUpdateUrl(
          supportedAbis: const ['arm64-v8a', 'armeabi-v7a'],
          arm64Url: arm64,
          armv7Url: armv7,
        ),
        arm64,
      );
      expect(
        selectAndroidUpdateUrl(
          supportedAbis: const ['armeabi-v7a'],
          arm64Url: arm64,
          armv7Url: armv7,
        ),
        armv7,
      );
      expect(
        selectAndroidUpdateUrl(
          supportedAbis: const ['armeabi-v7a', 'arm64-v8a'],
          arm64Url: arm64,
          armv7Url: armv7,
        ),
        arm64,
      );
      // Unknown ABIs (x86 / x86_64 emulators) fall back to the arm64 URL.
      expect(
        selectAndroidUpdateUrl(
          supportedAbis: const ['x86_64', 'x86'],
          arm64Url: arm64,
          armv7Url: armv7,
        ),
        arm64,
      );
      expect(
        selectAndroidUpdateUrl(
          supportedAbis: const [],
          arm64Url: arm64,
          armv7Url: armv7,
        ),
        arm64,
      );
      // Case/whitespace tolerant.
      expect(
        selectAndroidUpdateUrl(
          supportedAbis: const [' ARM64-V8A '],
          arm64Url: arm64,
          armv7Url: armv7,
        ),
        arm64,
      );
      // Falls back to whatever the arm64 URL is, even when null.
      expect(
        selectAndroidUpdateUrl(
          supportedAbis: const ['x86'],
          arm64Url: null,
          armv7Url: armv7,
        ),
        isNull,
      );
    });
  });

  group('resolveAppUpdate', () {
    const fullConfig = <String, String>{
      'latest_version': 'v1.10.0+3',
      'update_notes': 'Faster installs.\nBug fixes.',
      'update_url_android_arm64': 'https://example.com/app-arm64.apk',
      'update_url_android_armv7': 'https://example.com/app-armv7.apk',
      'update_url_windows': 'https://example.com/modsync-windows.zip',
    };

    test('picks the Windows zip on Windows', () {
      final update = resolveAppUpdate(
        config: fullConfig,
        runtime: const AppRuntimeInfo(version: '1.2.0', isWindows: true),
      );
      expect(update, isNotNull);
      expect(update!.latestVersion, '1.10.0');
      expect(update.bannerText, 'Update Available: v1.10.0');
      expect(update.notes, 'Faster installs.\nBug fixes.');
      expect(update.downloadUrl, 'https://example.com/modsync-windows.zip');
    });

    test('picks the ABI-matching Android APK', () {
      final arm64 = resolveAppUpdate(
        config: fullConfig,
        runtime: const AppRuntimeInfo(
          version: '1.0.0',
          isAndroid: true,
          supportedAbis: ['arm64-v8a', 'armeabi-v7a'],
        ),
      );
      expect(arm64!.downloadUrl, 'https://example.com/app-arm64.apk');

      final armv7 = resolveAppUpdate(
        config: fullConfig,
        runtime: const AppRuntimeInfo(
          version: '1.0.0',
          isAndroid: true,
          supportedAbis: ['armeabi-v7a'],
        ),
      );
      expect(armv7!.downloadUrl, 'https://example.com/app-armv7.apk');

      final unknown = resolveAppUpdate(
        config: fullConfig,
        runtime: const AppRuntimeInfo(
          version: '1.0.0',
          isAndroid: true,
          supportedAbis: ['x86_64'],
        ),
      );
      expect(unknown!.downloadUrl, 'https://example.com/app-arm64.apk');
    });

    test('returns null when not newer, malformed, unsupported or bad URL', () {
      // Equal / older.
      expect(
        resolveAppUpdate(
          config: fullConfig,
          runtime: const AppRuntimeInfo(version: '1.10.0', isWindows: true),
        ),
        isNull,
      );
      expect(
        resolveAppUpdate(
          config: fullConfig,
          runtime: const AppRuntimeInfo(version: '2.0.0', isWindows: true),
        ),
        isNull,
      );
      // Malformed latest_version.
      expect(
        resolveAppUpdate(
          config: const {
            'latest_version': 'soon',
            'update_url_windows': 'https://x.y/z',
          },
          runtime: const AppRuntimeInfo(version: '1.0.0', isWindows: true),
        ),
        isNull,
      );
      // Missing / invalid matched URL: other platform URLs are not used.
      expect(
        resolveAppUpdate(
          config: const {
            'latest_version': '2.0.0',
            'update_url_android_arm64': 'https://example.com/arm64.apk',
          },
          runtime: const AppRuntimeInfo(version: '1.0.0', isWindows: true),
        ),
        isNull,
      );
      expect(
        resolveAppUpdate(
          config: const {
            'latest_version': '2.0.0',
            'update_url_windows': 'javascript:alert(1)',
          },
          runtime: const AppRuntimeInfo(version: '1.0.0', isWindows: true),
        ),
        isNull,
      );
      expect(
        resolveAppUpdate(
          config: const {
            'latest_version': '2.0.0',
            'update_url_android_armv7': 'not a url',
          },
          runtime: const AppRuntimeInfo(
            version: '1.0.0',
            isAndroid: true,
            supportedAbis: ['armeabi-v7a'],
          ),
        ),
        isNull,
      );
      // Unsupported platform.
      expect(
        resolveAppUpdate(
          config: fullConfig,
          runtime: const AppRuntimeInfo(version: '1.0.0'),
        ),
        isNull,
      );
      // Missing latest_version.
      expect(
        resolveAppUpdate(
          config: const {'update_url_windows': 'https://example.com/a.zip'},
          runtime: const AppRuntimeInfo(version: '1.0.0', isWindows: true),
        ),
        isNull,
      );
    });
  });

  group('LivePopupQueue', () {
    test('claims recipient ids once for dedupe', () {
      final queue = LivePopupQueue();
      expect(queue.claimRecipient('r1'), isTrue);
      expect(queue.claimRecipient('r1'), isFalse);
      expect(queue.hasSeen('r1'), isTrue);
      expect(queue.hasSeen('r2'), isFalse);
      expect(queue.claimRecipient('r2'), isTrue);
    });

    test('enqueues each id once and hands out one item at a time', () {
      final queue = LivePopupQueue();
      expect(queue.enqueue(_item('r1')), isTrue);
      expect(queue.enqueue(_item('r1')), isFalse);
      expect(queue.enqueue(_item('r2')), isTrue);
      expect(queue.pendingCount, 2);
      expect(queue.isShowing, isFalse);

      final first = queue.next();
      expect(first!.recipientRowId, 'r1');
      expect(queue.isShowing, isTrue);
      expect(queue.showing!.recipientRowId, 'r1');
      // A second dialog can never be handed out while one is showing.
      expect(queue.next(), isNull);
      expect(queue.pendingCount, 1);

      // Duplicate enqueue of the showing row is still ignored.
      expect(queue.enqueue(_item('r1')), isFalse);

      queue.finishShowing();
      expect(queue.showing, isNull);
      final second = queue.next();
      expect(second!.recipientRowId, 'r2');
      queue.finishShowing();
      expect(queue.next(), isNull);
      expect(queue.pendingCount, 0);
    });

    test('clearQueue drops queued/shown items but keeps seen ids', () {
      final queue = LivePopupQueue();
      queue.enqueue(_item('r1'));
      queue.enqueue(_item('r2'));
      queue.next();
      queue.clearQueue();
      expect(queue.isShowing, isFalse);
      expect(queue.pendingCount, 0);
      expect(queue.next(), isNull);
      // Seen ids survive sign-out so late duplicates cannot revive a popup.
      expect(queue.hasSeen('r1'), isTrue);
      expect(queue.hasSeen('r2'), isTrue);
      expect(queue.enqueue(_item('r1')), isFalse);
    });
  });
}
