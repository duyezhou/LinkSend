import 'dart:io';

import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/chat/chat_storage.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:test/test.dart';

void main() {
  group('ChatWireEnvelope & URL detection', () {
    test('encodes and decodes link envelope', () {
      const env = ChatWireEnvelope(
        id: 'msg-1',
        type: ChatMessageType.link,
        text: 'LocalSend Repo',
        url: 'https://github.com/localsend/localsend',
      );
      final encoded = env.encode();
      final decoded = ChatWireEnvelope.tryDecode(encoded);

      expect(decoded, isNotNull);
      expect(decoded!.id, 'msg-1');
      expect(decoded.type, ChatMessageType.link);
      expect(decoded.text, 'LocalSend Repo');
      expect(decoded.url, 'https://github.com/localsend/localsend');
    });

    test('returns null for plain text or unrelated JSON', () {
      expect(ChatWireEnvelope.tryDecode('hello world'), isNull);
      expect(ChatWireEnvelope.tryDecode('{"foo":"bar"}'), isNull);
    });

    test('detectStandaloneUrl distinguishes single URLs from mixed text', () {
      expect(detectStandaloneUrl('https://example.com/path?a=1'), 'https://example.com/path?a=1');
      expect(detectStandaloneUrl('  http://192.168.1.5:8080  '), 'http://192.168.1.5:8080');
      expect(detectStandaloneUrl('看这个链接 https://example.com'), isNull);
      expect(detectStandaloneUrl('ftp://example.com'), isNull);
    });

    test('extractUrls finds multiple URLs in text', () {
      final urls = extractUrls('参考 https://a.com/1 和 http://b.org/test 谢谢');
      expect(urls, ['https://a.com/1', 'http://b.org/test']);
    });
  });

  group('ChatStorage persistence', () {
    late Directory tempDir;
    late ChatStorage storage;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('localsend_chat_test_');
      storage = ChatStorage(baseDir: tempDir);
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('saves and loads peers and messages atomically', () async {
      final now = DateTime.now().toUtc();
      final peers = {
        'FP_AAA': ChatPeer(
          fingerprint: 'FP_AAA',
          alias: 'Windows PC',
          trusted: true,
          trustedAt: now,
          lastMessagePreview: '你好',
          lastMessageAt: now,
          unreadCount: 2,
        ),
      };
      await storage.savePeers(peers);

      final messages = [
        ChatMessage(
          id: 'm1',
          peerFingerprint: 'FP_AAA',
          direction: ChatMessageDirection.received,
          type: ChatMessageType.text,
          text: '你好',
          status: ChatMessageStatus.sent,
          createdAt: now,
        ),
        ChatMessage(
          id: 'm2',
          peerFingerprint: 'FP_AAA',
          direction: ChatMessageDirection.sent,
          type: ChatMessageType.file,
          fileName: 'report.pdf',
          fileSize: 4096,
          status: ChatMessageStatus.sending,
          progress: 0.4,
          createdAt: now,
        ),
      ];
      await storage.saveMessages('FP_AAA', messages);

      final loadedPeers = await storage.loadPeers();
      expect(loadedPeers['FP_AAA']?.trusted, isTrue);
      expect(loadedPeers['FP_AAA']?.alias, 'Windows PC');
      expect(loadedPeers['FP_AAA']?.unreadCount, 2);

      final loadedMessages = await storage.loadMessages('FP_AAA');
      expect(loadedMessages.length, 2);
      expect(loadedMessages[0].text, '你好');
      expect(loadedMessages[0].status, ChatMessageStatus.sent);
      // In-flight messages are normalized to failed on reload
      expect(loadedMessages[1].status, ChatMessageStatus.failed);
    });
  });

  group('ChatService state & trust flow', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('localsend_chat_svc_test_');
    });

    tearDown(() {
      if (tempDir.existsSync()) {
        tempDir.deleteSync(recursive: true);
      }
    });

    test('trusts peer once, records incoming text/link/file, tracks progress & unread count', () async {
      final storage = ChatStorage(baseDir: tempDir);
      final container = RefenaContainer(
        overrides: [
          chatProvider.overrideWithNotifier((_) => ChatService(storage: storage)),
        ],
      );

      final service = container.notifier(chatProvider);
      await service.initialize();

      expect(service.isPeerTrusted('FP_ANDROID'), isFalse);

      // First-time trust
      await service.setPeerTrusted(
        fingerprint: 'FP_ANDROID',
        trusted: true,
        alias: 'Pixel 9',
        deviceModel: 'Android',
        ip: '192.168.1.20',
        port: 53317,
      );
      expect(service.isPeerTrusted('FP_ANDROID'), isTrue);

      // Incoming link message while peer is not selected -> increments unreadCount
      await service.recordIncomingTextMessage(
        peerFingerprint: 'FP_ANDROID',
        peerAlias: 'Pixel 9',
        rawMessage: 'https://localsend.org',
      );
      expect(container.read(chatProvider).peers['FP_ANDROID']?.unreadCount, 1);
      expect(container.read(chatProvider).messagesByPeer['FP_ANDROID']?.last.type, ChatMessageType.link);

      // Incoming image file with progress & completion
      await service.registerIncomingFileMessage(
        sessionId: 'sess-1',
        fileId: 'file-1',
        peerFingerprint: 'FP_ANDROID',
        peerAlias: 'Pixel 9',
        fileName: 'photo.png',
        fileSize: 102400,
        fileType: FileType.image,
      );
      service.updateIncomingFileProgress(sessionId: 'sess-1', fileId: 'file-1', progress: 0.55);
      expect(container.read(chatProvider).messagesByPeer['FP_ANDROID']?.last.progress, closeTo(0.55, 0.001));

      await service.completeIncomingFile(
        sessionId: 'sess-1',
        fileId: 'file-1',
        savedPath: '/downloads/photo.png',
      );
      final completed = container.read(chatProvider).messagesByPeer['FP_ANDROID']!.last;
      expect(completed.status, ChatMessageStatus.sent);
      expect(completed.filePath, '/downloads/photo.png');
      expect(container.read(chatProvider).peers['FP_ANDROID']?.unreadCount, 2);

      // Selecting peer clears unread count
      await service.selectPeer('FP_ANDROID');
      expect(container.read(chatProvider).peers['FP_ANDROID']?.unreadCount, 0);

      // Reloading into a fresh container preserves trust & message history
      final container2 = RefenaContainer(
        overrides: [
          chatProvider.overrideWithNotifier((_) => ChatService(storage: ChatStorage(baseDir: tempDir))),
        ],
      );
      await container2.notifier(chatProvider).initialize();
      expect(container2.notifier(chatProvider).isPeerTrusted('FP_ANDROID'), isTrue);
      expect(container2.read(chatProvider).messagesByPeer['FP_ANDROID']?.length, 2);
    });
  });
}
