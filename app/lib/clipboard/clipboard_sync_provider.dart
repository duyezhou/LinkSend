import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/clipboard/clipboard_history_store.dart';
import 'package:localsend_app/clipboard/clipboard_privacy.dart';
import 'package:localsend_app/desktop/desktop_ipc_bridge.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/provider/security_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/remote/remote_client.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:localsend_app/remote/remote_provider.dart';
import 'package:localsend_app/util/native/android_native_bridge.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:logging/logging.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:uuid/uuid.dart';

final _logger = Logger('ClipboardSyncService');
const _uuid = Uuid();

class ClipboardSyncState {
  final bool syncEnabled;
  final bool historyEnabled;
  final bool syncPasswords;
  final List<ClipboardHistoryEntry> history;

  const ClipboardSyncState({
    this.syncEnabled = true,
    this.historyEnabled = false,
    this.syncPasswords = false,
    this.history = const [],
  });

  ClipboardSyncState copyWith({
    bool? syncEnabled,
    bool? historyEnabled,
    bool? syncPasswords,
    List<ClipboardHistoryEntry>? history,
  }) {
    return ClipboardSyncState(
      syncEnabled: syncEnabled ?? this.syncEnabled,
      historyEnabled: historyEnabled ?? this.historyEnabled,
      syncPasswords: syncPasswords ?? this.syncPasswords,
      history: history ?? this.history,
    );
  }
}

final clipboardSyncProvider = NotifierProvider<ClipboardSyncService, ClipboardSyncState>((ref) {
  return ClipboardSyncService(
    historyStore: ClipboardHistoryStore(),
  );
});

typedef ClipboardSyncResult = ({int deliveredCount, String? blockedReason});

typedef ClipboardBroadcastFn = Future<int> Function({
  required String text,
  required bool isSensitive,
});

typedef ClipboardApplyLocalFn = Future<bool> Function({
  required String text,
  required bool isSensitive,
});

class ClipboardSyncService extends Notifier<ClipboardSyncState> {
  static const Duration _echoWindow = Duration(seconds: 5);
  static const Duration _pendingTtl = Duration(minutes: 2);
  static const String _syncPath = '/api/unidesk/v1/clipboard-sync';

  final ClipboardHistoryStore _historyStore;
  final ClipboardBroadcastFn? _broadcastOverride;
  final ClipboardApplyLocalFn? _applyLocalOverride;
  final DateTime Function() _now;

  bool _initialized = false;
  bool _flushingPending = false;
  String? _lastRemoteAppliedHash;
  DateTime? _lastRemoteAppliedAt;
  String? _lastDeliveredHash;
  ({String text, bool isSensitive, String hash, DateTime capturedAt})? _pendingLocalClipboard;

  ClipboardSyncService({
    required ClipboardHistoryStore historyStore,
    @visibleForTesting ClipboardBroadcastFn? broadcastOverride,
    @visibleForTesting ClipboardApplyLocalFn? applyLocalOverride,
    @visibleForTesting DateTime Function()? now,
  })  : _historyStore = historyStore,
        _broadcastOverride = broadcastOverride,
        _applyLocalOverride = applyLocalOverride,
        _now = now ?? DateTime.now;

  @override
  ClipboardSyncState init() {
    final persistence = ref.read(persistenceProvider);
    return ClipboardSyncState(
      syncEnabled: persistence.getClipboardSyncEnabled(),
      historyEnabled: persistence.getClipboardHistoryEnabled(),
      syncPasswords: persistence.getClipboardSyncPasswords(),
    );
  }

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    if (state.historyEnabled) {
      final loaded = await _historyStore.load();
      state = state.copyWith(history: loaded);
    }

    ref.notifier(remoteProvider).setRemoteClipboardCallback(handleRemoteClipboard);

