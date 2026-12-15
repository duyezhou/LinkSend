import 'dart:io';

import 'package:localsend_app/util/native/media_cache_cleaner.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

void main() {
  group('MediaCacheCleaner', () {
    late Directory tempRoot;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('linksend_media_cache_test_');
    });

    tearDown(() async {
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    Future<File> writeDatedFile(String relPath, int byteLength, DateTime mtime) async {
      final file = File(p.join(tempRoot.path, relPath));
      await file.parent.create(recursive: true);
      await file.writeAsBytes(List<int>.filled(byteLength, 0x41), flush: true);
      await file.setLastModified(mtime);
      return file;
    }

    test('returns zero stats and zero deleted when cache folders do not exist', () async {
      final stats = await inspectPrivateMediaCache(baseDir: tempRoot);
      expect(stats.fileCount, 0);
      expect(stats.totalBytes, 0);

      final deleted = await cleanPrivateMediaCache(baseDir: tempRoot);
      expect(deleted, 0);
    });

    test('inspects only chat_media and chat_sent_media, ignoring chat metadata', () async {
      final now = DateTime(2026, 12, 9, 12, 0, 0);
      await writeDatedFile(p.join('chat_media', 'img1.jpg'), 1000, now.subtract(const Duration(days: 2)));
      await writeDatedFile(p.join('chat_sent_media', 'vid1.mp4'), 2500, now.subtract(const Duration(days: 10)));
      await writeDatedFile(p.join('localsend_chat', 'peers.json'), 500, now.subtract(const Duration(days: 90)));
      await writeDatedFile(p.join('localsend_chat', 'messages', 'peerA.json'), 800, now.subtract(const Duration(days: 90)));
      await writeDatedFile('peers.json', 300, now.subtract(const Duration(days: 90)));
      await writeDatedFile('messages_peerA.json', 400, now.subtract(const Duration(days: 90)));

      final stats = await inspectPrivateMediaCache(baseDir: tempRoot);
      expect(stats.fileCount, 2);
      expect(stats.totalBytes, 3500);
      expect(stats.receivedCount, 1);
      expect(stats.receivedBytes, 1000);
      expect(stats.sentCount, 1);
      expect(stats.sentBytes, 2500);
    });

    test('olderThan 30 days deletes old media only and skips recent, active, and metadata files', () async {
      final now = DateTime(2026, 12, 9, 12, 0, 0);
      final oldReceived = await writeDatedFile(
        p.join('chat_media', 'old_photo.jpg'),
        2048,
        now.subtract(const Duration(days: 45)),
      );
      final oldSent = await writeDatedFile(
        p.join('chat_sent_media', 'old_video.mp4'),
        4096,
        now.subtract(const Duration(days: 31)),
      );
      final mediumFile = await writeDatedFile(
        p.join('chat_media', 'recent_10d.jpg'),
        1024,
        now.subtract(const Duration(days: 10)),
      );
      final activeFile = await writeDatedFile(
        p.join('chat_sent_media', 'uploading_now.bin'),
        512,
        now.subtract(const Duration(minutes: 2)),
      );
      final peersJson = await writeDatedFile(
        p.join('localsend_chat', 'peers.json'),
        256,
        now.subtract(const Duration(days: 120)),
      );
      final msgsJson = await writeDatedFile(
        p.join('localsend_chat', 'messages', 'abc.json'),
        256,
        now.subtract(const Duration(days: 120)),
      );
      final topPeers = await writeDatedFile(
        'peers.json',
        128,
        now.subtract(const Duration(days: 120)),
      );
      final topMsgs = await writeDatedFile(
        'messages_abc.json',
        128,
        now.subtract(const Duration(days: 120)),
      );

      final deleted = await cleanPrivateMediaCache(
        olderThan: const Duration(days: 30),
        baseDir: tempRoot,
        now: now,
      );

      expect(deleted, 2);
      expect(await oldReceived.exists(), isFalse);
      expect(await oldSent.exists(), isFalse);
      expect(await mediumFile.exists(), isTrue);
      expect(await activeFile.exists(), isTrue);
      expect(await peersJson.exists(), isTrue);
      expect(await msgsJson.exists(), isTrue);
      expect(await topPeers.exists(), isTrue);
      expect(await topMsgs.exists(), isTrue);
    });

    test('full clean still skips files modified within 5 minutes and preserves chat metadata', () async {
      final now = DateTime(2026, 12, 9, 12, 0, 0);
      final tenMinOld = await writeDatedFile(
        p.join('chat_media', 'done_10m.jpg'),
        1500,
        now.subtract(const Duration(minutes: 10)),
      );
      final twoMinOld = await writeDatedFile(
        p.join('chat_media', 'in_progress_2m.jpg'),
        1500,
        now.subtract(const Duration(minutes: 2)),
      );
      final peersJson = await writeDatedFile(
        p.join('localsend_chat', 'peers.json'),
        256,
        now.subtract(const Duration(days: 100)),
      );
      final messagesJson = await writeDatedFile(
        p.join('localsend_chat', 'messages', 'peer1.json'),
        256,
        now.subtract(const Duration(days: 100)),
      );

      final result = await cleanPrivateMediaCacheWithStats(
        baseDir: tempRoot,
        now: now,
      );

      expect(result.deletedCount, 1);
      expect(result.freedBytes, 1500);
      expect(await tenMinOld.exists(), isFalse);
      expect(await twoMinOld.exists(), isTrue);
      expect(await peersJson.exists(), isTrue);
      expect(await messagesJson.exists(), isTrue);
    });
  });
}
