import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:localsend_app/remote/remote_cidr.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:localsend_app/remote/remote_native_bridge.dart';
import 'package:localsend_app/remote/remote_web_portal.dart';
import 'package:localsend_isolates/model/stored_security_context.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

final _logger = Logger('RemoteHostServer');

typedef PairDecisionCallback = Future<bool> Function({
  required String senderFingerprint,
  required String senderAlias,
  String? senderDeviceModel,
  String? senderDeviceType,
  required String senderPlatform,
  required String senderIp,
  required int senderRemotePort,
  required int senderLocalSendPort,
  String? senderMacAddress,
  required String pairToken,
  required String requestSummary,
});

typedef PairCompleteCallback = Future<void> Function({
  required String peerFingerprint,
  required String peerAlias,
  String? peerDeviceModel,
  String? peerDeviceType,
  required String peerPlatform,
  required String peerIp,
  required int peerRemotePort,
  required int peerLocalSendPort,
  String? peerMacAddress,
  required String pairToken,
});

typedef LookupPairTokenCallback = String? Function(String peerFingerprint);
typedef UnpairReceivedCallback = Future<void> Function(String peerFingerprint);
typedef RemoteClipboardCallback = Future<void> Function({
  required String senderFingerprint,
  required String senderAlias,
  required String text,
  required bool isSensitive,
});

/// Embedded TLS 1.3 server on port 21118 implementing:
/// 1. Unified bidirectional pairing (`/pair-request`, `/pair-complete`, `/unpair`)
/// 2. SubnetDesk remote desktop, input, clipboard, file manager, terminal, camera & voice over WSS (`/ws`)
/// 3. Streaming remote file upload/download (`/fs/upload`, `/fs/download`)
/// 4. Optional HTTPS Web remote access portal (`/web`, `/web-auth`)
class RemoteHostServer {
  HttpServer? _server;
  RemoteHostSettings _settings = const RemoteHostSettings();
  RemoteCidrAllowlist _allowlist = RemoteCidrAllowlist.parse('');
  StoredSecurityContext? _securityContext;

  String Function() _getAlias = () => 'LinkSend';
  String? Function() _getDeviceModel = () => null;
  String Function() _getDeviceType = () => 'desktop';
  int Function() _getLocalSendPort = () => 53317;
  LookupPairTokenCallback _lookupPairToken = (_) => null;
  PairDecisionCallback? _onPairRequest;
  PairCompleteCallback? _onPairComplete;
  UnpairReceivedCallback? _onUnpairReceived;
  RemoteClipboardCallback? _onRemoteClipboard;

  void setRemoteClipboardCallback(RemoteClipboardCallback? callback) {
    _onRemoteClipboard = callback;
  }

  final Map<String, ({DateTime expiresAt, bool canControl})> _webTokens = {};
  final Map<String, ({int failures, DateTime blockedUntil})> _authFailuresByIp = {};
  int _activeRemoteSessions = 0;

  bool get isRunning => _server != null;
  int? get boundPort => _server?.port;
  int get activeSessionCount => _activeRemoteSessions;

  Future<void> start({
    required StoredSecurityContext securityContext,
    required RemoteHostSettings settings,
    required String Function() getAlias,
    required String? Function() getDeviceModel,
    required String Function() getDeviceType,
    required int Function() getLocalSendPort,
    required LookupPairTokenCallback lookupPairToken,
    required PairDecisionCallback onPairRequest,
    required PairCompleteCallback onPairComplete,
    required UnpairReceivedCallback onUnpairReceived,
  }) async {
    await stop();

    _securityContext = securityContext;
    _settings = settings;
    _allowlist = RemoteCidrAllowlist.parse(settings.allowedCidrs);
    _getAlias = getAlias;
    _getDeviceModel = getDeviceModel;
    _getDeviceType = getDeviceType;
    _getLocalSendPort = getLocalSendPort;
    _lookupPairToken = lookupPairToken;
    _onPairRequest = onPairRequest;
    _onPairComplete = onPairComplete;
    _onUnpairReceived = onUnpairReceived;

    final tlsContext = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(securityContext.certificate))
      ..usePrivateKeyBytes(utf8.encode(securityContext.privateKey));

    Future<HttpServer> bindOnPort(int port) async {
      try {
        return await HttpServer.bindSecure(
          InternetAddress.anyIPv6,
          port,
          tlsContext,
          v6Only: false,
        );
      } catch (_) {
        return await HttpServer.bindSecure(
          InternetAddress.anyIPv4,
          port,
          tlsContext,
        );
      }
    }

    HttpServer server;
    try {
      server = await bindOnPort(settings.remotePort);
    } catch (e) {
      if (settings.remotePort != kDefaultRemotePort) {
        _logger.warning('Port ${settings.remotePort} busy ($e), falling back to $kDefaultRemotePort');
        server = await bindOnPort(kDefaultRemotePort);
      } else {
        rethrow;
      }
    }

