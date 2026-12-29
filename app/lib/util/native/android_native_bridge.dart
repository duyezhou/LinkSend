import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/desktop/desktop_ipc_bridge.dart';
import 'package:localsend_app/pages/home_page.dart';
import 'package:localsend_app/pages/home_page_controller.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/network/scan_facade.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/refena_flutter.dart';

final _logger = Logger('AndroidNativeBridge');

typedef AutoPhotoCapturedCallback = void Function(String path);
typedef ClipboardChangedCallback = Future<({int deliveredCount, String? blockedReason})> Function(
  String text,
  bool isSensitive, {
  bool force,
});

class AndroidNativeBridge {
  AndroidNativeBridge._();

  static final AndroidNativeBridge instance = AndroidNativeBridge._();
  static const MethodChannel _channel = MethodChannel('org.localsend.linksend/android_native');
  static const Duration _progressThrottle = Duration(milliseconds: 300);

  bool _initialized = false;
  Ref? _ref;
  int _activeTransferCount = 0;
  DateTime? _lastProgressPush;
  int _lastProgressPercent = -1;
  AutoPhotoCapturedCallback? _autoPhotoCallback;
  void Function()? _autoPhotoStoppedCallback;
  void Function()? _recentDownloadsChangedCallback;
  ClipboardChangedCallback? _clipboardChangedCallback;

  @visibleForTesting
  bool? debugOverrideIsAndroid;

  bool get _isAndroid => debugOverrideIsAndroid ?? Platform.isAndroid;

  @visibleForTesting
  int get debugActiveTransferCount => _activeTransferCount;

  @visibleForTesting
  void debugReset({Ref? ref}) {
    _ref = ref;
    _activeTransferCount = 0;
    _lastProgressPush = null;
    _lastProgressPercent = -1;
    debugOverrideIsAndroid = null;
  }

  @visibleForTesting
  Future<void> debugHandleDirectSharePayload(dynamic raw) => _handleDirectSharePayload(raw);

  Future<void> initialize(Ref ref) async {
    if (!_isAndroid) return;
    _ref = ref;

    if (!_initialized) {
      _initialized = true;
      _channel.setMethodCallHandler(_handleNativeCall);
    }

    try {
      final pendingShares = await _channel.invokeMethod<List<dynamic>>('consumePendingDirectShare');
      if (pendingShares != null) {
        for (final item in pendingShares) {
          await _handleDirectSharePayload(item);
        }
      }
    } catch (e) {
      _logger.fine('consumePendingDirectShare skipped: $e');
    }

    try {
      final pendingClips = await _channel.invokeMethod<List<dynamic>>('consumePendingClipboardPayloads');
      if (pendingClips != null) {
        for (final item in pendingClips) {
          await _handleClipboardQuickSend(item);
        }
      }
    } catch (e) {
      _logger.fine('consumePendingClipboardPayloads skipped: $e');
    }

    try {
      final pendingSync = await _channel.invokeMethod<Map<dynamic, dynamic>>('consumePendingClipboardSync');
      if (pendingSync != null) {
        await _handleClipboardSyncPayload(pendingSync);
      }
    } catch (e) {
      _logger.fine('consumePendingClipboardSync skipped: $e');
    }
  }

  void beginTransfer(String title) {
    if (!_isAndroid) return;
    _activeTransferCount++;
    _lastProgressPush = DateTime.now();
    _lastProgressPercent = -1;
    unawaited(
      _channel
          .invokeMethod<void>('startTransferService', {
            'title': title,
            'progress': -1,
          })
          .catchError((Object e) {
            _logger.fine('startTransferService failed: $e');
          }),
    );
  }

  void reportTransferProgress(String title, double progress) {
    if (!_isAndroid || _activeTransferCount <= 0) return;
    final percent = (progress.clamp(0.0, 1.0) * 100).round();
    final now = DateTime.now();
    final elapsed = _lastProgressPush == null ? _progressThrottle : now.difference(_lastProgressPush!);
    if (elapsed < _progressThrottle && !(percent >= 100 && _lastProgressPercent < 100)) {
      return;
    }
    if (percent == _lastProgressPercent && elapsed < const Duration(seconds: 2)) {
      return;
    }
    _lastProgressPush = now;
    _lastProgressPercent = percent;
    unawaited(
      _channel
          .invokeMethod<void>('updateTransferProgress', {
            'title': title,
            'progress': percent,
          })
          .catchError((Object e) {
            _logger.fine('updateTransferProgress failed: $e');
          }),
    );
  }

