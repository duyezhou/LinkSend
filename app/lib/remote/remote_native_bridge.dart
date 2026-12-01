import 'dart:io';

import 'package:flutter/services.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:logging/logging.dart';

final _logger = Logger('RemoteNativeBridge');

/// Unified MethodChannel wrapper talking to:
/// - Windows C++ host (`app/windows/runner/remote_host_win32.cpp`)
/// - Android Kotlin host (`MainActivity` + `RemoteCaptureService` + `RemoteInputAccessibilityService` + `RemoteMediaHelper`)
class RemoteNativeBridge {
  static const MethodChannel _channel = MethodChannel('org.localsend.unidesk/native_remote');

  static Future<NativeHostCapabilities> getCapabilities() async {
    if (!Platform.isWindows && !Platform.isAndroid) {
      return const NativeHostCapabilities();
    }
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>('getCapabilities');
      if (res != null) {
        return NativeHostCapabilities.fromMap(res);
      }
    } catch (e) {
      _logger.fine('getCapabilities failed: $e');
    }
    return NativeHostCapabilities(platform: Platform.operatingSystem);
  }

  static Future<bool> requestScreenCapturePermission() async {
    if (Platform.isWindows) {
      return true;
    }
    if (!Platform.isAndroid) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('requestScreenCapturePermission') ?? false;
    } catch (e) {
      _logger.warning('requestScreenCapturePermission failed: $e');
      return false;
    }
  }

  static Future<void> stopScreenCaptureService() async {
    if (!Platform.isAndroid) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('stopScreenCaptureService');
    } catch (e) {
      _logger.fine('stopScreenCaptureService failed: $e');
    }
  }

  static Future<void> openAccessibilitySettings() async {
    if (!Platform.isAndroid) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('openAccessibilitySettings');
    } catch (e) {
      _logger.warning('openAccessibilitySettings failed: $e');
    }
  }

  static Future<bool> requestMediaPermissions({bool camera = true, bool audio = true}) async {
    if (Platform.isWindows) {
      return true;
    }
    if (!Platform.isAndroid) {
      return false;
    }
    try {
      return await _channel.invokeMethod<bool>('requestMediaPermissions', {
            'camera': camera,
            'audio': audio,
          }) ??
          false;
    } catch (e) {
      _logger.warning('requestMediaPermissions failed: $e');
      return false;
    }
  }

  static Future<List<RemoteDisplayInfo>> getDisplays() async {
    try {
      final res = await _channel.invokeMethod<List<Object?>>('getDisplays');
      if (res != null && res.isNotEmpty) {
        return res
            .whereType<Map<Object?, Object?>>()
            .map((m) => RemoteDisplayInfo.fromJson(m.map((k, v) => MapEntry(k.toString(), v))))
            .toList();
      }
    } catch (e) {
      _logger.fine('getDisplays failed: $e');
    }
    return const [
      RemoteDisplayInfo(index: 0, name: '主屏幕', width: 1920, height: 1080, isPrimary: true),
    ];
  }

  static Future<CapturedScreenFrame?> captureScreen({
    int displayIndex = 0,
    int maxWidth = 1366,
    int quality = 66,
    bool forceKeyframe = false,
  }) async {
    try {
      final res = await _channel.invokeMethod<Map<Object?, Object?>>('captureScreen', {
        'displayIndex': displayIndex,
        'maxWidth': maxWidth,
        'quality': quality,
        'forceKeyframe': forceKeyframe,
      });
      if (res == null) {
        return null;
      }
      final unchanged = res['unchanged'] as bool? ?? false;
      final width = (res['width'] as num?)?.toInt() ?? 0;
      final height = (res['height'] as num?)?.toInt() ?? 0;
      final bytes = res['jpegBytes'] as Uint8List?;
      if (!unchanged && (bytes == null || bytes.isEmpty)) {
        return null;
      }
      return CapturedScreenFrame(
        jpegBytes: bytes,
        width: width,
        height: height,
        displayIndex: displayIndex,
        unchanged: unchanged,
      );
    } catch (e) {
      _logger.fine('captureScreen failed: $e');
      return null;
    }
  }

  static Future<void> injectMouse({
    required String action,
    required double normX,
    required double normY,
    int displayIndex = 0,
    String button = 'left',
    double deltaX = 0,
    double deltaY = 0,
  }) async {
    try {
      await _channel.invokeMethod<void>('injectMouse', {
        'action': action,
        'normX': normX.clamp(0.0, 1.0),
        'normY': normY.clamp(0.0, 1.0),
        'displayIndex': displayIndex,
        'button': button,
        'deltaX': deltaX,
        'deltaY': deltaY,
      });
    } catch (e) {
      _logger.fine('injectMouse failed: $e');
    }
  }

  static Future<void> injectGesture({
    required String gesture,
    required double normX1,
    required double normY1,
    double normX2 = 0,
    double normY2 = 0,
    int durationMs = 240,
  }) async {
    try {
      await _channel.invokeMethod<void>('injectGesture', {
        'gesture': gesture,
        'normX1': normX1.clamp(0.0, 1.0),
        'normY1': normY1.clamp(0.0, 1.0),
        'normX2': normX2.clamp(0.0, 1.0),
        'normY2': normY2.clamp(0.0, 1.0),
        'durationMs': durationMs,
      });
    } catch (e) {
      _logger.fine('injectGesture failed: $e');
    }
  }

  static Future<void> injectKey({
    required String key,
    required bool down,
    List<String> modifiers = const [],
  }) async {
    try {
      await _channel.invokeMethod<void>('injectKey', {
        'key': key,
        'down': down,
        'modifiers': modifiers,
      });
    } catch (e) {
      _logger.fine('injectKey failed: $e');
    }
  }

  static Future<void> injectText(String text) async {
    if (text.isEmpty) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('injectText', {'text': text});
    } catch (e) {
      _logger.fine('injectText failed: $e');
    }
  }

  static Future<void> performSystemAction(String action) async {
    try {
      await _channel.invokeMethod<void>('performSystemAction', {'action': action});
    } catch (e) {
      _logger.fine('performSystemAction failed: $e');
    }
  }

  static Future<Uint8List?> captureCameraFrame({bool frontCamera = false, int quality = 65}) async {
    try {
      return await _channel.invokeMethod<Uint8List>('captureCameraFrame', {
        'frontCamera': frontCamera,
        'quality': quality,
      });
    } catch (e) {
      _logger.fine('captureCameraFrame failed: $e');
      return null;
    }
  }

  static Future<bool> startAudioStream() async {
    try {
      return await _channel.invokeMethod<bool>('startAudioStream') ?? false;
    } catch (e) {
      _logger.fine('startAudioStream failed: $e');
      return false;
    }
  }

  static Future<Uint8List?> readAudioChunk() async {
    try {
      return await _channel.invokeMethod<Uint8List>('readAudioChunk');
    } catch (_) {
      return null;
    }
  }

  static Future<void> playAudioChunk(Uint8List pcmBytes) async {
    if (pcmBytes.isEmpty) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('playAudioChunk', {'pcmBytes': pcmBytes});
    } catch (_) {}
  }

  static Future<void> stopAudioStream() async {
    try {
      await _channel.invokeMethod<void>('stopAudioStream');
    } catch (_) {}
  }
}
