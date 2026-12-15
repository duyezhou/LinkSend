import 'package:flutter/foundation.dart';
import 'package:localsend_app/provider/update_provider.dart';
import 'package:test/test.dart';

void main() {
  group('normalizeVersionTag', () {
    test('strips leading v/V and build or prerelease suffixes', () {
      expect(normalizeVersionTag('v2.1.0'), '2.1.0');
      expect(normalizeVersionTag('V2.2.1+705'), '2.2.1');
      expect(normalizeVersionTag('2.3.0-beta.1'), '2.3.0');
      expect(normalizeVersionTag(' 2.1.0 '), '2.1.0');
    });
  });

  group('isRemoteVersionNewer', () {
    test('detects strictly newer semantic versions', () {
      expect(isRemoteVersionNewer('v2.1.1', '2.1.0'), isTrue);
      expect(isRemoteVersionNewer('v2.2.0', '2.1.9'), isTrue);
      expect(isRemoteVersionNewer('v3.0.0', '2.9.9'), isTrue);
    });

    test('returns false for equal or older versions', () {
      expect(isRemoteVersionNewer('v2.1.0', '2.1.0'), isFalse);
      expect(isRemoteVersionNewer('v2.1.0+704', '2.1.0'), isFalse);
      expect(isRemoteVersionNewer('v2.0.9', '2.1.0'), isFalse);
      expect(isRemoteVersionNewer('', '2.1.0'), isFalse);
    });
  });

  group('selectReleaseAsset', () {
    const assets = [
      AppUpdateAsset(
        name: 'LinkSend-v2.2.0-Windows-x64-Setup.exe',
        downloadUrl: 'https://example.com/setup.exe',
        size: 18000000,
      ),
      AppUpdateAsset(
        name: 'LinkSend-v2.2.0-Windows-x64-Portable.zip',
        downloadUrl: 'https://example.com/portable.zip',
        size: 25000000,
      ),
      AppUpdateAsset(
        name: 'LinkSend-v2.2.0-Android-arm64.apk',
        downloadUrl: 'https://example.com/app.apk',
        size: 48000000,
      ),
    ];

    test('picks Setup exe on installed Windows', () {
      final asset = selectReleaseAsset(
        assets,
        platform: TargetPlatform.windows,
        isPortableWindows: false,
      );
      expect(asset?.name, 'LinkSend-v2.2.0-Windows-x64-Setup.exe');
    });

    test('picks Portable zip on portable Windows', () {
      final asset = selectReleaseAsset(
        assets,
        platform: TargetPlatform.windows,
        isPortableWindows: true,
      );
      expect(asset?.name, 'LinkSend-v2.2.0-Windows-x64-Portable.zip');
    });

    test('picks arm64 apk on Android', () {
      final asset = selectReleaseAsset(
        assets,
        platform: TargetPlatform.android,
      );
      expect(asset?.name, 'LinkSend-v2.2.0-Android-arm64.apk');
    });

    test('returns null on unsupported platform', () {
      final asset = selectReleaseAsset(
        assets,
        platform: TargetPlatform.linux,
      );
      expect(asset, isNull);
    });
  });

  group('AppUpdateRelease.fromGithubJson', () {
    test('parses GitHub latest release payload', () {
      final release = AppUpdateRelease.fromGithubJson({
        'tag_name': 'v2.2.0',
        'name': 'LinkSend v2.2.0',
        'body': '## 更新内容\n- 新增自动更新',
        'html_url': 'https://github.com/duyezhou/LinkSend/releases/tag/v2.2.0',
        'published_at': '2026-12-16T10:00:00Z',
        'assets': [
          {
            'name': 'LinkSend-v2.2.0-Windows-x64-Setup.exe',
            'browser_download_url': 'https://github.com/duyezhou/LinkSend/releases/download/v2.2.0/LinkSend-v2.2.0-Windows-x64-Setup.exe',
            'size': 18703400,
          },
        ],
      });

      expect(release.version, '2.2.0');
      expect(release.tagName, 'v2.2.0');
      expect(release.assets.length, 1);
      expect(release.assets.first.size, 18703400);
    });
  });
}
