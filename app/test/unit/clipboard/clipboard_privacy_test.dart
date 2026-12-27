import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/clipboard/clipboard_privacy.dart';

void main() {
  group('isOneTimeVerificationCode', () {
    test('detects pure 4-8 digit codes and split codes', () {
      expect(isOneTimeVerificationCode('1234'), isTrue);
      expect(isOneTimeVerificationCode('123456'), isTrue);
      expect(isOneTimeVerificationCode('87654321'), isTrue);
      expect(isOneTimeVerificationCode('123 456'), isTrue);
      expect(isOneTimeVerificationCode('123-456'), isTrue);
      expect(isOneTimeVerificationCode('  482910  '), isTrue);
    });

    test('detects SMS / app OTP messages with keywords', () {
      expect(isOneTimeVerificationCode('您的验证码是 492018，5分钟内有效。'), isTrue);
      expect(isOneTimeVerificationCode('Your verification code is 904122'), isTrue);
      expect(isOneTimeVerificationCode('2FA auth code: 771122'), isTrue);
      expect(isOneTimeVerificationCode('【银行】动态码 558811，请勿泄露'), isTrue);
      expect(isOneTimeVerificationCode('One-time passcode: 6623'), isTrue);
    });

    test('does not flag regular text, years, or long numbers', () {
      expect(isOneTimeVerificationCode(''), isFalse);
      expect(isOneTimeVerificationCode('123'), isFalse);
      expect(isOneTimeVerificationCode('123456789'), isFalse);
      expect(isOneTimeVerificationCode('13800138000'), isFalse);
      expect(isOneTimeVerificationCode('今天下午三点开会，记得带会议纪要'), isFalse);
      expect(isOneTimeVerificationCode('https://example.com/articles/202612'), isFalse);
    });
  });

  group('shouldSyncClipboardContent', () {
    test('blocks empty content and password-manager items by default', () {
      expect(shouldSyncClipboardContent(text: '   ', isSensitive: false, syncPasswords: false), isFalse);
      expect(shouldSyncClipboardContent(text: 's3cr3t!', isSensitive: true, syncPasswords: false), isFalse);
      expect(shouldSyncClipboardContent(text: 's3cr3t!', isSensitive: true, syncPasswords: true), isTrue);
      expect(shouldSyncClipboardContent(text: 'hello world', isSensitive: false, syncPasswords: false), isTrue);
    });
  });

  group('shouldSaveToClipboardHistory', () {
    test('never saves OTP codes or sensitive passwords into history', () {
      expect(shouldSaveToClipboardHistory(text: '123456', isSensitive: false, historyEnabled: true), isFalse);
      expect(
        shouldSaveToClipboardHistory(text: 'Your OTP is 492018', isSensitive: false, historyEnabled: true),
        isFalse,
      );
      expect(shouldSaveToClipboardHistory(text: 'my-password', isSensitive: true, historyEnabled: true), isFalse);
      expect(shouldSaveToClipboardHistory(text: 'ordinary note', isSensitive: false, historyEnabled: false), isFalse);
      expect(shouldSaveToClipboardHistory(text: 'ordinary note', isSensitive: false, historyEnabled: true), isTrue);
    });
  });
}