    _server = server;
    _logger.info('RemoteHostServer listening on TLS port ${server.port}');
    unawaited(
      server.forEach((req) {
        unawaited(_handleRequest(req));
      }),
    );
  }

  void updateSettings(RemoteHostSettings next) {
    _settings = next;
    _allowlist = RemoteCidrAllowlist.parse(next.allowedCidrs);
  }

  Future<void> stop() async {
    final srv = _server;
    _server = null;
    if (srv != null) {
      try {
        await srv.close(force: true);
      } catch (_) {}
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final remoteAddr = req.connectionInfo?.remoteAddress;
    if (remoteAddr == null || !_allowlist.isAllowed(remoteAddr)) {
      req.response.statusCode = HttpStatus.forbidden;
      await _jsonResponse(req.response, {'error': '来源网络不在允许的 CIDR 白名单中'});
      return;
    }

    final path = req.uri.path;
    try {
      if (req.method == 'GET' && path == '/api/unidesk/v1/ping') {
        await _handlePing(req);
        return;
      }
      if (req.method == 'POST' && path == '/api/unidesk/v1/pair-request') {
        await _handlePairRequest(req, remoteAddr);
        return;
      }
      if (req.method == 'POST' && path == '/api/unidesk/v1/pair-complete') {
        await _handlePairComplete(req, remoteAddr);
        return;
      }
      if (req.method == 'POST' && path == '/api/unidesk/v1/unpair') {
        await _handleUnpair(req);
        return;
      }
      if (req.method == 'POST' && path == '/api/unidesk/v1/clipboard-sync') {
        await _handleClipboardSync(req);
        return;
      }
      if (req.method == 'GET' && (path == '/' || path == '/web')) {
        await _handleWebPortal(req);
        return;
      }
      if (req.method == 'POST' && path == '/api/unidesk/v1/web-auth') {
        await _handleWebAuth(req, remoteAddr);
        return;
      }
      if (req.method == 'GET' && path == '/api/unidesk/v1/fs/download') {
        await _handleFileDownload(req);
        return;
      }
      if (req.method == 'POST' && path == '/api/unidesk/v1/fs/upload') {
        await _handleFileUpload(req);
        return;
      }
      if (path == '/api/unidesk/v1/ws' && WebSocketTransformer.isUpgradeRequest(req)) {
        await _handleWebSocketUpgrade(req, remoteAddr);
        return;
      }

      req.response.statusCode = HttpStatus.notFound;
      await _jsonResponse(req.response, {'error': 'Not found'});
    } catch (e, st) {
      _logger.warning('Error handling request $path', e, st);
      try {
        req.response.statusCode = HttpStatus.internalServerError;
        await _jsonResponse(req.response, {'error': e.toString()});
      } catch (_) {}
    }
  }

  Future<void> _handlePing(HttpRequest req) async {
    if (!_settings.discoverable) {
      req.response.statusCode = HttpStatus.forbidden;
      await _jsonResponse(req.response, {'error': '该设备已关闭可被发现'});
      return;
    }
    final caps = await RemoteNativeBridge.getCapabilities();
    await _jsonResponse(req.response, {
      'fingerprint': _securityContext?.certificateHash ?? '',
      'alias': _getAlias(),
      'deviceModel': _getDeviceModel(),
      'deviceType': _getDeviceType(),
      'platform': Platform.operatingSystem,
      'remotePort': boundPort ?? _settings.remotePort,
      'localSendPort': _getLocalSendPort(),
      'remoteEnabled': _settings.remoteEnabled,
      'macAddress': caps.macAddresses.isNotEmpty ? caps.macAddresses.first : null,
    });
  }

  Future<void> _handlePairRequest(HttpRequest req, InternetAddress remoteAddr) async {
    final body = await _readJsonBody(req);
    final senderFp = (body['fingerprint'] as String? ?? '').trim().toUpperCase();
    final pairToken = (body['pairToken'] as String? ?? '').trim();
    if (senderFp.length < 32 || pairToken.length < 32) {
      req.response.statusCode = HttpStatus.badRequest;
      await _jsonResponse(req.response, {'error': '无效的配对请求参数'});
      return;
    }

    // If already paired with the exact same token, approve idempotently.
    final existingToken = _lookupPairToken(senderFp);
    if (existingToken != null && constantTimeEquals(existingToken, pairToken)) {
      final caps = await RemoteNativeBridge.getCapabilities();
      await _jsonResponse(req.response, {
        'accepted': true,
        'fingerprint': _securityContext?.certificateHash ?? '',
        'alias': _getAlias(),
        'deviceModel': _getDeviceModel(),
        'deviceType': _getDeviceType(),
        'platform': Platform.operatingSystem,
        'remotePort': boundPort ?? _settings.remotePort,
        'localSendPort': _getLocalSendPort(),
        'macAddress': caps.macAddresses.isNotEmpty ? caps.macAddresses.first : null,
      });
      return;
    }

    final callback = _onPairRequest;
    if (callback == null) {
      req.response.statusCode = HttpStatus.serviceUnavailable;
      await _jsonResponse(req.response, {'error': '配对服务尚未就绪'});
      return;
    }

    final senderAlias = body['alias'] as String? ?? remoteAddr.address;
    final senderModel = body['deviceModel'] as String?;
    final senderType = body['deviceType'] as String?;
    final senderPlatform = body['platform'] as String? ?? 'unknown';
    final senderRemotePort = (body['remotePort'] as num?)?.toInt() ?? kDefaultRemotePort;
    final senderLocalSendPort = (body['localSendPort'] as num?)?.toInt() ?? 53317;
    final senderMac = body['macAddress'] as String?;
    final summary = body['summary'] as String? ?? '请求配对并开启远程控制与文件互传';

    final accepted = await callback(
      senderFingerprint: senderFp,
      senderAlias: senderAlias,
      senderDeviceModel: senderModel,
      senderDeviceType: senderType,
      senderPlatform: senderPlatform,
      senderIp: _cleanIp(remoteAddr),
      senderRemotePort: senderRemotePort,
      senderLocalSendPort: senderLocalSendPort,
      senderMacAddress: senderMac,
      pairToken: pairToken,
      requestSummary: summary,
    );

    if (!accepted) {
      req.response.statusCode = HttpStatus.forbidden;
      await _jsonResponse(req.response, {'accepted': false, 'error': '对方拒绝了配对请求'});
      return;
    }

    final caps = await RemoteNativeBridge.getCapabilities();
    await _jsonResponse(req.response, {
      'accepted': true,
      'fingerprint': _securityContext?.certificateHash ?? '',
      'alias': _getAlias(),
      'deviceModel': _getDeviceModel(),
      'deviceType': _getDeviceType(),
      'platform': Platform.operatingSystem,
      'remotePort': boundPort ?? _settings.remotePort,
      'localSendPort': _getLocalSendPort(),
      'macAddress': caps.macAddresses.isNotEmpty ? caps.macAddresses.first : null,
    });
  }

  Future<void> _handlePairComplete(HttpRequest req, InternetAddress remoteAddr) async {
    final body = await _readJsonBody(req);
    final peerFp = (body['fingerprint'] as String? ?? '').trim().toUpperCase();
    final pairToken = (body['pairToken'] as String? ?? '').trim();
    if (peerFp.length < 32 || pairToken.length < 32) {
      req.response.statusCode = HttpStatus.badRequest;
      await _jsonResponse(req.response, {'error': '无效的配对回执'});
      return;
    }
    final callback = _onPairComplete;
    if (callback != null) {
      await callback(
        peerFingerprint: peerFp,
        peerAlias: body['alias'] as String? ?? _cleanIp(remoteAddr),
        peerDeviceModel: body['deviceModel'] as String?,
        peerDeviceType: body['deviceType'] as String?,
        peerPlatform: body['platform'] as String? ?? 'unknown',
        peerIp: _cleanIp(remoteAddr),
        peerRemotePort: (body['remotePort'] as num?)?.toInt() ?? kDefaultRemotePort,
        peerLocalSendPort: (body['localSendPort'] as num?)?.toInt() ?? 53317,
        peerMacAddress: body['macAddress'] as String?,
        pairToken: pairToken,
      );
    }
    final caps = await RemoteNativeBridge.getCapabilities();
    await _jsonResponse(req.response, {
      'ok': true,
      'macAddress': caps.macAddresses.isNotEmpty ? caps.macAddresses.first : null,
    });
  }

  Future<void> _handleUnpair(HttpRequest req) async {
    final auth = _verifyRequestAuth(req);
    if (!auth.authorized || auth.peerFingerprint == null) {
      req.response.statusCode = HttpStatus.unauthorized;
      await _jsonResponse(req.response, {'error': '未授权请求'});
      return;
    }
    final cb = _onUnpairReceived;
    if (cb != null) {
      await cb(auth.peerFingerprint!);
    }
    await _jsonResponse(req.response, {'ok': true});
  }

  Future<void> _handleClipboardSync(HttpRequest req) async {
    final auth = _verifyRequestAuth(req);
    if (!auth.authorized || auth.peerFingerprint == null) {
      req.response.statusCode = HttpStatus.unauthorized;
      await _jsonResponse(req.response, {'error': '未授权请求'});
      return;
    }
    final body = await _readJsonBody(req);
    final text = body['text'] as String? ?? '';
    if (text.isEmpty || utf8.encode(text).length > 256 * 1024) {
      req.response.statusCode = HttpStatus.badRequest;
      await _jsonResponse(req.response, {'error': '无效的剪贴板内容'});
      return;
    }
    final isSensitive = body['isSensitive'] == true;
    final senderAlias = (body['senderAlias'] as String? ?? '').trim();
    final cb = _onRemoteClipboard;
    if (cb != null) {
      await cb(
        senderFingerprint: auth.peerFingerprint!,
        senderAlias: senderAlias.isNotEmpty ? senderAlias : '已配对设备',
        text: text,
        isSensitive: isSensitive,
      );
    }
    await _jsonResponse(req.response, {'ok': true});
  }

  Future<void> _handleWebPortal(HttpRequest req) async {
    if (!_settings.webAccessEnabled || !_settings.remoteEnabled) {
      req.response.statusCode = HttpStatus.forbidden;
      req.response.headers.contentType = ContentType.html;
      req.response.write('<h3>Web 浏览器远程接入未开启</h3><p>请在被控端「设置 → 远程控制与本机接入」中开启浏览器接入并设置访问密码。</p>');
      await req.response.close();
      return;
    }
    req.response.headers.contentType = ContentType.html;
    req.response.headers.set('X-Frame-Options', 'DENY');
    req.response.write(
      buildRemoteWebPortalHtml(
        deviceAlias: _getAlias(),
        controlAllowed: _settings.webPermissionProfile == WebPermissionProfile.control,
      ),
    );
    await req.response.close();
  }

  Future<void> _handleWebAuth(HttpRequest req, InternetAddress remoteAddr) async {
    if (!_settings.webAccessEnabled || !_settings.remoteEnabled || !_settings.hasPassword) {
      req.response.statusCode = HttpStatus.forbidden;
      await _jsonResponse(req.response, {'error': '被控端未开启 Web 接入或未设置访问密码'});
      return;
    }
    final ipKey = _cleanIp(remoteAddr);
    final penalty = _authFailuresByIp[ipKey];
    if (penalty != null && DateTime.now().isBefore(penalty.blockedUntil)) {
      final waitSec = penalty.blockedUntil.difference(DateTime.now()).inSeconds + 1;
      req.response.statusCode = HttpStatus.tooManyRequests;
      await _jsonResponse(req.response, {'error': '密码错误次数过多，请 $waitSec 秒后重试'});
      return;
    }

    final body = await _readJsonBody(req);
    final password = body['password'] as String? ?? '';
    if (!_settings.verifyPassword(password)) {
      final prev = penalty?.failures ?? 0;
      final nextFailures = prev + 1;
      final blockSecs = nextFailures >= 4 ? (1 << (nextFailures - 3)).clamp(2, 60) : 0;
      _authFailuresByIp[ipKey] = (
        failures: nextFailures,
        blockedUntil: DateTime.now().add(Duration(seconds: blockSecs)),
      );
      req.response.statusCode = HttpStatus.unauthorized;
      await _jsonResponse(req.response, {'error': '访问密码错误'});
      return;
    }

    _authFailuresByIp.remove(ipKey);
    final token = generatePairToken();
    _webTokens.removeWhere((_, v) => DateTime.now().isAfter(v.expiresAt));
    _webTokens[token] = (
      expiresAt: DateTime.now().add(const Duration(hours: 2)),
      canControl: _settings.webPermissionProfile == WebPermissionProfile.control,
    );
    await _jsonResponse(req.response, {'token': token});
  }

  ({bool authorized, bool canControl, String? peerFingerprint}) _verifyRequestAuth(HttpRequest req) {
    final webToken = req.uri.queryParameters['webToken'];
    if (webToken != null && webToken.isNotEmpty) {
      final entry = _webTokens[webToken];
      if (entry != null && DateTime.now().isBefore(entry.expiresAt)) {
        return (authorized: true, canControl: entry.canControl, peerFingerprint: null);
      }
      return (authorized: false, canControl: false, peerFingerprint: null);
    }

    final clientFp = (req.headers.value('x-unidesk-fp') ?? req.uri.queryParameters['fp'] ?? '').trim().toUpperCase();
    final tsRaw = req.headers.value('x-unidesk-ts') ?? req.uri.queryParameters['ts'] ?? '';
    final signature = req.headers.value('x-unidesk-sig') ?? req.uri.queryParameters['sig'] ?? '';
    final passwordHeader = req.headers.value('x-unidesk-pwd');

    if (clientFp.isNotEmpty && signature.isNotEmpty) {
      final ts = int.tryParse(tsRaw);
      final nowSec = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (ts != null && (nowSec - ts).abs() <= 180) {
        final pairToken = _lookupPairToken(clientFp);
        final serverFp = (_securityContext?.certificateHash ?? '').toUpperCase();
        if (pairToken != null && pairToken.isNotEmpty) {
          final expected = computeRemoteAuthHmac(
            pairToken: pairToken,
            clientFingerprint: clientFp,
            serverFingerprint: serverFp,
            timestampSec: ts,
            path: req.uri.path,
          );
          if (constantTimeEquals(expected, signature)) {
            return (authorized: true, canControl: true, peerFingerprint: clientFp);
          }
        }
      }
    }

    if (passwordHeader != null && passwordHeader.isNotEmpty && _settings.verifyPassword(passwordHeader)) {
      return (authorized: true, canControl: true, peerFingerprint: clientFp.isEmpty ? null : clientFp);
    }

    return (authorized: false, canControl: false, peerFingerprint: null);
  }

  Future<void> _handleFileDownload(HttpRequest req) async {
    if (!_settings.remoteEnabled) {
      req.response.statusCode = HttpStatus.forbidden;
      await req.response.close();
      return;
    }
    final auth = _verifyRequestAuth(req);
    if (!auth.authorized || !auth.canControl) {
      req.response.statusCode = HttpStatus.unauthorized;
      await req.response.close();
      return;
    }
    final targetPath = req.uri.queryParameters['path'];
    if (targetPath == null || targetPath.isEmpty) {
      req.response.statusCode = HttpStatus.badRequest;
      await req.response.close();
      return;
    }
    final file = File(targetPath);
    if (!await file.exists()) {
      req.response.statusCode = HttpStatus.notFound;
      await req.response.close();
      return;
    }
    final stat = await file.stat();
    req.response.headers.contentType = ContentType.binary;
    req.response.contentLength = stat.size;
    await req.response.addStream(file.openRead());
    await req.response.close();
  }

  Future<void> _handleFileUpload(HttpRequest req) async {
    if (!_settings.remoteEnabled) {
      req.response.statusCode = HttpStatus.forbidden;
      await req.response.close();
      return;
    }
    final auth = _verifyRequestAuth(req);
    if (!auth.authorized || !auth.canControl) {
      req.response.statusCode = HttpStatus.unauthorized;
      await req.response.close();
      return;
    }
    final dirPath = req.uri.queryParameters['dir'];
    final fileName = req.uri.queryParameters['name'];
    if (dirPath == null || dirPath.isEmpty || fileName == null || fileName.isEmpty) {
      req.response.statusCode = HttpStatus.badRequest;
      await _jsonResponse(req.response, {'error': '缺少目标目录或文件名'});
      return;
    }
    final safeBaseName = p.basename(fileName);
    final destFile = File(p.join(dirPath, safeBaseName));
    await destFile.parent.create(recursive: true);
    final sink = destFile.openWrite();
    try {
      await sink.addStream(req);
      await sink.flush();
    } finally {
      await sink.close();
    }
    await _jsonResponse(req.response, {'ok': true, 'path': destFile.path});
  }

  Future<void> _handleWebSocketUpgrade(HttpRequest req, InternetAddress remoteAddr) async {
    if (!_settings.remoteEnabled) {
      req.response.statusCode = HttpStatus.forbidden;
      await _jsonResponse(req.response, {'error': '对方设备当前已关闭「可被远程」开关'});
      return;
    }
    final auth = _verifyRequestAuth(req);
    if (!auth.authorized) {
      req.response.statusCode = HttpStatus.unauthorized;
      await _jsonResponse(req.response, {'error': '未配对或访问凭据已失效，请重新配对'});
      return;
    }

    final ws = await WebSocketTransformer.upgrade(req);
    ws.pingInterval = const Duration(seconds: 15);
    _activeRemoteSessions++;
    _logger.info('Remote session connected from ${_cleanIp(remoteAddr)} (control=${auth.canControl})');

    final handler = _HostWsSessionHandler(
      ws: ws,
      canControl: auth.canControl,
      deviceAlias: _getAlias(),
    );
    await handler.run();
    _activeRemoteSessions = (_activeRemoteSessions - 1).clamp(0, 9999);
  }

  static String _cleanIp(InternetAddress addr) {
    final raw = addr.address;
    if (raw.startsWith('::ffff:')) {
      return raw.substring(7);
    }
    return raw;
  }

  static Future<Map<String, dynamic>> _readJsonBody(HttpRequest req) async {
    final text = await utf8.decoder.bind(req).join();
    if (text.trim().isEmpty) {
      return {};
    }
    final decoded = jsonDecode(text);
    return decoded is Map<String, dynamic> ? decoded : {};
  }

  static Future<void> _jsonResponse(HttpResponse res, Map<String, dynamic> data) async {
    res.headers.contentType = ContentType.json;
    res.write(jsonEncode(data));
    await res.close();
  }
}

