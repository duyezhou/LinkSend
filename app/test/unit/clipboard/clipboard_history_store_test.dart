import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/clipboard/clipboard_history_store.dart';
import 'package:localsend_app/clipboard/clipboard_sync_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:path/path.dart' as p;
import 'package:refena_flutter/refena_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('ClipboardHistoryCipher', () {
    test('round-trips plaintext and detects tampering', () {
      final key = ClipboardHistoryCipher.generateKey();
      final plaintext = Uint8List.fromList(utf8.encode('LinkSend 加密剪贴板测试 https://example.com'));
      final encrypted = ClipboardHistoryCipher.encrypt(key, plaintext);

      expect(encrypted, isNot(equals(plaintext)));
      expect(utf8.decode(ClipboardHistoryCipher.decrypt(key, encrypted)), 'LinkSend 加密剪贴板测试 https://example.com');

      final tampered = Uint8List.fromList(encrypted);
      tampered[tampered.length - 1] ^= 0x01;
      expect(() => ClipboardHistoryCipher.decrypt(key, tampered), throwsFormatException);

      final wrongKey = ClipboardHistoryCipher.generateKey();
      expect(() => ClipboardHistoryCipher.decrypt(wrongKey, encrypted), throwsFormatException);
    });
  });

  group('ClipboardHistoryStore', () {
    late Directory tempDir;
    late ClipboardHistoryStore store;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('linksend_clip_test_');
      store = ClipboardHistoryStore(overrideDir: tempDir);
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('persists encrypted bytes on disk, deduplicates, caps at 50, and clears', () async {
      const secretText = 'unique-clipboard-payload-xyz';
      await store.addEntry(
        ClipboardHistoryEntry(
          id: '1',
          text: secretText,
          sourceAlias: '本机',
          isRemote: false,
          createdAt: DateTime.utc(2026, 12, 27),
        ),
      );

      final encFile = File(p.join(tempDir.path, 'clipboard_history.enc'));
      expect(await encFile.exists(), isTrue);
      final rawBytes = await encFile.readAsBytes();
      expect(latin1.decode(rawBytes).contains(secretText), isFalse);

      await store.addEntry(
        ClipboardHistoryEntry(
          id: '2',
          text: 'second',
          sourceAlias: 'PC',
          isRemote: true,
          createdAt: DateTime.utc(2026, 12, 27, 1),
        ),
      );
      await store.addEntry(
        ClipboardHistoryEntry(
          id: '3',
          text: secretText,
          sourceAlias: '本机',
          isRemote: false,
          createdAt: DateTime.utc(2026, 12, 27, 2),
        ),
      );

      final loaded = await store.load();
      expect(loaded.length, 2);
      expect(loaded.first.text, secretText);
      expect(loaded.last.text, 'second');

      for (var i = 0; i < 60; i++) {
        await store.addEntry(
          ClipboardHistoryEntry(
            id: 'cap-$i',
            text: 'item-$i',
            sourceAlias: '本机',
            isRemote: false,
            createdAt: DateTime.utc(2026, 12, 27, 3, i),
          ),
        );
      }
      final capped = await store.load();
      expect(capped.length, ClipboardHistoryStore.maxEntries);
      expect(capped.first.text, 'item-59');

      await store.clear();
      expect(await encFile.exists(), isFalse);
      expect(await store.load(), isEmpty);
    });
  });

  group('ClipboardSyncService', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('linksend_clip_svc_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('enforces password sync toggle, OTP history exclusion, and echo suppression', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final sent = <({String text, bool isSensitive})>[];
      final applied = <({String text, bool isSensitive})>[];
      var currentTime = DateTime.utc(2026, 12, 27, 12, 0, 0);

      final container = RefenaContainer(
        overrides: [
          persistenceProvider.overrideWithValue(PersistenceService.forTest(prefs)),
          clipboardSyncProvider.overrideWithNotifier(
            (ref) => ClipboardSyncService(
              historyStore: ClipboardHistoryStore(overrideDir: tempDir),
              broadcastOverride: ({required text, required isSensitive}) async {
                sent.add((text: text, isSensitive: isSensitive));
              },
              applyLocalOverride: ({required text, required isSensitive}) async {
                applied.add((text: text, isSensitive: isSensitive));
                return true;
              },
              now: () => currentTime,
            ),
          ),
        ],
      );
      final service = container.notifier(clipboardSyncProvider);
      await service.setHistoryEnabled(true);

      // Sensitive password blocked by default.
      await service.handleLocalClipboardChange(text: 'TopSecret#99', isSensitive: true);
      expect(sent, isEmpty);
      expect(container.read(clipboardSyncProvider).history, isEmpty);

      // OTP may sync, but MUST NEVER enter history.
      await service.handleLocalClipboardChange(text: '654321', isSensitive: false);
      expect(sent.length, 1);
      expect(sent.last.text, '654321');
      expect(container.read(clipboardSyncProvider).history, isEmpty);

      // Normal text syncs and enters encrypted history.
      await service.handleLocalClipboardChange(text: 'meeting link', isSensitive: false);
      expect(sent.length, 2);
      expect(container.read(clipboardSyncProvider).history.map((e) => e.text).toList(), ['meeting link']);

      // Remote clipboard applies locally and suppresses immediate local echo.
      currentTime = currentTime.add(const Duration(seconds: 10));
      await service.handleRemoteClipboard(
        senderFingerprint: 'PEER_FP',
        senderAlias: 'MacPC',
        text: 'from remote',
        isSensitive: false,
      );
      expect(applied.length, 1);
      expect(sent.length, 2);

      // Immediate echo back from OS listener must be ignored.
      await service.handleLocalClipboardChange(text: 'from remote', isSensitive: false);
      expect(sent.length, 2);

      // Enabling syncPasswords allows sensitive sync, while still keeping it out of history.
      await service.setSyncPasswords(true);
      await service.handleLocalClipboardChange(text: 'TopSecret#99', isSensitive: true);
      expect(sent.length, 3);
      expect(sent.last.isSensitive, isTrue);
      expect(container.read(clipboardSyncProvider).history.any((e) => e.text == 'TopSecret#99'), isFalse);

      container.dispose(clipboardSyncProvider);
    });
  });
}