    if (Platform.isWindows) {
      DesktopIpcBridge.instance.setClipboardChangedCallback(
        (text, isSensitive) => unawaited(handleLocalClipboardChange(text: text, isSensitive: isSensitive)),
      );
    } else if (Platform.isAndroid) {
      AndroidNativeBridge.instance.setClipboardChangedCallback(
        (text, isSensitive, {force = false}) => handleLocalClipboardChange(
          text: text,
          isSensitive: isSensitive,
          force: force,
        ),
      );
    }
  }

  Future<void> setSyncEnabled(bool enabled) async {
    await ref.read(persistenceProvider).setClipboardSyncEnabled(enabled);
    state = state.copyWith(syncEnabled: enabled);
  }

  Future<void> setSyncPasswords(bool enabled) async {
    await ref.read(persistenceProvider).setClipboardSyncPasswords(enabled);
    state = state.copyWith(syncPasswords: enabled);
  }

  Future<void> setHistoryEnabled(bool enabled) async {
    await ref.read(persistenceProvider).setClipboardHistoryEnabled(enabled);
    if (enabled) {
      final loaded = await _historyStore.load();
      state = state.copyWith(historyEnabled: true, history: loaded);
    } else {
      state = state.copyWith(historyEnabled: false);
    }
  }

  Future<void> clearHistory() async {
    await _historyStore.clear();
    state = state.copyWith(history: const []);
  }

  String _hashText(String text) => sha256.convert(utf8.encode(text)).toString();

  bool _isWithinEchoWindow(String hash, String? prevHash, DateTime? prevAt) {
    if (prevHash == null || prevAt == null || hash != prevHash) {
      return false;
    }
    return _now().difference(prevAt) <= _echoWindow;
  }

  Future<ClipboardSyncResult> handleLocalClipboardChange({
    required String text,
    required bool isSensitive,
    bool force = false,
  }) async {
    if (text.trim().isEmpty) {
      return (deliveredCount: 0, blockedReason: 'empty');
    }
    final hash = _hashText(text);
    if (!force && (_isWithinEchoWindow(hash, _lastRemoteAppliedHash, _lastRemoteAppliedAt) || hash == _lastRemoteAppliedHash)) {
      return (deliveredCount: 0, blockedReason: 'echo');
    }
    if (!force && hash == _lastDeliveredHash) {
      return (deliveredCount: 0, blockedReason: 'already_synced');
    }

    final alreadyTopHistory = state.history.isNotEmpty && state.history.first.text == text;
    if (!alreadyTopHistory &&
        shouldSaveToClipboardHistory(
          text: text,
          isSensitive: isSensitive,
          historyEnabled: state.historyEnabled,
        )) {
      final entry = ClipboardHistoryEntry(
        id: _uuid.v4(),
        text: text,
        sourceAlias: '本机',
        isRemote: false,
        createdAt: _now().toUtc(),
      );
      final updated = await _historyStore.addEntry(entry);
      state = state.copyWith(history: updated);
    }

    if (!state.syncEnabled) {
      return (deliveredCount: 0, blockedReason: 'disabled');
    }
    if (!shouldSyncClipboardContent(
      text: text,
      isSensitive: isSensitive,
      syncPasswords: state.syncPasswords,
    )) {
      return (deliveredCount: 0, blockedReason: 'sensitive_blocked');
    }

    final broadcaster = _broadcastOverride ?? _broadcastToOnlinePairedPeers;
    final delivered = await broadcaster(text: text, isSensitive: isSensitive);
    if (delivered > 0) {
      _lastDeliveredHash = hash;
      if (_pendingLocalClipboard?.hash == hash) {
        _pendingLocalClipboard = null;
      }
    } else {
      _pendingLocalClipboard = (
        text: text,
        isSensitive: isSensitive,
        hash: hash,
        capturedAt: _now(),
      );
    }
    return (deliveredCount: delivered, blockedReason: null);
  }

  Future<void> onPeerDeviceOnline(Device device) async {
    final pending = _pendingLocalClipboard;
    if (pending == null || _flushingPending || !state.syncEnabled) return;
    if (_now().difference(pending.capturedAt) > _pendingTtl) {
      _pendingLocalClipboard = null;
      return;
    }
    if (!shouldSyncClipboardContent(
      text: pending.text,
      isSensitive: pending.isSensitive,
      syncPasswords: state.syncPasswords,
    )) {
      _pendingLocalClipboard = null;
      return;
    }
    if (_broadcastOverride == null) {
      final normFp = device.fingerprint.toUpperCase();
      final myFp = ref.read(securityProvider).certificateHash.toUpperCase();
      if (normFp == myFp) return;
      final peers = ref.read(chatProvider).peers;
      final peer = peers[normFp] ?? peers[device.fingerprint];
      if (peer == null || !peer.trusted || (peer.pairToken ?? '').isEmpty) return;
    }

    _flushingPending = true;
    try {
      final broadcaster = _broadcastOverride ?? _broadcastToOnlinePairedPeers;
      final delivered = await broadcaster(text: pending.text, isSensitive: pending.isSensitive);
      if (delivered > 0) {
        _lastDeliveredHash = pending.hash;
        if (_pendingLocalClipboard?.hash == pending.hash) {
          _pendingLocalClipboard = null;
        }
      }
    } finally {
      _flushingPending = false;
    }
  }

  Future<void> handleRemoteClipboard({
    required String senderFingerprint,
    required String senderAlias,
    required String text,
    required bool isSensitive,
  }) async {
    if (!state.syncEnabled) return;
    if (!shouldSyncClipboardContent(
      text: text,
      isSensitive: isSensitive,
      syncPasswords: state.syncPasswords,
    )) {
      return;
    }

    final hash = _hashText(text);
    _lastRemoteAppliedHash = hash;
    _lastRemoteAppliedAt = _now();

    final applyFn = _applyLocalOverride ?? _applyToLocalClipboard;
    await applyFn(text: text, isSensitive: isSensitive);

    if (shouldSaveToClipboardHistory(
      text: text,
      isSensitive: isSensitive,
      historyEnabled: state.historyEnabled,
    )) {
      final entry = ClipboardHistoryEntry(
        id: _uuid.v4(),
        text: text,
        sourceAlias: senderAlias,
        isRemote: true,
        createdAt: _now().toUtc(),
      );
      final updated = await _historyStore.addEntry(entry);
      state = state.copyWith(history: updated);
    }
  }

  Future<bool> _applyToLocalClipboard({
    required String text,
    required bool isSensitive,
  }) async {
    if (Platform.isWindows) {
      return DesktopIpcBridge.instance.setClipboardText(text: text, isSensitive: isSensitive);
    }
    if (Platform.isAndroid) {
      return AndroidNativeBridge.instance.setClipboardText(text: text, isSensitive: isSensitive);
    }
    return false;
  }

  Future<int> _broadcastToOnlinePairedPeers({
    required String text,
    required bool isSensitive,
  }) async {
    final onlineDevices = ref.read(nearbyDevicesProvider).devices;
    final peers = ref.read(chatProvider).peers;
    final myFp = ref.read(securityProvider).certificateHash.toUpperCase();
    final myAlias = ref.read(settingsProvider).alias;

    final targets = <({String host, int port, String fp, String pairToken})>[];
    final seenFps = <String>{};
    for (final device in onlineDevices.values) {
      final ip = device.ip;
      if (ip == null || ip.isEmpty) continue;
      final normFp = device.fingerprint.toUpperCase();
      if (normFp == myFp || seenFps.contains(normFp)) continue;
      final peer = peers[normFp] ?? peers[device.fingerprint];
      if (peer == null || !peer.trusted) continue;
      final token = peer.pairToken;
      if (token == null || token.isEmpty) continue;
      seenFps.add(normFp);
      targets.add((
        host: ip,
        port: peer.remotePort > 0 ? peer.remotePort : kDefaultRemotePort,
        fp: normFp,
        pairToken: token,
      ));
    }

    // Fallback to each trusted peer's last known IP when LAN discovery has not finished yet.
    for (final peer in peers.values) {
      if (!peer.trusted) continue;
      final normFp = peer.fingerprint.toUpperCase();
      if (normFp == myFp || seenFps.contains(normFp)) continue;
      final token = peer.pairToken;
      final lastIp = peer.lastIp?.trim();
      if (token == null || token.isEmpty || lastIp == null || lastIp.isEmpty) continue;
      seenFps.add(normFp);
      targets.add((
        host: lastIp,
        port: peer.remotePort > 0 ? peer.remotePort : kDefaultRemotePort,
        fp: normFp,
        pairToken: token,
      ));
    }

    if (targets.isEmpty) return 0;

    final results = await Future.wait(
      targets.map(
        (t) => _postClipboardToPeer(
          host: t.host,
          port: t.port,
          peerFingerprint: t.fp,
          myFingerprint: myFp,
          pairToken: t.pairToken,
          senderAlias: myAlias,
          text: text,
          isSensitive: isSensitive,
        ),
      ),
    );
    return results.where((ok) => ok).length;
  }

  Future<bool> _postClipboardToPeer({
    required String host,
    required int port,
    required String peerFingerprint,
    required String myFingerprint,
    required String pairToken,
    required String senderAlias,
    required String text,
    required bool isSensitive,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 3);
    client.badCertificateCallback = (X509Certificate cert, String h, int p) {
      final actualFp = sha256.convert(cert.der).toString().toUpperCase();
      return constantTimeEquals(actualFp, peerFingerprint);
    };
    try {
      final ts = _now().millisecondsSinceEpoch ~/ 1000;
      final sig = computeRemoteAuthHmac(
        pairToken: pairToken,
        clientFingerprint: myFingerprint,
        serverFingerprint: peerFingerprint,
        timestampSec: ts,
        path: _syncPath,
      );
      final uri = Uri.parse('https://${formatUrlHost(host)}:$port$_syncPath');
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.headers.set('x-unidesk-fp', myFingerprint);
      req.headers.set('x-unidesk-ts', ts.toString());
      req.headers.set('x-unidesk-sig', sig);
      req.write(
        jsonEncode({
          'text': text,
          'isSensitive': isSensitive,
          'senderAlias': senderAlias,
        }),
      );
      final res = await req.close().timeout(const Duration(seconds: 3));
      await res.drain<void>();
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (e) {
      _logger.fine('Clipboard sync POST to $host:$port failed: $e');
      return false;
    } finally {
      client.close(force: true);
    }
  }
}
