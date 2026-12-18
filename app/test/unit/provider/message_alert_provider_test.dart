import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/chat/chat_storage.dart';
import 'package:localsend_app/provider/message_alert_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<PersistenceService> createPersistence([Map<String, Object> initial = const {}]) async {
    SharedPreferences.setMockInitialValues(initial);
    final prefs = await SharedPreferences.getInstance();
    return PersistenceService.forTest(prefs);
  }

  group('MessageAlertService on Windows (PC)', () {
    test('defaults to sound enabled and plays Windows chime when receiving message', () async {
      final persistence = await createPersistence();
      var windowsPlayCount = 0;
      var androidCallCount = 0;
      var now = DateTime(2026, 12, 18, 21, 0, 0);

      final container = RefenaContainer(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          messageAlertProvider.overrideWithNotifier(
            (ref) => MessageAlertService(
              isWindows: () => true,
              isAndroid: () => false,
              playWindowsSound: () async => windowsPlayCount++,
              triggerAndroidAlert: ({required sound, required vibrate}) async => androidCallCount++,
              now: () => now,
            ),
          ),
        ],
      );

      final state = container.read(messageAlertProvider);
      expect(state.soundEnabled, isTrue);

      await container.notifier(messageAlertProvider).notifyIncomingMessage();
      expect(windowsPlayCount, 1);
      expect(androidCallCount, 0);

      // Rapid burst within cooldown is coalesced.
      now = now.add(const Duration(milliseconds: 200));
      await container.notifier(messageAlertProvider).notifyIncomingMessage();
      expect(windowsPlayCount, 1);

      // After cooldown, plays again.
      now = now.add(const Duration(milliseconds: 900));
      await container.notifier(messageAlertProvider).notifyIncomingMessage();
      expect(windowsPlayCount, 2);

      // Turning sound off persists and suppresses playback.
      await container.notifier(messageAlertProvider).setSoundEnabled(false);
      expect(container.read(messageAlertProvider).soundEnabled, isFalse);
      expect(persistence.getMessageAlertSoundEnabled(), isFalse);

      now = now.add(const Duration(seconds: 2));
      await container.notifier(messageAlertProvider).notifyIncomingMessage();
      expect(windowsPlayCount, 2);
    });
  });

  group('MessageAlertService on Android', () {
    test('supports independent sound and vibration toggles with persistence', () async {
      final persistence = await createPersistence();
      final calls = <({bool sound, bool vibrate})>[];
      var now = DateTime(2026, 12, 18, 21, 0, 0);

      final container = RefenaContainer(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          messageAlertProvider.overrideWithNotifier(
            (ref) => MessageAlertService(
              isWindows: () => false,
              isAndroid: () => true,
              playWindowsSound: () async {},
              triggerAndroidAlert: ({required sound, required vibrate}) async {
                calls.add((sound: sound, vibrate: vibrate));
              },
              now: () => now,
            ),
          ),
        ],
      );

      final notifier = container.notifier(messageAlertProvider);
      expect(container.read(messageAlertProvider).soundEnabled, isTrue);
      expect(container.read(messageAlertProvider).vibrationEnabled, isTrue);

      // Both enabled
      await notifier.notifyIncomingMessage();
      expect(calls, [(sound: true, vibrate: true)]);

      // Sound only
      await notifier.setVibrationEnabled(false);
      expect(persistence.getMessageAlertVibrationEnabled(), isFalse);
      now = now.add(const Duration(seconds: 2));
      await notifier.notifyIncomingMessage();
      expect(calls.last, (sound: true, vibrate: false));

      // Vibration only
      await notifier.setSoundEnabled(false);
      await notifier.setVibrationEnabled(true);
      expect(persistence.getMessageAlertSoundEnabled(), isFalse);
      expect(persistence.getMessageAlertVibrationEnabled(), isTrue);
      now = now.add(const Duration(seconds: 2));
      await notifier.notifyIncomingMessage();
      expect(calls.last, (sound: false, vibrate: true));

      // Both disabled -> no native call
      await notifier.setVibrationEnabled(false);
      now = now.add(const Duration(seconds: 2));
      await notifier.notifyIncomingMessage();
      expect(calls.length, 3);

      // Preview bypasses cooldown and allows explicit channel testing
      await notifier.previewAlert(sound: true, vibrate: false);
      expect(calls.last, (sound: true, vibrate: false));
      await notifier.previewAlert(sound: false, vibrate: true);
      expect(calls.last, (sound: false, vibrate: true));
    });

    test('loads persisted preferences on startup', () async {
      final persistence = await createPersistence({
        'ls_message_alert_sound': false,
        'ls_message_alert_vibration': true,
      });

      final container = RefenaContainer(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          messageAlertProvider.overrideWithNotifier(
            (ref) => MessageAlertService(
              isWindows: () => false,
              isAndroid: () => true,
              playWindowsSound: () async {},
              triggerAndroidAlert: ({required sound, required vibrate}) async {},
            ),
          ),
        ],
      );

      final state = container.read(messageAlertProvider);
      expect(state.soundEnabled, isFalse);
      expect(state.vibrationEnabled, isTrue);
    });
  });

  test('works safely when persistenceProvider is unavailable', () async {
    var fallbackPlayed = 0;
    final container = RefenaContainer(
      overrides: [
        messageAlertProvider.overrideWithNotifier(
          (ref) => MessageAlertService(
            isWindows: () => false,
            isAndroid: () => false,
            playFallbackSound: () async => fallbackPlayed++,
          ),
        ),
      ],
    );

    expect(container.read(messageAlertProvider).soundEnabled, isTrue);
    await container.notifier(messageAlertProvider).notifyIncomingMessage();
    expect(fallbackPlayed, 1);
  });

  group('ChatService integration', () {
    test('incoming text & batched files trigger alert with burst throttling, disabled suppresses', () async {
      final tempDir = Directory.systemTemp.createTempSync('linksend_alert_chat_test_');
      addTearDown(() {
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final persistence = await createPersistence();
      var playCount = 0;
      var now = DateTime(2026, 12, 18, 21, 5, 0);

      final container = RefenaContainer(
        overrides: [
          persistenceProvider.overrideWithValue(persistence),
          chatProvider.overrideWithNotifier((ref) => ChatService(storage: ChatStorage(baseDir: tempDir))),
          messageAlertProvider.overrideWithNotifier(
            (ref) => MessageAlertService(
              isWindows: () => true,
              isAndroid: () => false,
              playWindowsSound: () async => playCount++,
              triggerAndroidAlert: ({required sound, required vibrate}) async {},
              now: () => now,
            ),
          ),
        ],
      );

      final chat = container.notifier(chatProvider);
      await chat.initialize();

      // Incoming text message triggers alert
      await chat.recordIncomingTextMessage(
        peerFingerprint: 'PEER-FP-001',
        peerAlias: 'Pixel',
        rawMessage: '你好 LinkSend',
      );
      expect(playCount, 1);

      // Incoming batch of 3 files within cooldown triggers only 1 alert after cooldown advances
      now = now.add(const Duration(seconds: 2));
      for (var i = 0; i < 3; i++) {
        await chat.registerIncomingFileMessage(
          sessionId: 'sess-1',
          fileId: 'f-$i',
          peerFingerprint: 'PEER-FP-001',
          peerAlias: 'Pixel',
          fileName: 'photo_$i.jpg',
          fileSize: 1024,
          fileType: FileType.image,
        );
      }
      expect(playCount, 2);

      // Disabling sound suppresses subsequent incoming message alerts
      await container.notifier(messageAlertProvider).setSoundEnabled(false);
      now = now.add(const Duration(seconds: 2));
      await chat.recordIncomingTextMessage(
        peerFingerprint: 'PEER-FP-001',
        peerAlias: 'Pixel',
        rawMessage: '静音测试',
      );
      expect(playCount, 2);
    });
  });
}
