import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/desktop/desktop_ipc_bridge.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/util/native/android_native_bridge.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/refena_flutter.dart';

final _logger = Logger('MessageAlertService');

/// Reactive state for incoming message alert preferences.
///
/// - On PC (Windows / desktop), [soundEnabled] controls the incoming message chime.
/// - On Android, [soundEnabled] and [vibrationEnabled] can be enabled or disabled independently.
class MessageAlertState {
  final bool soundEnabled;
  final bool vibrationEnabled;

  const MessageAlertState({
    this.soundEnabled = true,
    this.vibrationEnabled = true,
  });

  MessageAlertState copyWith({
    bool? soundEnabled,
    bool? vibrationEnabled,
  }) {
    return MessageAlertState(
      soundEnabled: soundEnabled ?? this.soundEnabled,
      vibrationEnabled: vibrationEnabled ?? this.vibrationEnabled,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MessageAlertState &&
          runtimeType == other.runtimeType &&
          soundEnabled == other.soundEnabled &&
          vibrationEnabled == other.vibrationEnabled;

  @override
  int get hashCode => Object.hash(soundEnabled, vibrationEnabled);
}

typedef WindowsSoundPlayer = Future<void> Function();
typedef AndroidAlertPlayer = Future<void> Function({required bool sound, required bool vibrate});
typedef FallbackSoundPlayer = Future<void> Function();
typedef ClockProvider = DateTime Function();

final messageAlertProvider = NotifierProvider<MessageAlertService, MessageAlertState>((ref) {
  return MessageAlertService();
});

class MessageAlertService extends Notifier<MessageAlertState> {
  static const Duration defaultCooldown = Duration(milliseconds: 800);

  final bool Function() _isWindows;
  final bool Function() _isAndroid;
  final WindowsSoundPlayer _playWindowsSound;
  final AndroidAlertPlayer _triggerAndroidAlert;
  final FallbackSoundPlayer _playFallbackSound;
  final ClockProvider _now;
  final Duration _cooldown;

  DateTime? _lastTriggeredAt;

  MessageAlertService({
    bool Function()? isWindows,
    bool Function()? isAndroid,
    WindowsSoundPlayer? playWindowsSound,
    AndroidAlertPlayer? triggerAndroidAlert,
    FallbackSoundPlayer? playFallbackSound,
    ClockProvider? now,
    Duration cooldown = defaultCooldown,
  })  : _isWindows = isWindows ?? (() => Platform.isWindows),
        _isAndroid = isAndroid ?? (() => Platform.isAndroid),
        _playWindowsSound = playWindowsSound ?? DesktopIpcBridge.instance.playMessageAlertSound,
        _triggerAndroidAlert = triggerAndroidAlert ?? AndroidNativeBridge.instance.triggerMessageAlert,
        _playFallbackSound = playFallbackSound ?? (() => SystemSound.play(SystemSoundType.alert)),
        _now = now ?? DateTime.now,
        _cooldown = cooldown;

  @override
  MessageAlertState init() {
    try {
      final persistence = ref.read(persistenceProvider);
      return MessageAlertState(
        soundEnabled: persistence.getMessageAlertSoundEnabled(),
        vibrationEnabled: persistence.getMessageAlertVibrationEnabled(),
      );
    } catch (_) {
      return const MessageAlertState();
    }
  }

  Future<void> setSoundEnabled(bool enabled) async {
    state = state.copyWith(soundEnabled: enabled);
    try {
      await ref.read(persistenceProvider).setMessageAlertSoundEnabled(enabled);
    } catch (e) {
      _logger.fine('Persisting messageAlertSound failed: $e');
    }
  }

  Future<void> setVibrationEnabled(bool enabled) async {
    state = state.copyWith(vibrationEnabled: enabled);
    try {
      await ref.read(persistenceProvider).setMessageAlertVibrationEnabled(enabled);
    } catch (e) {
      _logger.fine('Persisting messageAlertVibration failed: $e');
    }
  }

  /// Triggers the incoming message alert according to current platform and user preferences.
  ///
  /// Rapid bursts (e.g., receiving a batch of multiple photos/files) are coalesced within
  /// [_cooldown] so only one crisp alert plays per burst.
  Future<void> notifyIncomingMessage({bool ignoreCooldown = false}) async {
    await _dispatch(
      sound: state.soundEnabled,
      vibrate: state.vibrationEnabled,
      ignoreCooldown: ignoreCooldown,
    );
  }

  /// Immediately plays a preview of the chosen alert channels (used in Settings).
  Future<void> previewAlert({bool? sound, bool? vibrate}) async {
    await _dispatch(
      sound: sound ?? state.soundEnabled,
      vibrate: vibrate ?? state.vibrationEnabled,
      ignoreCooldown: true,
    );
  }

  @visibleForTesting
  void resetCooldown() {
    _lastTriggeredAt = null;
  }

  Future<void> _dispatch({
    required bool sound,
    required bool vibrate,
    required bool ignoreCooldown,
  }) async {
    final isAndroid = _isAndroid();
    final isWindows = _isWindows();

    final effectiveSound = sound;
    final effectiveVibrate = isAndroid && vibrate;

    if (!effectiveSound && !effectiveVibrate) {
      return;
    }

    final now = _now();
    if (!ignoreCooldown && _lastTriggeredAt != null) {
      final elapsed = now.difference(_lastTriggeredAt!);
      if (elapsed >= Duration.zero && elapsed < _cooldown) {
        return;
      }
    }
    _lastTriggeredAt = now;

    try {
      if (isAndroid) {
        await _triggerAndroidAlert(sound: effectiveSound, vibrate: effectiveVibrate);
      } else if (isWindows) {
        if (effectiveSound) {
          await _playWindowsSound();
        }
      } else if (effectiveSound) {
        await _playFallbackSound();
      }
    } catch (e) {
      _logger.fine('Message alert dispatch skipped: $e');
    }
  }
}
