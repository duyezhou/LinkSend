import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/chat/recent_downloads_sheet.dart';

void main() {
  group('classifyRecentFileSource', () {
    test('classifies WeChat, DingTalk, QQ, Feishu, Documents, and Download paths', () {
      expect(classifyRecentFileSource('/storage/emulated/0/Download/WeiXin/report.pdf').source, 'wechat');
      expect(classifyRecentFileSource('/storage/emulated/0/Download/WeiXin/report.pdf').label, '微信');
      expect(classifyRecentFileSource('/storage/emulated/0/Download/DingTalk/plan.docx').source, 'dingtalk');
      expect(classifyRecentFileSource('/storage/emulated/0/DingTalk/plan.xlsx').source, 'dingtalk');
      expect(classifyRecentFileSource('/storage/emulated/0/Download/QQfile_recv/notes.txt').source, 'qq');
      expect(classifyRecentFileSource('/storage/emulated/0/Download/Feishu/spec.pdf').source, 'feishu');
      expect(classifyRecentFileSource('/storage/emulated/0/Download/Lark/spec.pdf').source, 'feishu');
      expect(classifyRecentFileSource('/storage/emulated/0/Documents/memo.md').source, 'documents');
      expect(classifyRecentFileSource('/storage/emulated/0/Download/archive.zip').source, 'download');
    });
  });

  group('isIgnoredTempFileName', () {
    test('ignores hidden files and partial download extensions', () {
      expect(isIgnoredTempFileName('.nomedia'), isTrue);
      expect(isIgnoredTempFileName('file.tmp'), isTrue);
      expect(isIgnoredTempFileName('doc.crdownload'), isTrue);
      expect(isIgnoredTempFileName('pack.part'), isTrue);
      expect(isIgnoredTempFileName('video.downloading'), isTrue);
      expect(isIgnoredTempFileName('report.bak'), isTrue);
      expect(isIgnoredTempFileName('合同终版.pdf'), isFalse);
      expect(isIgnoredTempFileName('需求文档.docx'), isFalse);
    });
  });

  group('formatting helpers', () {
    test('formats relative time and compact file size', () {
      final now = DateTime.utc(2026, 12, 27, 12, 0, 0);
      expect(formatRelativeFileTime(now.subtract(const Duration(seconds: 20)).millisecondsSinceEpoch, now), '刚刚');
      expect(formatRelativeFileTime(now.subtract(const Duration(minutes: 5)).millisecondsSinceEpoch, now), '5 分钟前');
      expect(formatRelativeFileTime(now.subtract(const Duration(hours: 3)).millisecondsSinceEpoch, now), '3 小时前');
      expect(formatRelativeFileTime(now.subtract(const Duration(days: 1)).millisecondsSinceEpoch, now), '昨天');
      expect(formatCompactFileSize(512), '512 B');
      expect(formatCompactFileSize(2048), '2.0 KB');
      expect(formatCompactFileSize(3 * 1024 * 1024), '3.0 MB');
    });
  });
}
