import 'package:localsend_app/desktop/context_menu_batch.dart';
import 'package:test/test.dart';

void main() {
  group('M1 context menu batch aggregation & routing', () {
    test('aggregates 15 multi-selected Explorer launches and deduplicates paths', () async {
      final batches = <DesktopSendRequest>[];
      final aggregator = DesktopSendBatchAggregator(
        debounceWindow: const Duration(milliseconds: 60),
        onBatchReady: batches.add,
      );

      for (var i = 1; i <= 15; i++) {
        aggregator.addCliArgs([
          '--target',
          'AABBCCDD11223344',
          '--send',
          r'D:\工作文档\第 ' + i.toString() + r' 份 报告.pdf',
        ]);
      }
      // Inject case-insensitive duplicates and quoted duplicate
      aggregator.addCliArgs([
        '--target',
        'AABBCCDD11223344',
        '--send',
        r'"d:\工作文档\第 1 份 报告.pdf"',
      ]);
      aggregator.addWireMessage(
        'AABBCCDD11223344\tD:\\工作文档\\第 15 份 报告.pdf\nD:\\工作文档\\新增 附件.zip\n',
      );

      await Future<void>.delayed(const Duration(milliseconds: 120));
      aggregator.dispose();

      expect(batches.length, 1);
      expect(batches.first.actionType, DesktopSendActionType.peer);
      expect(batches.first.targetFingerprint, 'AABBCCDD11223344');
      expect(batches.first.paths.length, 16);
      expect(batches.first.paths.first, r'D:\工作文档\第 1 份 报告.pdf');
      expect(batches.first.paths.last, r'D:\工作文档\新增 附件.zip');
    });

    test('parses Chinese paths with spaces and quoted tokens', () {
      final req = parseDesktopSendArgs([
        '--target',
        '  PEER_FP_01  ',
        '--send',
        r'"C:\Users\Luke\我的照片\2026 旅行 合集\IMG 001.jpg"',
        '--send=D:/共享 目录/报价单 (终稿).xlsx',
      ]);

      expect(req, isNotNull);
      expect(req!.targetFingerprint, 'PEER_FP_01');
      expect(req.actionType, DesktopSendActionType.peer);
      expect(req.paths, [
        r'C:\Users\Luke\我的照片\2026 旅行 合集\IMG 001.jpg',
        r'D:/共享 目录/报价单 (终稿).xlsx',
      ]);
    });

    test('routes cold-start and warm-start targets across picker, peer, and quick share', () {
      final picker = parseDesktopSendArgs(['--send', r'D:\a.txt']);
      expect(picker, isNotNull);
      expect(picker!.actionType, DesktopSendActionType.picker);

      final quickShare = parseDesktopIpcWireMessage(
        '$kQuickShareTargetToken\tD:\\视频 剪辑\\demo.mp4\n',
      );
      expect(quickShare, isNotNull);
      expect(quickShare!.actionType, DesktopSendActionType.quickShare);
      expect(quickShare.paths, [r'D:\视频 剪辑\demo.mp4']);

      final shelfQuickShare = parseDesktopIpcWireMessage(
        '$kQuickShareShelfToken\tD:\\photo.png\n',
      );
      expect(shelfQuickShare, isNotNull);
      expect(shelfQuickShare!.actionType, DesktopSendActionType.quickShare);

      final peer = parseDesktopIpcWireMessage(
        'FINGERPRINT_999\tD:\\doc.docx\n',
      );
      expect(peer, isNotNull);
      expect(peer!.actionType, DesktopSendActionType.peer);
      expect(peer.targetFingerprint, 'FINGERPRINT_999');
    });
  });
}