  /// Adopts a foreground service already started natively by `ShareProxyActivity`
  /// or `ClipboardGrabActivity` into the Dart ref-count so overlapping transfers
  /// never stop each other prematurely.
  void _adoptPrestartedTransfer() {
    if (!_isAndroid) return;
    _activeTransferCount++;
  }

  void endTransfer() {
    if (!_isAndroid) return;
    if (_activeTransferCount > 0) {
      _activeTransferCount--;
    }
    if (_activeTransferCount == 0) {
      _lastProgressPush = null;
      _lastProgressPercent = -1;
      unawaited(
        _channel.invokeMethod<void>('stopTransferService').catchError((Object e) {
          _logger.fine('stopTransferService failed: $e');
        }),
      );
    }
  }

  Future<void> syncDirectShareShortcuts(List<({String fingerprint, String alias})> peers) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('syncDirectShareShortcuts', {
        'peers': peers
            .take(4)
            .map(
              (p) => {
                'fingerprint': p.fingerprint,
                'alias': p.alias,
              },
            )
            .toList(),
      });
    } catch (e) {
      _logger.fine('syncDirectShareShortcuts failed: $e');
    }
  }

  void setAutoPhotoCallback(AutoPhotoCapturedCallback? callback) {
    _autoPhotoCallback = callback;
  }

  void setAutoPhotoStoppedCallback(void Function()? callback) {
    _autoPhotoStoppedCallback = callback;
  }

  Future<bool> startPhotoSync() async {
    if (!Platform.isAndroid) return false;
    try {
      final started = await _channel.invokeMethod<bool>('startPhotoSync');
      return started ?? false;
    } catch (e) {
      _logger.warning('startPhotoSync failed', e);
      return false;
    }
  }

  Future<void> stopPhotoSync() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stopPhotoSync');
    } catch (e) {
      _logger.fine('stopPhotoSync failed: $e');
    }
  }

  Future<void> triggerMessageAlert({
    required bool sound,
    required bool vibrate,
  }) async {
    if (!_isAndroid || (!sound && !vibrate)) return;
    try {
      await _channel.invokeMethod<void>('triggerMessageAlert', {
        'sound': sound,
        'vibrate': vibrate,
      });
    } catch (e) {
      _logger.fine('triggerMessageAlert failed: $e');
    }
  }

  void setRecentDownloadsChangedCallback(void Function()? callback) {
    _recentDownloadsChangedCallback = callback;
  }

  Future<bool> hasAllFilesPermission() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('hasAllFilesPermission') ?? false;
    } catch (e) {
      _logger.fine('hasAllFilesPermission failed: $e');
      return false;
    }
  }

  Future<bool> openAllFilesPermissionSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openAllFilesPermissionSettings') ?? false;
    } catch (e) {
      _logger.fine('openAllFilesPermissionSettings failed: $e');
      return false;
    }
  }

  Future<List<Map<dynamic, dynamic>>> listRecentDownloadedFiles({
    int maxAgeDays = 7,
    int limit = 50,
  }) async {
    if (!Platform.isAndroid) return const [];
    try {
      final raw = await _channel.invokeMethod<List<dynamic>>('listRecentDownloadedFiles', {
        'maxAgeDays': maxAgeDays,
        'limit': limit,
      });
      if (raw == null) return const [];
      return raw.whereType<Map<dynamic, dynamic>>().toList();
    } catch (e) {
      _logger.fine('listRecentDownloadedFiles failed: $e');
      return const [];
    }
  }

  Future<void> startRecentDownloadsWatch() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('startRecentDownloadsWatch');
    } catch (e) {
      _logger.fine('startRecentDownloadsWatch failed: $e');
    }
  }

  Future<void> stopRecentDownloadsWatch() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stopRecentDownloadsWatch');
    } catch (e) {
      _logger.fine('stopRecentDownloadsWatch failed: $e');
    }
  }

  void setClipboardChangedCallback(ClipboardChangedCallback? callback) {
    _clipboardChangedCallback = callback;
  }

  Future<bool> setClipboardText({
    required String text,
    bool isSensitive = false,
  }) async {
    if (!_isAndroid) return false;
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
    switch (call.method) {
      case 'onDirectShare':
        await _handleDirectSharePayload(call.arguments);
      case 'onClipboardQuickSend':
        await _handleClipboardQuickSend(call.arguments);
      case 'onKeepAliveSmartScan':
        final ref = _ref;
        if (ref != null) {
          unawaited(ref.global.dispatchAsync(StartSmartScan()));
        }
      case 'onAutoPhotoCaptured':
        if (call.arguments is Map) {
          final path = ((call.arguments as Map)['path'] as String? ?? '').trim();
          if (path.isNotEmpty) {
            _autoPhotoCallback?.call(path);
          }
        }
      case 'onAutoPhotoStopped':
        _autoPhotoStoppedCallback?.call();
      case 'onRecentDownloadsChanged':
        _recentDownloadsChangedCallback?.call();
      case 'onClipboardChanged':
        if (call.arguments is Map) {
          await _handleClipboardSyncPayload(call.arguments as Map);
        }
    }
    return null;
  }

  Future<void> _handleClipboardSyncPayload(Map<dynamic, dynamic> map) async {
    final text = map['text'] as String? ?? '';
    final isSensitive = map['isSensitive'] == true;
    final force = map['force'] == true;
    final fromQuickTile = map['fromQuickTile'] == true;
    if (text.isEmpty) return;
    final cb = _clipboardChangedCallback;
    if (cb == null) return;
    final res = await cb(text, isSensitive, force: force);
    if (!fromQuickTile) return;
    if (res.deliveredCount > 0) {
      await _showFeedback(
        title: '剪贴板已同步',
        message: '已同步到电脑剪贴板',
        isError: false,
      );
    } else if (res.blockedReason == 'sensitive_blocked') {
      await _showFeedback(
        title: '已拦截密码',
        message: '密码默认不同步，可在设置中开启',
        isError: false,
      );
    } else if (res.blockedReason == 'disabled') {
      await _showFeedback(
        title: '剪贴板同步已关闭',
        message: '请先在 LinkSend 设置中开启剪贴板同步',
        isError: false,
      );
    } else {
      await _showFeedback(
        title: '同步失败',
        message: '未连接到配对电脑，请确认在同一局域网',
        isError: true,
      );
    }
  }

  Future<void> _handleDirectSharePayload(dynamic raw) async {
    final ref = _ref;
    if (ref == null || raw is! Map) return;

    final prestartedFgs = raw['prestartedFgs'] == true;
    final targetFp = (raw['targetFingerprint'] as String? ?? '').trim();
    final files = _extractExistingFiles(raw['files']);
    final text = (raw['text'] as String? ?? '').trim();

    if (prestartedFgs) {
      _adoptPrestartedTransfer();
    }
    try {
      if (files.isEmpty && text.isEmpty) return;

      final target = targetFp.isNotEmpty ? DesktopIpcBridge.resolveTargetDevice(ref, targetFp) : null;
      if (target != null) {
        final result = await _sendSilently(ref, target, files, text);
        if (result.ok) {
          await _showFeedback(
            title: '发送成功',
            message: '已发送给 ${target.alias}',
            isError: false,
          );
        } else {
          final reason = result.errorMessage;
          await _showFeedback(
            title: '发送给 ${target.alias} 失败',
            message: reason != null && reason.isNotEmpty
                ? '发送给 ${target.alias} 失败：$reason'
                : '发送给 ${target.alias} 失败，请检查网络连接或在 LinkSend 中重试',
            isError: true,
          );
        }
        return;
      }

      final payload = DroppedChatPayload(
        filePaths: files,
        text: text.isNotEmpty ? text : null,
      );
      ref.notifier(chatProvider).setPendingSharePayload(payload);
      ref.redux(homePageControllerProvider).dispatch(ChangeTabAction(HomeTab.chat));
      await _bringToFront();
      await _showFeedback(
        title: '未找到目标设备',
        message: '目标设备暂不在线，请在 LinkSend 中选择接收设备',
        isError: true,
      );
    } finally {
      if (prestartedFgs) {
        endTransfer();
      }
    }
  }

  Future<void> _handleClipboardQuickSend(dynamic raw) async {
    final ref = _ref;
    if (ref == null || raw is! Map) return;

    final prestartedFgs = raw['prestartedFgs'] == true;
    final files = _extractExistingFiles(raw['files']);
    final text = (raw['text'] as String? ?? '').trim();

    if (prestartedFgs) {
      _adoptPrestartedTransfer();
    }
    try {
      if (files.isEmpty && text.isEmpty) return;

      final target = resolveQuickSendTarget(ref);
      if (target != null) {
        final result = await _sendSilently(ref, target, files, text);
        if (result.ok) {
          await _showFeedback(
            title: '发送成功',
            message: '已发送剪贴板内容给 ${target.alias}',
            isError: false,
          );
        } else {
          final reason = result.errorMessage;
          await _showFeedback(
            title: '剪贴板发送失败',
            message: reason != null && reason.isNotEmpty
                ? '发送给 ${target.alias} 失败：$reason'
                : '发送给 ${target.alias} 失败，请检查网络连接或在 LinkSend 中重试',
            isError: true,
          );
        }
        return;
      }

      final payload = DroppedChatPayload(
        filePaths: files,
        text: text.isNotEmpty ? text : null,
      );
      ref.notifier(chatProvider).setPendingSharePayload(payload);
      ref.redux(homePageControllerProvider).dispatch(ChangeTabAction(HomeTab.chat));
      await _bringToFront();
      await _showFeedback(
        title: '未找到默认发送设备',
        message: '目标设备暂不在线，请在 LinkSend 中选择接收设备',
        isError: true,
      );
    } finally {
      if (prestartedFgs) {
        endTransfer();
      }
    }
  }

  Future<({bool ok, String? errorMessage})> _sendSilently(
    Ref ref,
    Device target,
    List<String> files,
    String text,
  ) async {
    final chat = ref.notifier(chatProvider);
    final fpKey = target.fingerprint.toUpperCase();
    final beforeMessages = ref.read(chatProvider).messagesByPeer[fpKey] ?? const [];
    final beforeIds = {for (final m in beforeMessages) m.id};

    try {
      if (files.isNotEmpty) {
        await chat.sendDroppedPayload(
          target: target,
          payload: DroppedChatPayload(
            filePaths: files,
            text: text.isNotEmpty ? text : null,
          ),
        );
      } else if (text.isNotEmpty) {
        await chat.sendTextOrLink(target: target, rawText: text);
      }
    } catch (e) {
      _logger.warning('_sendSilently failed', e);
      return (ok: false, errorMessage: '发送异常，请检查网络后重试');
    }

    final afterMessages = ref.read(chatProvider).messagesByPeer[fpKey] ?? const [];
    final added = afterMessages.where((m) => !beforeIds.contains(m.id)).toList();
    if (added.isEmpty) {
      return (ok: false, errorMessage: '无可发送内容或文件已失效');
    }
    for (final msg in added) {
      if (msg.status == ChatMessageStatus.failed) {
        return (ok: false, errorMessage: msg.errorMessage);
      }
    }
    return (ok: true, errorMessage: null);
  }

  Future<void> _showFeedback({
    required String title,
    required String message,
    required bool isError,
  }) async {
    try {
      await _channel.invokeMethod<void>('showQuickSendFeedback', {
        'title': title,
        'message': message,
        'isError': isError,
      });
    } catch (e) {
      _logger.fine('showQuickSendFeedback failed: $e');
    }
  }

  Future<void> _bringToFront() async {
    try {
      await _channel.invokeMethod<void>('bringToFront');
    } catch (e) {
      _logger.fine('bringToFront failed: $e');
    }
  }

  List<String> _extractExistingFiles(dynamic rawFiles) {
    if (rawFiles is! List) return const [];
    final out = <String>[];
    for (final entry in rawFiles) {
      if (entry is String && entry.trim().isNotEmpty && File(entry).existsSync()) {
        out.add(entry);
      }
    }
    return out;
  }

  /// Resolves the default Quick Send target device:
  /// 1. User-configured default peer fingerprint (if set and reachable/known).
  /// 2. Most recently interacted trusted desktop/laptop peer.
  /// 3. Most recently interacted trusted peer of any device type.
  /// 4. Any currently discovered desktop device on LAN.
  static Device? resolveQuickSendTarget(Ref ref) {
    final configuredFp = (ref.read(persistenceProvider).getQuickSendTargetFingerprint() ?? '').trim();
    if (configuredFp.isNotEmpty) {
      final configured = DesktopIpcBridge.resolveTargetDevice(ref, configuredFp);
      if (configured != null) {
        return configured;
      }
    }

    final chatPeers = ref.read(chatProvider).peers.values.where((p) => p.trusted).toList()
      ..sort((a, b) {
        final at = a.lastMessageAt?.millisecondsSinceEpoch ?? 0;
        final bt = b.lastMessageAt?.millisecondsSinceEpoch ?? 0;
        if (at != bt) return bt.compareTo(at);
        if (a.favorite != b.favorite) return a.favorite ? -1 : 1;
        return a.alias.toLowerCase().compareTo(b.alias.toLowerCase());
      });

    for (final peer in chatPeers) {
      if (peer.deviceType == DeviceType.desktop.name) {
        final dev = DesktopIpcBridge.resolveTargetDevice(ref, peer.fingerprint);
        if (dev != null) return dev;
      }
    }

    for (final peer in chatPeers) {
      final dev = DesktopIpcBridge.resolveTargetDevice(ref, peer.fingerprint);
      if (dev != null) return dev;
    }

    final nearby = ref.read(nearbyDevicesProvider).devices.values;
    for (final dev in nearby) {
      if (dev.deviceType == DeviceType.desktop) {
        return dev;
      }
    }
    return nearby.firstOrNull;
  }
}