class _HostWsSessionHandler {
  final WebSocket ws;
  final bool canControl;
  final String deviceAlias;

  bool _closed = false;
  bool _desktopStreaming = false;
  int _displayIndex = 0;
  RemoteQualityPreset _quality = RemoteQualityPreset.balanced;
  bool _forceKeyframe = true;

  bool _cameraStreaming = false;
  bool _frontCamera = false;

  bool _voiceStreaming = false;
  Process? _terminalProcess;
  StreamSubscription<List<int>>? _termStdoutSub;
  StreamSubscription<List<int>>? _termStderrSub;

  _HostWsSessionHandler({
    required this.ws,
    required this.canControl,
    required this.deviceAlias,
  });

  Future<void> run() async {
    final caps = await RemoteNativeBridge.getCapabilities();
    _sendJson({
      'type': 'hello',
      'alias': deviceAlias,
      'platform': Platform.operatingSystem,
      'canControl': canControl,
      'screenCaptureGranted': caps.screenCaptureGranted,
      'inputControlGranted': caps.inputControlGranted,
      'displays': caps.displays.map((d) => d.toJson()).toList(),
    });

    try {
      await for (final data in ws) {
        if (_closed) {
          break;
        }
        if (data is String) {
          await _onTextMessage(data);
        } else if (data is List<int>) {
          // Incoming binary frames from client are PCM voice audio chunks.
          if (canControl) {
            await RemoteNativeBridge.playAudioChunk(Uint8List.fromList(data));
          }
        }
      }
    } catch (e) {
      _logger.fine('Remote WS session ended: $e');
    } finally {
      await _cleanup();
    }
  }

