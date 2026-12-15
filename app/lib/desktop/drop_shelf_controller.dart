import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/desktop/desktop_ipc_bridge.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/persistence_provider.dart';
import 'package:localsend_app/util/native/tray_helper.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

final _logger = Logger('DropShelfController');

const String kDropShelfEdgeRight = 'right';
const String kDropShelfEdgeLeft = 'left';

class DropShelfController {
  DropShelfController._();

  static final DropShelfController instance = DropShelfController._();
  static const MethodChannel _channel = MethodChannel('org.localsend.linksend/drop_shelf');

  static const Set<String> _imageExtensions = {
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.gif',
    '.bmp',
    '.avif',
    '.ico',
  };

  bool _initialized = false;
  Ref? _ref;
  Timer? _syncTimer;
  String _lastDevicesSignature = '';
  QuickSharePathsCallback? onQuickShareRequested;

  Future<void> initialize(Ref ref) async {
    if (!Platform.isWindows) return;
    _ref = ref;

    if (!_initialized) {
      _initialized = true;
      _channel.setMethodCallHandler(_handleNativeCall);
    }

    final persistence = ref.read(persistenceProvider);
    final enabled = persistence.getEnableDropShelf();
    final edge = persistence.getDropShelfEdge();

    await _safeInvoke('setEdge', edge == kDropShelfEdgeLeft ? 1 : 0);
    await syncDevices(force: true);
    await _safeInvoke('setEnabled', enabled);

    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(syncDevices());
    });
  }

  Future<void> setEnabled(bool enabled) async {
    if (!Platform.isWindows) return;
    final ref = _ref;
    if (ref != null) {
      await ref.read(persistenceProvider).setEnableDropShelf(enabled);
    }
    await _safeInvoke('setEnabled', enabled);
    if (enabled) {
      await syncDevices(force: true);
    }
  }

  Future<void> setEdge(String edge) async {
    if (!Platform.isWindows) return;
    final normalized = edge == kDropShelfEdgeLeft ? kDropShelfEdgeLeft : kDropShelfEdgeRight;
    final ref = _ref;
    if (ref != null) {
      await ref.read(persistenceProvider).setDropShelfEdge(normalized);
    }
    await _safeInvoke('setEdge', normalized == kDropShelfEdgeLeft ? 1 : 0);
  }

  Future<void> syncDevices({bool force = false}) async {
    if (!Platform.isWindows) return;
    final ref = _ref;
    if (ref == null) return;

    final chatState = ref.read(chatProvider);
    final onlineMap = ref.read(nearbyDevicesProvider).devices;

    final candidates = <Map<String, dynamic>>[];
    final added = <String>{};

    // Prioritize trusted peers: online first, then favorite, then most recently active.
    final trustedPeers = chatState.peers.values.where((peer) => peer.trusted).toList()
      ..sort((a, b) {
        final aOnline = onlineMap.containsKey(a.fingerprint);
        final bOnline = onlineMap.containsKey(b.fingerprint);
        if (aOnline != bOnline) return aOnline ? -1 : 1;
        if (a.favorite != b.favorite) return a.favorite ? -1 : 1;
        final at = a.lastMessageAt?.millisecondsSinceEpoch ?? 0;
        final bt = b.lastMessageAt?.millisecondsSinceEpoch ?? 0;
        if (at != bt) return bt.compareTo(at);
        return a.alias.toLowerCase().compareTo(b.alias.toLowerCase());
      });

    for (final peer in trustedPeers) {
      if (candidates.length >= 4) break;
      final onlineDev = onlineMap[peer.fingerprint];
      added.add(peer.fingerprint);
      candidates.add({
        'fingerprint': peer.fingerprint,
        'alias': peer.alias,
        'deviceType': (onlineDev?.deviceType.name ?? peer.deviceType),
        'online': onlineDev != null,
      });
    }

    // Fill remaining slots (up to 4) with any other online LAN devices.
    if (candidates.length < 4) {
      for (final dev in onlineMap.values) {
        if (candidates.length >= 4) break;
        if (added.contains(dev.fingerprint)) continue;
        added.add(dev.fingerprint);
        candidates.add({
          'fingerprint': dev.fingerprint,
          'alias': dev.alias,
          'deviceType': dev.deviceType.name,
          'online': true,
        });
      }
    }

    final signature = candidates
        .map((c) => '${c['fingerprint']}|${c['alias']}|${c['deviceType']}|${c['online']}')
        .join(';');
    if (!force && signature == _lastDevicesSignature) {
      return;
    }
    _lastDevicesSignature = signature;
    await _safeInvoke('updateDevices', candidates);
  }

  Future<void> updateProgress(String fingerprint, double progress) async {
    if (!Platform.isWindows) return;
    await _safeInvoke('updateProgress', {
      'fingerprint': fingerprint,
      'progress': progress,
    });
  }

  void dispose() {
    _syncTimer?.cancel();
    _syncTimer = null;
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onDropPayload') {
      final raw = call.arguments;
      if (raw is Map) {
        final targetFp = (raw['targetFingerprint'] as String? ?? '').trim();
        final files = (raw['files'] as List?)?.whereType<String>().where((s) => s.trim().isNotEmpty).toList() ?? const <String>[];
        final text = (raw['text'] as String? ?? '').trim();
        unawaited(_handleDropPayload(targetFingerprint: targetFp, rawFiles: files, text: text));
      }
    }
    return null;
  }

  Future<void> _handleDropPayload({
    required String targetFingerprint,
    required List<String> rawFiles,
    required String text,
  }) async {
    final ref = _ref;
    if (ref == null || targetFingerprint.isEmpty) return;

    final filePaths = <String>[];
    final dirPaths = <String>[];
    for (final path in rawFiles) {
      if (Directory(path).existsSync()) {
        dirPaths.add(path);
      } else if (File(path).existsSync()) {
        filePaths.add(path);
      }
    }

    // If only a URL/text was dropped, inspect whether it points to a remote image.
    String? remainingText = text.isEmpty ? null : text;
    if (filePaths.isEmpty && dirPaths.isEmpty && remainingText != null) {
      final downloadedImg = await _tryDownloadImageUrl(remainingText);
      if (downloadedImg != null) {
        filePaths.add(downloadedImg.path);
        remainingText = null;
      }
    }

    if (targetFingerprint == '__quick_share__') {
      unawaited(showFromTray());
      final cb = onQuickShareRequested;
      if (cb != null) {
        await cb([...filePaths, ...dirPaths]);
      }
      return;
    }

    final targetDevice = DesktopIpcBridge.resolveTargetDevice(ref, targetFingerprint);
    if (targetDevice == null) {
      await updateProgress(targetFingerprint, -1.0);
      return;
    }

    if (filePaths.isEmpty && dirPaths.isEmpty && (remainingText == null || remainingText.isEmpty)) {
      await updateProgress(targetFingerprint, -1.0);
      return;
    }

    await updateProgress(targetFingerprint, 0.05);
    final peerKey = targetDevice.fingerprint.toUpperCase();
    final beforeCount = ref.read(chatProvider).messagesByPeer[peerKey]?.length ?? 0;

    Timer? progressPoll;
    if (filePaths.isNotEmpty || dirPaths.isNotEmpty) {
      progressPoll = Timer.periodic(const Duration(milliseconds: 180), (_) {
        final msgs = ref.read(chatProvider).messagesByPeer[peerKey];
        if (msgs == null || msgs.length <= beforeCount) return;
        final recent = msgs.sublist(beforeCount);
        final sending = recent.where((m) => m.status == ChatMessageStatus.sending || m.status == ChatMessageStatus.queued);
        if (sending.isEmpty) return;
        final sum = recent.fold<double>(0.0, (acc, m) => acc + m.progress.clamp(0.0, 1.0));
        final ratio = (sum / recent.length).clamp(0.05, 0.99);
        unawaited(updateProgress(targetFingerprint, ratio));
      });
    }

    try {
      if (filePaths.isNotEmpty || dirPaths.isNotEmpty) {
        await ref.notifier(chatProvider).sendDroppedPayload(
              target: targetDevice,
              payload: DroppedChatPayload(
                filePaths: filePaths,
                directoryPaths: dirPaths,
              ),
            );
      } else if (remainingText != null && remainingText.isNotEmpty) {
        await ref.notifier(chatProvider).sendTextOrLink(
              target: targetDevice,
              rawText: remainingText,
            );
      }
      final afterMsgs = ref.read(chatProvider).messagesByPeer[peerKey] ?? const [];
      final hasFailed = afterMsgs.length > beforeCount &&
          afterMsgs.sublist(beforeCount).any((m) => m.status == ChatMessageStatus.failed);
      await updateProgress(targetFingerprint, hasFailed ? -1.0 : 1.0);
    } catch (e, st) {
      _logger.warning('Drop shelf transfer failed', e, st);
      await updateProgress(targetFingerprint, -1.0);
    } finally {
      progressPoll?.cancel();
    }
  }

  Future<File?> _tryDownloadImageUrl(String candidate) async {
    final uri = Uri.tryParse(candidate.trim());
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
      return null;
    }

    final extFromPath = p.extension(uri.path).toLowerCase();
    var isImage = _imageExtensions.contains(extFromPath);
    String? detectedExt = isImage ? extFromPath : null;

    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      if (!isImage) {
        final headReq = await client.headUrl(uri).timeout(const Duration(seconds: 5));
        final headRes = await headReq.close().timeout(const Duration(seconds: 5));
        final ct = headRes.headers.contentType?.mimeType.toLowerCase() ?? '';
        await headRes.drain<void>();
        if (ct.startsWith('image/')) {
          isImage = true;
          detectedExt = _extensionForImageMime(ct);
        }
      }
      if (!isImage) return null;

      final getReq = await client.getUrl(uri).timeout(const Duration(seconds: 8));
      final getRes = await getReq.close().timeout(const Duration(seconds: 8));
      if (getRes.statusCode != HttpStatus.ok) {
        await getRes.drain<void>();
        return null;
      }

      final ct = getRes.headers.contentType?.mimeType.toLowerCase() ?? '';
      if (ct.isNotEmpty && !ct.startsWith('image/') && !ct.contains('octet-stream')) {
        await getRes.drain<void>();
        return null;
      }
      detectedExt ??= _extensionForImageMime(ct);

      const maxBytes = 30 * 1024 * 1024;
      final tempDir = await getTemporaryDirectory();
      final outDir = Directory(p.join(tempDir.path, 'linksend_shelf_img'));
      if (!await outDir.exists()) {
        await outDir.create(recursive: true);
      }

      var baseName = p.basenameWithoutExtension(uri.path).replaceAll(RegExp(r'[^a-zA-Z0-9_\-\u4e00-\u9fa5]'), '_');
      if (baseName.isEmpty) baseName = 'web_image';
      if (baseName.length > 48) baseName = baseName.substring(0, 48);
      final outFile = File(
        p.join(outDir.path, '${baseName}_${DateTime.now().millisecondsSinceEpoch}$detectedExt'),
      );

      final sink = outFile.openWrite();
      var total = 0;
      var ok = false;
      try {
        await for (final chunk in getRes) {
          total += chunk.length;
          if (total > maxBytes) {
            throw const HttpException('Image exceeds 30MB limit');
          }
          sink.add(chunk);
        }
        await sink.flush();
        await sink.close();
        ok = total > 0;
      } finally {
        if (!ok) {
          try {
            await sink.close();
          } catch (_) {}
          try {
            if (await outFile.exists()) await outFile.delete();
          } catch (_) {}
        }
      }
      return ok ? outFile : null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  String _extensionForImageMime(String mime) {
    return switch (mime) {
      'image/png' => '.png',
      'image/jpeg' || 'image/jpg' => '.jpg',
      'image/webp' => '.webp',
      'image/gif' => '.gif',
      'image/bmp' => '.bmp',
      'image/avif' => '.avif',
      _ => '.png',
    };
  }

  Future<void> _safeInvoke(String method, [dynamic arguments]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } catch (e) {
      _logger.fine('DropShelf channel $method skipped: $e');
    }
  }
}
