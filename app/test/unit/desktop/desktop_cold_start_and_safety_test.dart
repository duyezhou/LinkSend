import 'package:localsend_app/desktop/context_menu_batch.dart';
import 'package:localsend_app/util/native/context_menu_helper.dart';
import 'package:test/test.dart';

void main() {
  group('Windows context menu safety and cold-start parsing', () {
    test('sanitizePeerFingerprintForCommand strips quotes, spaces, and shell metachars', () {
      expect(sanitizePeerFingerprintForCommand('AB12-CD_34'), equals('AB12-CD_34'));
      expect(
        sanitizePeerFingerprintForCommand('AB12" --send "C:\\evil.exe'),
        equals('AB12--sendCevilexe'),
      );
      expect(sanitizePeerFingerprintForCommand('   """   '), isEmpty);
    });

    test('parseDesktopSendArgs parses cold-start --target and --send arguments', () {
      final req = parseDesktopSendArgs([
        '--target',
        '__QUICK_SHARE__',
        '--send',
        r'D:\Test\中文 文件.pdf',
      ]);
      expect(req, isNotNull);
      expect(req!.actionType, equals(DesktopSendActionType.quickShare));
      expect(req.paths, equals([r'D:\Test\中文 文件.pdf']));
    });
  });
}
