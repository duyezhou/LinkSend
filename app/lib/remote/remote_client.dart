import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:localsend_app/remote/remote_native_bridge.dart';
import 'package:logging/logging.dart';
import 'package:uuid/uuid.dart';

final _logger = Logger('RemoteClient');
const _uuid = Uuid();

/// Parses addresses like `192.168.1.20`, `192.168.1.20:21118`, `[fd00::20]:21118`, `host.local`.
({String host, int port}) parseRemoteEndpoint(String rawInput, {int defaultPort = kDefaultRemotePort}) {
  final trimmed = rawInput.trim();
  if (trimmed.startsWith('[')) {
    final closeBracket = trimmed.indexOf(']');
    if (closeBracket > 1) {
      final host = trimmed.substring(1, closeBracket);
      final rest = trimmed.substring(closeBracket + 1);
      if (rest.startsWith(':')) {
        final parsedPort = int.tryParse(rest.substring(1));
        if (parsedPort != null && parsedPort > 0 && parsedPort <= 65535) {
          return (host: host, port: parsedPort);
        }
      }
      return (host: host, port: defaultPort);
    }
  }

  // Raw IPv6 without brackets (multiple colons)
  final firstColon = trimmed.indexOf(':');
  final lastColon = trimmed.lastIndexOf(':');
  if (firstColon != -1 && firstColon == lastColon) {
    final host = trimmed.substring(0, firstColon);
    final parsedPort = int.tryParse(trimmed.substring(firstColon + 1));
    if (parsedPort != null && parsedPort > 0 && parsedPort <= 65535) {
      return (host: host, port: parsedPort);
    }
  }
  return (host: trimmed, port: defaultPort);
}

String formatUrlHost(String host) {
  if (host.contains(':') && !host.startsWith('[')) {
    // Strip link-local zone index in URL brackets or percent-encode it
    final clean = host.replaceAll('%', '%25');
    return '[$clean]';
  }
  return host;
}

class RemoteProtocolClient {
  /// Creates an HttpClient that verifies the server's X.509 SHA-256 fingerprint if [expectedFingerprint] is set,
  /// or captures it via [onObservedFingerprint] during initial discovery/manual IP probe.
  static HttpClient _createPinnedClient({
    String? expectedFingerprint,
    void Function(String fp)? onObservedFingerprint,
    Duration timeout = const Duration(seconds: 8),
  }) {
    final client = HttpClient()..connectionTimeout = timeout;
    final normalizedExpected = expectedFingerprint?.trim().toUpperCase();
    client.badCertificateCallback = (X509Certificate cert, String host, int port) {
      final actualFp = sha256.convert(cert.der).toString().toUpperCase();
      onObservedFingerprint?.call(actualFp);
      if (normalizedExpected != null && normalizedExpected.isNotEmpty) {
        return constantTimeEquals(actualFp, normalizedExpected);
      }
      return true;
    };
    return client;
  }

