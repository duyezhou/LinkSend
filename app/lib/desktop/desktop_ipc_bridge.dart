import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/desktop/context_menu_batch.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/util/native/tray_helper.dart';
import 'package:localsend_isolates/constants.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/refena_flutter.dart';

final _logger = Logger('DesktopIpcBridge');

typedef QuickSharePathsCallback = Future<void> Function(List<String> paths);
typedef DesktopClipboardChangedCallback = void Function(String text, bool isSensitive);

class DesktopIpcBridge {
  DesktopIpcBridge._();

  static final DesktopIpcBridge instance = DesktopIpcBridge._();
  static const MethodChannel _channel = MethodChannel('org.localsend.linksend/desktop_ipc');

  bool _initialized = false;
  Ref? _ref;
  QuickSharePathsCallback? onQuickShareRequested;
  DesktopClipboardChangedCallback? _clipboardChangedCallback;

  Future<bool> initialize(Ref ref) async {
    if (!Platform.isWindows) return false;
    _ref = ref;

    if (!_initialized) {
      _initialized = true;
      _channel.setMethodCallHandler(_handleNativeCall);
    }

    try {
      final pending = await _channel.invokeMethod<dynamic>('consumePendingSend');
      final request = _parseChannelPayload(pending);
      if (request != null && !request.isEmpty) {
        await dispatchSendRequest(request);
        return true;
      }
    } catch (e) {
      _logger.fine('consumePendingSend skipped: $e');
    }
    return false;
  }

  Future<void> playMessageAlertSound() async {
    if (!Platform.isWindows) return;
    try {
      await _channel.invokeMethod<void>('playMessageAlertSound');
    } catch (e) {
      _logger.fine('playMessageAlertSound failed: $e');
    }
  }

  void setClipboardChangedCallback(DesktopClipboardChangedCallback? callback) {
    _clipboardChangedCallback = callback;
  }

  Future<bool> setClipboardText({
    required String text,
    bool isSensitive = false,
  }) async {
    if (!Platform.isWindows) return false;
    try {
      return await _channel.invokeMethod<bool>('setClipboardText', {
            'text': text,
            'isSensitive': isSensitive,
          }) ??
          false;
    } catch (e) {
      _logger.fine('setClipboardText failed: $e');
      return false;
    }
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onSendFiles') {
      final request = _parseChannelPayload(call.arguments);
      if (request != null && !request.isEmpty) {
        await dispatchSendRequest(request);
      }
    } else if (call.method == 'onClipboardChanged' && call.arguments is Map) {
      final map = call.arguments as Map;
      final text = map['text'] as String? ?? '';
      final isSensitive = map['isSensitive'] == true;
      if (text.isNotEmpty) {
        _clipboardChangedCallback?.call(text, isSensitive);
      }
    }
    return null;
  }

  DesktopSendRequest? _parseChannelPayload(dynamic raw) {
    if (raw is! Map) return null;
    final target = (raw['targetFingerprint'] as String? ?? '').trim();
    final rawList = raw['paths'];
    if (rawList is! List) return null;
    final paths = deduplicateDesktopPaths(rawList.whereType<String>());
    if (paths.isEmpty) return null;
    return DesktopSendRequest(targetFingerprint: target, paths: paths);
  }

  Future<void> dispatchSendRequest(DesktopSendRequest request) async {
    final ref = _ref;
    if (ref == null || request.isEmpty) return;

    final filePaths = <String>[];
    final dirPaths = <String>[];
    for (final p in request.paths) {
      if (Directory(p).existsSync()) {
        dirPaths.add(p);
      } else if (File(p).existsSync()) {
        filePaths.add(p);
      }
    }
    if (filePaths.isEmpty && dirPaths.isEmpty) {
      return;
    }

    unawaited(showFromTray());
    ref.redux(homePageControllerProvider).dispatch(ChangeTabAction(HomeTab.chat));

    if (request.actionType == DesktopSendActionType.quickShare) {
      final cb = onQuickShareRequested;
      if (cb != null) {
        await cb([...filePaths, ...dirPaths]);
        return;
      }
    }

    final payload = DroppedChatPayload(
      filePaths: filePaths,
      directoryPaths: dirPaths,
    );

    if (request.actionType == DesktopSendActionType.peer) {
      final targetDevice = resolveTargetDevice(ref, request.targetFingerprint);
      if (targetDevice != null) {
        await ref.notifier(chatProvider).selectPeer(
              targetDevice.fingerprint,
              onlineDevice: targetDevice,
            );
        await ref.notifier(chatProvider).sendDroppedPayload(
              target: targetDevice,
              payload: payload,
            );
        return;
      }
    }

    // Picker mode or target device currently offline: hand off to ChatTab selector.
    ref.notifier(chatProvider).setPendingSharePayload(payload);
  }

  static Device? resolveTargetDevice(Ref ref, String targetFingerprint) {
    final normFp = targetFingerprint.trim().toUpperCase();
    if (normFp.isEmpty) return null;

    final onlineMap = ref.read(nearbyDevicesProvider).devices;
    for (final entry in onlineMap.entries) {
      if (entry.key.toUpperCase() == normFp) {
        return entry.value;
      }
    }

    final chatPeers = ref.read(chatProvider).peers;
    ChatPeer? matchedPeer;
    for (final entry in chatPeers.entries) {
      if (entry.key.toUpperCase() == normFp) {
        matchedPeer = entry.value;
        break;
      }
    }

    if (matchedPeer != null && matchedPeer.lastIp != null && matchedPeer.lastIp!.isNotEmpty) {
      final peerPort = matchedPeer.lastPort ?? defaultPort;
      return Device(
        signalingId: null,
        ip: matchedPeer.lastIp,
        version: protocolVersion,
        port: peerPort,
        https: true,
        fingerprint: matchedPeer.fingerprint,
        alias: matchedPeer.alias,
        deviceModel: matchedPeer.deviceModel,
        deviceType: DeviceType.values.firstWhere(
          (d) => d.name == matchedPeer!.deviceType,
          orElse: () => DeviceType.desktop,
        ),
        download: false,
        channels: [
          HttpChannel(
            host: matchedPeer.lastIp!,
            port: peerPort,
            https: true,
          ),
        ],
      );
    }

    return null;
  }
}
