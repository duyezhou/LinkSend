import 'package:flutter/foundation.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:test/test.dart';

void main() {
  group('shouldQueryWifiIpPlugin', () {
    test('returns false on Windows to avoid triggering Windows Location indicator via WlanQueryInterface', () {
      expect(shouldQueryWifiIpPlugin(platform: TargetPlatform.windows), isFalse);
    });

    test('returns true on non-Windows platforms', () {
      expect(shouldQueryWifiIpPlugin(platform: TargetPlatform.android), isTrue);
      expect(shouldQueryWifiIpPlugin(platform: TargetPlatform.iOS), isTrue);
      expect(shouldQueryWifiIpPlugin(platform: TargetPlatform.macOS), isTrue);
      expect(shouldQueryWifiIpPlugin(platform: TargetPlatform.linux), isTrue);
    });
  });

  group('rankIpAddresses', () {
    test('should only sort list if no primary', () {
      expect(rankIpAddresses(['123.456', '222.1', '321.222'], null), ['123.456', '321.222', '222.1']);
    });

    test('should only take primary', () {
      expect(rankIpAddresses([], '123.123'), ['123.123']);
    });

    test('should sort primary first', () {
      expect(rankIpAddresses(['123.456', '222.1', '321.222'], '123.123'), ['123.123', '123.456', '321.222', '222.1']);
    });

    test('should sort primary first and remove duplicates', () {
      expect(rankIpAddresses(['123.456', '123.123', '222.1', '222.1', '321.222'], '123.123'), ['123.123', '123.456', '321.222', '222.1']);
    });
  });
}