  /// Probes a target device by IP/hostname over TLS and returns its verified certificate fingerprint + metadata.
  static Future<ProbedRemotePeer> probePeer({
    required String host,
    int port = kDefaultRemotePort,
    String? expectedFingerprint,
  }) async {
    String? certFp;
    final client = _createPinnedClient(
      expectedFingerprint: expectedFingerprint,
      onObservedFingerprint: (fp) => certFp = fp,
      timeout: const Duration(seconds: 5),
    );
    try {
      final uri = Uri.parse('https://${formatUrlHost(host)}:$port/api/unidesk/v1/ping');
      final req = await client.getUrl(uri);
      final res = await req.close().timeout(const Duration(seconds: 6));
      final bodyText = await utf8.decoder.bind(res).join();
      final json = bodyText.isNotEmpty ? (jsonDecode(bodyText) as Map<String, dynamic>) : <String, dynamic>{};
      if (res.statusCode != 200) {
        throw HttpException(json['error'] as String? ?? '探测设备失败 (HTTP ${res.statusCode})');
      }
      final verifiedFp = certFp ?? (json['fingerprint'] as String? ?? '').toUpperCase();
      if (verifiedFp.isEmpty) {
        throw const SocketException('未能校验证书指纹');
      }
      return ProbedRemotePeer.fromJson(
        {...json, 'fingerprint': verifiedFp},
        host: host,
        fallbackPort: port,
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Initiates a first-time bidirectional pairing request and waits for the remote user to approve.
  static Future<ProbedRemotePeer> requestBidirectionalPairing({
    required String targetHost,
    required int targetRemotePort,
    String? expectedTargetFingerprint,
    required String myFingerprint,
    required String myAlias,
    String? myDeviceModel,
    required String myDeviceType,
    required int myRemotePort,
    required int myLocalSendPort,
    String? myMacAddress,
    required String pairToken,
    required String summary,
  }) async {
    String? observedServerFp;
    final client = _createPinnedClient(
      expectedFingerprint: expectedTargetFingerprint,
      onObservedFingerprint: (fp) => observedServerFp = fp,
      timeout: const Duration(seconds: 10),
    );
    try {
      final uri = Uri.parse('https://${formatUrlHost(targetHost)}:$targetRemotePort/api/unidesk/v1/pair-request');
      final req = await client.postUrl(uri);
      req.headers.contentType = ContentType.json;
      req.write(
        jsonEncode({
          'fingerprint': myFingerprint.toUpperCase(),
          'alias': myAlias,
          'deviceModel': myDeviceModel,
          'deviceType': myDeviceType,
          'platform': Platform.operatingSystem,
          'remotePort': myRemotePort,
          'localSendPort': myLocalSendPort,
          'macAddress': myMacAddress,
          'pairToken': pairToken,
          'summary': summary,
        }),
      );
      // Give the remote user up to 90 seconds to click "同意并配对".
      final res = await req.close().timeout(const Duration(seconds: 90));
      final bodyText = await utf8.decoder.bind(res).join();
      final json = bodyText.isNotEmpty ? (jsonDecode(bodyText) as Map<String, dynamic>) : <String, dynamic>{};
      if (res.statusCode != 200 || json['accepted'] != true) {
        throw HttpException(json['error'] as String? ?? '对方拒绝了配对请求');
      }
      final verifiedFp = observedServerFp ?? (json['fingerprint'] as String? ?? '').toUpperCase();
      return ProbedRemotePeer.fromJson(
        {...json, 'fingerprint': verifiedFp},
        host: targetHost,
        fallbackPort: targetRemotePort,
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Sends reciprocal pairing completion over pinned TLS when we approved a peer's first chat/file transfer.
  static Future<String?> notifyPairComplete({
    required String targetHost,
    required int targetRemotePort,
    required String targetFingerprint,
    required String myFingerprint,
    required String myAlias,
    String? myDeviceModel,
    required String myDeviceType,
    required int myRemotePort,
    required int myLocalSendPort,
    String? myMacAddress,
    required String pairToken,
  }) async {
    for (var attempt = 1; attempt <= 2; attempt++) {
      final client = _createPinnedClient(
        expectedFingerprint: targetFingerprint,
        timeout: const Duration(seconds: 5),
      );
      try {
        final uri = Uri.parse('https://${formatUrlHost(targetHost)}:$targetRemotePort/api/unidesk/v1/pair-complete');
        final req = await client.postUrl(uri);
        req.headers.contentType = ContentType.json;
        req.write(
          jsonEncode({
            'fingerprint': myFingerprint.toUpperCase(),
            'alias': myAlias,
            'deviceModel': myDeviceModel,
            'deviceType': myDeviceType,
            'platform': Platform.operatingSystem,
            'remotePort': myRemotePort,
            'localSendPort': myLocalSendPort,
            'macAddress': myMacAddress,
            'pairToken': pairToken,
          }),
        );
        final res = await req.close().timeout(const Duration(seconds: 5));
        final bodyText = await utf8.decoder.bind(res).join();
        if (res.statusCode == 200) {
          if (bodyText.isNotEmpty) {
            final json = jsonDecode(bodyText) as Map<String, dynamic>;
            return json['macAddress'] as String?;
          }
          return null;
        }
      } catch (e) {
        _logger.fine('notifyPairComplete attempt $attempt skipped/failed: $e');
        if (attempt < 2) {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
      } finally {
        client.close(force: true);
      }
    }
    return null;
  }

  static Future<void> notifyUnpair({
    required String targetHost,
    required int targetRemotePort,
    required String targetFingerprint,
    required String myFingerprint,
    required String pairToken,
  }) async {
    final client = _createPinnedClient(
      expectedFingerprint: targetFingerprint,
      timeout: const Duration(seconds: 4),
    );
    try {
      const path = '/api/unidesk/v1/unpair';
      final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final sig = computeRemoteAuthHmac(
        pairToken: pairToken,
        clientFingerprint: myFingerprint.toUpperCase(),
        serverFingerprint: targetFingerprint.toUpperCase(),
        timestampSec: ts,
        path: path,
      );
      final uri = Uri.parse('https://${formatUrlHost(targetHost)}:$targetRemotePort$path');
      final req = await client.postUrl(uri);
      req.headers
        ..set('x-unidesk-fp', myFingerprint.toUpperCase())
        ..set('x-unidesk-ts', ts.toString())
        ..set('x-unidesk-sig', sig);
      final res = await req.close().timeout(const Duration(seconds: 4));
      await res.drain<void>();
    } catch (_) {
    } finally {
      client.close(force: true);
    }
  }
}

/// Active multiplexed remote session to a paired (or password-authenticated) peer.
class RemoteClientSession extends ChangeNotifier {
  final String sessionId;
  final String peerFingerprint;
  final String peerAlias;
  final String host;
  final int port;
  final String myFingerprint;
  final String? pairToken;
  final String? fallbackPassword;

  WebSocket? _ws;
  HttpClient? _httpClient;
  Timer? _pingTimer;
  Timer? _fpsTimer;
  bool _disposed = false;

  bool connected = false;
  bool connecting = true;
  String? errorMessage;
  String? statusBanner;
  String peerPlatform = 'unknown';
  bool canControl = true;

  Uint8List? latestFrame;
  List<RemoteDisplayInfo> displays = const [];
  int currentDisplayIndex = 0;
  RemoteQualityPreset quality = RemoteQualityPreset.original;
  bool _zoomBoostActive = false;
  RemoteViewMode viewMode = RemoteViewMode.fit;

  bool get isZoomBoostActive => _zoomBoostActive;
  RemoteQualityPreset get effectiveQuality => _zoomBoostActive ? RemoteQualityPreset.original : quality;

  int _framesThisSecond = 0;
  int currentFps = 0;
  int latencyMs = 0;

  Uint8List? latestCameraFrame;
  bool voiceActive = false;
  bool _sendingLocalVoice = false;

  final StreamController<String> _terminalOutputController = StreamController<String>.broadcast();
  Stream<String> get terminalOutput => _terminalOutputController.stream;

  final Map<String, Completer<Map<String, dynamic>>> _pendingFsRequests = {};
  void Function(String text)? onRemoteClipboard;

  RemoteClientSession({
    required this.sessionId,
    required this.peerFingerprint,
    required this.peerAlias,
    required this.host,
    required this.port,
    required this.myFingerprint,
    this.pairToken,
    this.fallbackPassword,
  });

  Future<void> connect({bool autoStartDesktop = true}) async {
    connecting = true;
    errorMessage = null;
    notifyListeners();

    const wsPath = '/api/unidesk/v1/ws';
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final headers = <String, dynamic>{
      'x-unidesk-fp': myFingerprint.toUpperCase(),
      'x-unidesk-ts': ts.toString(),
    };
    if (pairToken != null && pairToken!.isNotEmpty) {
      headers['x-unidesk-sig'] = computeRemoteAuthHmac(
        pairToken: pairToken!,
        clientFingerprint: myFingerprint.toUpperCase(),
        serverFingerprint: peerFingerprint.toUpperCase(),
        timestampSec: ts,
        path: wsPath,
      );
    }
    if (fallbackPassword != null && fallbackPassword!.isNotEmpty) {
      headers['x-unidesk-pwd'] = fallbackPassword!;
    }

    final client = RemoteProtocolClient._createPinnedClient(
      expectedFingerprint: peerFingerprint,
      timeout: const Duration(seconds: 8),
    );
    _httpClient = client;

    try {
      final url = 'wss://${formatUrlHost(host)}:$port$wsPath';
      final ws = await WebSocket.connect(
        url,
        headers: headers,
        customClient: client,
      ).timeout(const Duration(seconds: 10));
      ws.pingInterval = const Duration(seconds: 15);
      _ws = ws;
      connected = true;
      connecting = false;
      statusBanner = null;
      notifyListeners();

      if (autoStartDesktop) {
        startDesktopStream();
      }

      _pingTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        _sendJson({'type': 'ping', 'ts': DateTime.now().millisecondsSinceEpoch});
      });
      _fpsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        currentFps = _framesThisSecond;
        _framesThisSecond = 0;
        if (!_disposed) {
          notifyListeners();
        }
      });

      ws.listen(
        _onData,
        onError: (Object e) {
          errorMessage = '远程连接异常断开：$e';
          connected = false;
          if (!_disposed) notifyListeners();
        },
        onDone: () {
          connected = false;
          if (!_disposed) notifyListeners();
        },
      );
    } catch (e) {
      connecting = false;
      connected = false;
      errorMessage = '无法建立远程会话：$e';
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  void _onData(dynamic data) {
    if (_disposed) {
      return;
    }
    if (data is List<int>) {
      latestFrame = data is Uint8List ? data : Uint8List.fromList(data);
      _framesThisSecond++;
      statusBanner = null;
      notifyListeners();
      return;
    }
    if (data is String) {
      final msg = jsonDecode(data) as Map<String, dynamic>;
      final type = msg['type'] as String? ?? '';
      switch (type) {
        case 'hello':
          peerPlatform = msg['platform'] as String? ?? 'unknown';
          canControl = msg['canControl'] as bool? ?? true;
          final rawDisplays = (msg['displays'] as List<dynamic>?) ?? const [];
          displays = rawDisplays.whereType<Map<String, dynamic>>().map(RemoteDisplayInfo.fromJson).toList();
          notifyListeners();
        case 'displays':
          final rawDisplays = (msg['displays'] as List<dynamic>?) ?? const [];
          displays = rawDisplays.whereType<Map<String, dynamic>>().map(RemoteDisplayInfo.fromJson).toList();
          notifyListeners();
        case 'pong':
          final sentTs = (msg['ts'] as num?)?.toInt();
          if (sentTs != null) {
            latencyMs = (DateTime.now().millisecondsSinceEpoch - sentTs).clamp(0, 9999);
            notifyListeners();
          }
        case 'status':
          statusBanner = msg['message'] as String?;
          notifyListeners();
        case 'error':
          errorMessage = msg['message'] as String?;
          notifyListeners();
        case 'clipboard_data':
          final text = msg['text'] as String? ?? '';
          onRemoteClipboard?.call(text);
        case 'fs_res':
          final reqId = msg['reqId'] as String? ?? '';
          final completer = _pendingFsRequests.remove(reqId);
          completer?.complete(msg);
        case 'term_out':
          final out = msg['data'] as String? ?? '';
          if (!_terminalOutputController.isClosed) {
            _terminalOutputController.add(out);
          }
        case 'term_exit':
          final code = msg['code'];
          if (!_terminalOutputController.isClosed) {
            _terminalOutputController.add('\r\n[进程已退出，代码: $code]\r\n');
          }
        case 'cam_frame':
          final b64 = msg['b64'] as String?;
          if (b64 != null && b64.isNotEmpty) {
            latestCameraFrame = base64Decode(b64);
            notifyListeners();
          }
        case 'voice_pcm':
          final b64 = msg['b64'] as String?;
          if (b64 != null && b64.isNotEmpty && voiceActive) {
            unawaited(RemoteNativeBridge.playAudioChunk(base64Decode(b64)));
          }
      }
    }
  }

  void _sendJson(Map<String, dynamic> payload) {
    final ws = _ws;
    if (_disposed || ws == null || ws.readyState != WebSocket.open) {
      return;
    }
    try {
      ws.add(jsonEncode(payload));
    } catch (_) {}
  }

  void startDesktopStream() {
    _sendJson({
      'type': 'start_desktop',
      'displayIndex': currentDisplayIndex,
      'quality': effectiveQuality.name,
    });
  }

  void stopDesktopStream() {
    _sendJson({'type': 'stop_desktop'});
  }

  void setDisplay(int index) {
    currentDisplayIndex = index;
    _sendJson({
      'type': 'config_desktop',
      'displayIndex': index,
      'quality': effectiveQuality.name,
    });
    notifyListeners();
  }

  void setQuality(RemoteQualityPreset next) {
    quality = next;
    _zoomBoostActive = false;
    _sendJson({
      'type': 'config_desktop',
      'displayIndex': currentDisplayIndex,
      'quality': effectiveQuality.name,
    });
    notifyListeners();
  }

  void setZoomBoost(bool active) {
    if (active == _zoomBoostActive) {
      return;
    }
    final prevEffective = effectiveQuality;
    _zoomBoostActive = active;
    if (effectiveQuality != prevEffective) {
      _sendJson({
        'type': 'config_desktop',
        'displayIndex': currentDisplayIndex,
        'quality': effectiveQuality.name,
      });
    }
    notifyListeners();
  }

  void setViewMode(RemoteViewMode mode) {
    viewMode = mode;
    notifyListeners();
  }

  void sendMouse({
    required String action,
    required double x,
    required double y,
    String button = 'left',
    double deltaX = 0,
    double deltaY = 0,
  }) {
    _sendJson({
      'type': 'mouse',
      'action': action,
      'x': x.clamp(0.0, 1.0),
      'y': y.clamp(0.0, 1.0),
      'button': button,
      'deltaX': deltaX,
      'deltaY': deltaY,
    });
  }

  void sendGesture({
    required String gesture,
    required double x1,
    required double y1,
    double x2 = 0,
    double y2 = 0,
    int durationMs = 240,
  }) {
    _sendJson({
      'type': 'gesture',
      'gesture': gesture,
      'x1': x1.clamp(0.0, 1.0),
      'y1': y1.clamp(0.0, 1.0),
      'x2': x2.clamp(0.0, 1.0),
      'y2': y2.clamp(0.0, 1.0),
      'durationMs': durationMs,
    });
  }

  void sendKey({
    required String key,
    required bool down,
    List<String> modifiers = const [],
  }) {
    _sendJson({
      'type': 'key',
      'key': key,
      'down': down,
      'modifiers': modifiers,
    });
  }

  void sendTextInput(String text) {
    _sendJson({'type': 'text_input', 'text': text});
  }

  void sendSystemAction(String action) {
    _sendJson({'type': 'sys_action', 'action': action});
  }

  void requestRemoteClipboard() {
    _sendJson({'type': 'clipboard_get'});
  }

  void pushClipboardToRemote(String text) {
    _sendJson({'type': 'clipboard_set', 'text': text});
  }

  // ---------------------------------------------------------------------------
  // Remote File Manager API
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _fsRpc(Map<String, dynamic> request) async {
    final reqId = _uuid.v4();
    final completer = Completer<Map<String, dynamic>>();
    _pendingFsRequests[reqId] = completer;
    _sendJson({...request, 'reqId': reqId});
    return completer.future.timeout(
      const Duration(seconds: 15),
      onTimeout: () {
        _pendingFsRequests.remove(reqId);
        return {'error': '请求超时'};
      },
    );
  }

  Future<List<RemoteFileEntry>> listRoots() async {
    final res = await _fsRpc({'type': 'fs_roots'});
    if (res['error'] != null) {
      throw Exception(res['error']);
    }
    final list = (res['entries'] as List<dynamic>?) ?? const [];
    return list.whereType<Map<String, dynamic>>().map(RemoteFileEntry.fromJson).toList();
  }

  Future<List<RemoteFileEntry>> listDirectory(String dirPath, {bool showHidden = false}) async {
    final res = await _fsRpc({'type': 'fs_list', 'path': dirPath, 'showHidden': showHidden});
    if (res['error'] != null) {
      throw Exception(res['error']);
    }
    final list = (res['entries'] as List<dynamic>?) ?? const [];
    return list.whereType<Map<String, dynamic>>().map(RemoteFileEntry.fromJson).toList();
  }

  Future<void> createRemoteDirectory(String dirPath) async {
    final res = await _fsRpc({'type': 'fs_mkdir', 'path': dirPath});
    if (res['error'] != null) {
      throw Exception(res['error']);
    }
  }

  Future<void> renameRemoteEntry(String oldPath, String newName) async {
    final res = await _fsRpc({'type': 'fs_rename', 'oldPath': oldPath, 'newName': newName});
    if (res['error'] != null) {
      throw Exception(res['error']);
    }
  }

  Future<void> deleteRemoteEntry(String targetPath) async {
    final res = await _fsRpc({'type': 'fs_delete', 'path': targetPath});
    if (res['error'] != null) {
      throw Exception(res['error']);
    }
  }

  Map<String, String> _buildHttpAuthHeaders(String path) {
    final ts = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final headers = <String, String>{
      'x-unidesk-fp': myFingerprint.toUpperCase(),
      'x-unidesk-ts': ts.toString(),
    };
    if (pairToken != null && pairToken!.isNotEmpty) {
      headers['x-unidesk-sig'] = computeRemoteAuthHmac(
        pairToken: pairToken!,
        clientFingerprint: myFingerprint.toUpperCase(),
        serverFingerprint: peerFingerprint.toUpperCase(),
        timestampSec: ts,
        path: path,
      );
    }
    if (fallbackPassword != null && fallbackPassword!.isNotEmpty) {
      headers['x-unidesk-pwd'] = fallbackPassword!;
    }
    return headers;
  }

  Future<void> downloadRemoteFile({
    required String remotePath,
    required String localSavePath,
  }) async {
    const apiPath = '/api/unidesk/v1/fs/download';
    final client = RemoteProtocolClient._createPinnedClient(expectedFingerprint: peerFingerprint);
    try {
      final uri = Uri.parse(
        'https://${formatUrlHost(host)}:$port$apiPath?path=${Uri.encodeQueryComponent(remotePath)}',
      );
      final req = await client.getUrl(uri);
      _buildHttpAuthHeaders(apiPath).forEach(req.headers.set);
      final res = await req.close();
      if (res.statusCode != 200) {
        throw HttpException('下载失败 (HTTP ${res.statusCode})');
      }
      final outFile = File(localSavePath);
      await outFile.parent.create(recursive: true);
      final sink = outFile.openWrite();
      try {
        await sink.addStream(res);
        await sink.flush();
      } finally {
        await sink.close();
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> uploadFileToRemote({
    required String localFilePath,
    required String remoteDirPath,
    required String fileName,
  }) async {
    const apiPath = '/api/unidesk/v1/fs/upload';
    final client = RemoteProtocolClient._createPinnedClient(expectedFingerprint: peerFingerprint);
    try {
      final uri = Uri.parse(
        'https://${formatUrlHost(host)}:$port$apiPath?dir=${Uri.encodeQueryComponent(remoteDirPath)}&name=${Uri.encodeQueryComponent(fileName)}',
      );
      final localFile = File(localFilePath);
      final length = await localFile.length();
      final req = await client.postUrl(uri);
      _buildHttpAuthHeaders(apiPath).forEach(req.headers.set);
      req.headers.contentType = ContentType.binary;
      req.contentLength = length;
      await req.addStream(localFile.openRead());
      final res = await req.close();
      await res.drain<void>();
      if (res.statusCode != 200) {
        throw HttpException('上传失败 (HTTP ${res.statusCode})');
      }
    } finally {
      client.close(force: true);
    }
  }

  // ---------------------------------------------------------------------------
  // Remote Terminal, Camera & Voice API
  // ---------------------------------------------------------------------------

  void startTerminal() => _sendJson({'type': 'term_start'});
  void writeTerminal(String input) => _sendJson({'type': 'term_input', 'data': input});
  void killTerminal() => _sendJson({'type': 'term_kill'});

  void startCamera({bool front = false}) => _sendJson({'type': 'cam_start', 'front': front});
  void switchCamera(bool front) => _sendJson({'type': 'cam_switch', 'front': front});
  void stopCamera() => _sendJson({'type': 'cam_stop'});

  Future<void> toggleVoiceCall(bool enable) async {
    voiceActive = enable;
    notifyListeners();
    if (enable) {
      _sendJson({'type': 'voice_start'});
      final ok = await RemoteNativeBridge.startAudioStream();
      if (ok && !_sendingLocalVoice) {
        _sendingLocalVoice = true;
        unawaited(_pumpLocalMicToRemote());
      }
    } else {
      _sendingLocalVoice = false;
      _sendJson({'type': 'voice_stop'});
      await RemoteNativeBridge.stopAudioStream();
    }
  }

  Future<void> _pumpLocalMicToRemote() async {
    while (!_disposed && _sendingLocalVoice && connected) {
      final pcm = await RemoteNativeBridge.readAudioChunk();
      final ws = _ws;
      if (pcm != null && pcm.isNotEmpty && ws != null && ws.readyState == WebSocket.open) {
        try {
          ws.add(pcm);
        } catch (_) {}
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
    }
  }

  Future<void> closeSession() async {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _sendingLocalVoice = false;
    _pingTimer?.cancel();
    _fpsTimer?.cancel();
    for (final c in _pendingFsRequests.values) {
      if (!c.isCompleted) {
        c.complete({'error': '会话已关闭'});
      }
    }
    _pendingFsRequests.clear();
    await _terminalOutputController.close();
    try {
      await _ws?.close();
    } catch (_) {}
    _httpClient?.close(force: true);
    super.dispose();
  }
}