  void _sendJson(Map<String, dynamic> msg) {
    if (_closed || ws.readyState != WebSocket.open) {
      return;
    }
    try {
      ws.add(jsonEncode(msg));
    } catch (_) {}
  }

  void _sendBinary(Uint8List bytes) {
    if (_closed || ws.readyState != WebSocket.open) {
      return;
    }
    try {
      ws.add(bytes);
    } catch (_) {}
  }

  Future<void> _onTextMessage(String raw) async {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      return;
    }
    final type = decoded['type'] as String? ?? '';
    switch (type) {
      case 'ping':
        _sendJson({'type': 'pong', 'ts': decoded['ts']});
      case 'start_desktop':
        _displayIndex = (decoded['displayIndex'] as num?)?.toInt() ?? 0;
        _quality = RemoteQualityPreset.fromName(decoded['quality'] as String?);
        _forceKeyframe = true;
        if (Platform.isAndroid) {
          final caps = await RemoteNativeBridge.getCapabilities();
          if (!caps.screenCaptureGranted) {
            _sendJson({'type': 'status', 'message': '正在请求被控端安卓屏幕共享授权...'});
            final granted = await RemoteNativeBridge.requestScreenCapturePermission();
            if (!granted) {
              _sendJson({'type': 'error', 'message': '被控端未授予屏幕录制权限'});
              return;
            }
          }
        }
        final displays = await RemoteNativeBridge.getDisplays();
        _sendJson({
          'type': 'displays',
          'displays': displays.map((d) => d.toJson()).toList(),
        });
        if (!_desktopStreaming) {
          _desktopStreaming = true;
          unawaited(_runDesktopCaptureLoop());
        }
      case 'config_desktop':
        _displayIndex = (decoded['displayIndex'] as num?)?.toInt() ?? _displayIndex;
        _quality = RemoteQualityPreset.fromName(decoded['quality'] as String?);
        _forceKeyframe = true;
      case 'stop_desktop':
        _desktopStreaming = false;
      case 'mouse':
        if (!canControl) return;
        await RemoteNativeBridge.injectMouse(
          action: decoded['action'] as String? ?? 'move',
          normX: (decoded['x'] as num?)?.toDouble() ?? 0,
          normY: (decoded['y'] as num?)?.toDouble() ?? 0,
          displayIndex: _displayIndex,
          button: decoded['button'] as String? ?? 'left',
          deltaX: (decoded['deltaX'] as num?)?.toDouble() ?? 0,
          deltaY: (decoded['deltaY'] as num?)?.toDouble() ?? 0,
        );
      case 'gesture':
        if (!canControl) return;
        await RemoteNativeBridge.injectGesture(
          gesture: decoded['gesture'] as String? ?? 'tap',
          normX1: (decoded['x1'] as num?)?.toDouble() ?? 0,
          normY1: (decoded['y1'] as num?)?.toDouble() ?? 0,
          normX2: (decoded['x2'] as num?)?.toDouble() ?? 0,
          normY2: (decoded['y2'] as num?)?.toDouble() ?? 0,
          durationMs: (decoded['durationMs'] as num?)?.toInt() ?? 220,
        );
      case 'key':
        if (!canControl) return;
        final rawMods = (decoded['modifiers'] as List<dynamic>?) ?? const [];
        await RemoteNativeBridge.injectKey(
          key: decoded['key'] as String? ?? '',
          down: decoded['down'] as bool? ?? true,
          modifiers: rawMods.whereType<String>().toList(),
        );
      case 'text_input':
        if (!canControl) return;
        await RemoteNativeBridge.injectText(decoded['text'] as String? ?? '');
      case 'sys_action':
        if (!canControl) return;
        await RemoteNativeBridge.performSystemAction(decoded['action'] as String? ?? '');
      case 'clipboard_get':
        if (!canControl) return;
        final data = await Clipboard.getData(Clipboard.kTextPlain);
        _sendJson({'type': 'clipboard_data', 'text': data?.text ?? ''});
      case 'clipboard_set':
        if (!canControl) return;
        final text = decoded['text'] as String? ?? '';
        await Clipboard.setData(ClipboardData(text: text));
      case 'fs_roots':
        if (!canControl) return;
        await _handleFsRoots(decoded['reqId'] as String? ?? '');
      case 'fs_list':
        if (!canControl) return;
        await _handleFsList(
          reqId: decoded['reqId'] as String? ?? '',
          dirPath: decoded['path'] as String? ?? '',
          showHidden: decoded['showHidden'] as bool? ?? false,
        );
      case 'fs_mkdir':
        if (!canControl) return;
        await _handleFsMkdir(
          reqId: decoded['reqId'] as String? ?? '',
          dirPath: decoded['path'] as String? ?? '',
        );
      case 'fs_rename':
        if (!canControl) return;
        await _handleFsRename(
          reqId: decoded['reqId'] as String? ?? '',
          oldPath: decoded['oldPath'] as String? ?? '',
          newName: decoded['newName'] as String? ?? '',
        );
      case 'fs_delete':
        if (!canControl) return;
        await _handleFsDelete(
          reqId: decoded['reqId'] as String? ?? '',
          targetPath: decoded['path'] as String? ?? '',
        );
      case 'term_start':
        if (!canControl) return;
        await _startTerminal();
      case 'term_input':
        if (!canControl) return;
        final input = decoded['data'] as String? ?? '';
        _terminalProcess?.stdin.add(utf8.encode(input));
      case 'term_kill':
        _killTerminal();
      case 'cam_start':
        if (!canControl) return;
        _frontCamera = decoded['front'] as bool? ?? false;
        if (Platform.isAndroid) {
          await RemoteNativeBridge.requestMediaPermissions(camera: true, audio: false);
        }
        if (!_cameraStreaming) {
          _cameraStreaming = true;
          unawaited(_runCameraLoop());
        }
      case 'cam_switch':
        _frontCamera = decoded['front'] as bool? ?? !_frontCamera;
      case 'cam_stop':
        _cameraStreaming = false;
      case 'voice_start':
        if (!canControl) return;
        if (Platform.isAndroid) {
          await RemoteNativeBridge.requestMediaPermissions(camera: false, audio: true);
        }
        final started = await RemoteNativeBridge.startAudioStream();
        if (started && !_voiceStreaming) {
          _voiceStreaming = true;
          unawaited(_runVoiceLoop());
        } else if (!started) {
          _sendJson({'type': 'error', 'message': '无法开启被控端麦克风音频流'});
        }
      case 'voice_stop':
        _voiceStreaming = false;
        await RemoteNativeBridge.stopAudioStream();
    }
  }

  Future<void> _runDesktopCaptureLoop() async {
    while (!_closed && _desktopStreaming && ws.readyState == WebSocket.open) {
      final sw = Stopwatch()..start();
      final force = _forceKeyframe;
      _forceKeyframe = false;
      final frame = await RemoteNativeBridge.captureScreen(
        displayIndex: _displayIndex,
        maxWidth: _quality.maxWidth,
        quality: _quality.jpegQuality,
        forceKeyframe: force,
      );
      if (frame != null && !frame.unchanged && frame.jpegBytes != null && frame.jpegBytes!.isNotEmpty) {
        _sendBinary(frame.jpegBytes!);
      }
      final targetIntervalMs = (1000 / _quality.fps).round();
      final elapsed = sw.elapsedMilliseconds;
      final waitMs = (targetIntervalMs - elapsed).clamp(8, 250);
      await Future<void>.delayed(Duration(milliseconds: waitMs));
    }
  }

  Future<void> _runCameraLoop() async {
    while (!_closed && _cameraStreaming && ws.readyState == WebSocket.open) {
      final jpg = await RemoteNativeBridge.captureCameraFrame(frontCamera: _frontCamera, quality: 65);
      if (jpg != null && jpg.isNotEmpty) {
        _sendJson({
          'type': 'cam_frame',
          'b64': base64Encode(jpg),
        });
      }
      await Future<void>.delayed(const Duration(milliseconds: 140));
    }
  }

  Future<void> _runVoiceLoop() async {
    while (!_closed && _voiceStreaming && ws.readyState == WebSocket.open) {
      final chunk = await RemoteNativeBridge.readAudioChunk();
      if (chunk != null && chunk.isNotEmpty) {
        _sendJson({
          'type': 'voice_pcm',
          'b64': base64Encode(chunk),
        });
      } else {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
    }
  }

  Future<void> _handleFsRoots(String reqId) async {
    final roots = <RemoteFileEntry>[];
    if (Platform.isWindows) {
      for (var code = 65; code <= 90; code++) {
        final letter = String.fromCharCode(code);
        final drivePath = '$letter:\\';
        if (await Directory(drivePath).exists()) {
          roots.add(
            RemoteFileEntry(
              name: '本地磁盘 ($letter:)',
              path: drivePath,
              isDirectory: true,
              isDrive: true,
              size: 0,
            ),
          );
        }
      }
      final userProfile = Platform.environment['USERPROFILE'];
      if (userProfile != null && userProfile.isNotEmpty) {
        for (final sub in [('桌面', 'Desktop'), ('下载', 'Downloads'), ('文档', 'Documents')]) {
          final pth = p.join(userProfile, sub.$2);
          if (await Directory(pth).exists()) {
            roots.add(RemoteFileEntry(name: sub.$1, path: pth, isDirectory: true, size: 0));
          }
        }
      }
    } else if (Platform.isAndroid) {
      for (final item in [
        ('内部存储', '/storage/emulated/0'),
        ('下载 (Download)', '/storage/emulated/0/Download'),
        ('相册 (DCIM)', '/storage/emulated/0/DCIM'),
        ('图片 (Pictures)', '/storage/emulated/0/Pictures'),
      ]) {
        if (await Directory(item.$2).exists()) {
          roots.add(RemoteFileEntry(name: item.$1, path: item.$2, isDirectory: true, isDrive: true, size: 0));
        }
      }
    } else {
      roots.add(const RemoteFileEntry(name: '根目录 /', path: '/', isDirectory: true, isDrive: true, size: 0));
    }
    _sendJson({
      'type': 'fs_res',
      'reqId': reqId,
      'entries': roots.map((e) => e.toJson()).toList(),
    });
  }

  Future<void> _handleFsList({
    required String reqId,
    required String dirPath,
    required bool showHidden,
  }) async {
    try {
      final dir = Directory(dirPath);
      if (!await dir.exists()) {
        _sendJson({'type': 'fs_res', 'reqId': reqId, 'error': '目录不存在：$dirPath'});
        return;
      }
      final entries = <RemoteFileEntry>[];
      await for (final entity in dir.list(followLinks: false)) {
        final name = p.basename(entity.path);
        if (!showHidden && name.startsWith('.')) {
          continue;
        }
        try {
          final stat = await entity.stat();
          entries.add(
            RemoteFileEntry(
              name: name,
              path: entity.path,
              isDirectory: stat.type == FileSystemEntityType.directory,
              size: stat.size,
              modifiedAt: stat.modified,
            ),
          );
        } catch (_) {}
      }
      entries.sort((a, b) {
        if (a.isDirectory != b.isDirectory) {
          return a.isDirectory ? -1 : 1;
        }
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      _sendJson({
        'type': 'fs_res',
        'reqId': reqId,
        'path': dir.path,
        'entries': entries.map((e) => e.toJson()).toList(),
      });
    } catch (e) {
      _sendJson({'type': 'fs_res', 'reqId': reqId, 'error': '读取目录失败：$e'});
    }
  }

  Future<void> _handleFsMkdir({required String reqId, required String dirPath}) async {
    try {
      await Directory(dirPath).create(recursive: true);
      _sendJson({'type': 'fs_res', 'reqId': reqId, 'ok': true});
    } catch (e) {
      _sendJson({'type': 'fs_res', 'reqId': reqId, 'error': '新建文件夹失败：$e'});
    }
  }

  Future<void> _handleFsRename({
    required String reqId,
    required String oldPath,
    required String newName,
  }) async {
    try {
      final safeName = p.basename(newName);
      final newPath = p.join(p.dirname(oldPath), safeName);
      final type = await FileSystemEntity.type(oldPath);
      if (type == FileSystemEntityType.directory) {
        await Directory(oldPath).rename(newPath);
      } else {
        await File(oldPath).rename(newPath);
      }
      _sendJson({'type': 'fs_res', 'reqId': reqId, 'ok': true});
    } catch (e) {
      _sendJson({'type': 'fs_res', 'reqId': reqId, 'error': '重命名失败：$e'});
    }
  }

  Future<void> _handleFsDelete({required String reqId, required String targetPath}) async {
    try {
      final type = await FileSystemEntity.type(targetPath);
      if (type == FileSystemEntityType.directory) {
        await Directory(targetPath).delete(recursive: true);
      } else if (type != FileSystemEntityType.notFound) {
        await File(targetPath).delete();
      }
      _sendJson({'type': 'fs_res', 'reqId': reqId, 'ok': true});
    } catch (e) {
      _sendJson({'type': 'fs_res', 'reqId': reqId, 'error': '删除失败：$e'});
    }
  }

  Future<void> _startTerminal() async {
    _killTerminal();
    try {
      final executable = Platform.isWindows ? 'powershell.exe' : '/system/bin/sh';
      final args = Platform.isWindows ? const ['-NoLogo', '-ExecutionPolicy', 'Bypass'] : const <String>[];
      final proc = await Process.start(
        executable,
        args,
        runInShell: false,
        environment: {
          ...Platform.environment,
          'TERM': 'xterm-256color',
        },
      );
      _terminalProcess = proc;
      _sendJson({
        'type': 'term_out',
        'data': '已连接远程终端 ($executable, PID ${proc.pid})\r\n',
      });
      _termStdoutSub = proc.stdout.listen((chunk) {
        _sendJson({'type': 'term_out', 'data': utf8.decode(chunk, allowMalformed: true)});
      });
      _termStderrSub = proc.stderr.listen((chunk) {
        _sendJson({'type': 'term_out', 'data': utf8.decode(chunk, allowMalformed: true)});
      });
      unawaited(
        proc.exitCode.then((code) {
          _sendJson({'type': 'term_exit', 'code': code});
        }),
      );
    } catch (e) {
      _sendJson({'type': 'term_out', 'data': '启动终端失败：$e\r\n'});
    }
  }

  void _killTerminal() {
    unawaited(_termStdoutSub?.cancel() ?? Future.value());
    unawaited(_termStderrSub?.cancel() ?? Future.value());
    _termStdoutSub = null;
    _termStderrSub = null;
    _terminalProcess?.kill();
    _terminalProcess = null;
  }

  Future<void> _cleanup() async {
    _closed = true;
    _desktopStreaming = false;
    _cameraStreaming = false;
    if (_voiceStreaming) {
      _voiceStreaming = false;
      await RemoteNativeBridge.stopAudioStream();
    }
    _killTerminal();
    try {
      await ws.close();
    } catch (_) {}
  }
}
