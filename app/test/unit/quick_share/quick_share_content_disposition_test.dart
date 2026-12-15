import 'package:localsend_app/quick_share/quick_share_server.dart';
import 'package:test/test.dart';

void main() {
  group('buildQuickShareContentDisposition', () {
    test('includes ASCII filename fallback and UTF-8 filename* for Chinese files', () {
      final header = buildQuickShareContentDisposition('测试报告.pdf');
      expect(header, contains('attachment;'));
      expect(header, contains('filename="____.pdf"'));
      expect(header, contains("filename*=UTF-8''%E6%B5%8B%E8%AF%95%E6%8A%A5%E5%91%8A.pdf"));
    });

    test('escapes single quote and parens in RFC 5987 filename*', () {
      final header = buildQuickShareContentDisposition("Alice's photo (1).jpg");
      expect(header, contains('filename="Alice\'s photo (1).jpg"'));
      expect(header, contains("filename*=UTF-8''Alice%27s%20photo%20%281%29.jpg"));
    });

    test('strips CRLF and quotes from ASCII fallback to prevent header injection', () {
      final header = buildQuickShareContentDisposition('evil"\r\nX-Injected: 1.txt');
      expect(header.contains('\r'), isFalse);
      expect(header.contains('\n'), isFalse);
      expect(header, startsWith('attachment; filename="'));
    });

    test('falls back to download.bin for empty names', () {
      final header = buildQuickShareContentDisposition('   ');
      expect(header, contains('filename="download.bin"'));
    });
  });
}
