import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/chat/chat_trust_dialog.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/provider/security_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/remote/remote_client.dart';
import 'package:localsend_app/remote/remote_host_server.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:localsend_app/remote/remote_native_bridge.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_app/util/native/tray_helper.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:routerino/routerino.dart';
import 'package:uuid/uuid.dart';
import 'package:window_manager/window_manager.dart';

final _logger = Logger('RemoteService');
const _uuid = Uuid();

class RemoteState {
  final bool initialized;
  final RemoteHostSettings settings;
  final bool serverRunning;
  final int? listeningPort;
  final String? serverError;
  final NativeHostCapabilities capabilities;
  final List<String> localIps;
  final Map<String, RemoteClientSession> sessions;
  final String? activeSessionId;

  const RemoteState({
    this.initialized = false,
    this.settings = const RemoteHostSettings(),
    this.serverRunning = false,
    this.listeningPort,
    this.serverError,
    this.capabilities = const NativeHostCapabilities(),
    this.localIps = const [],
    this.sessions = const {},
    this.activeSessionId,
  });

  RemoteState copyWith({
    bool? initialized,
    RemoteHostSettings? settings,
    bool? serverRunning,
    int? listeningPort,
    String? serverError,
    bool clearServerError = false,
    NativeHostCapabilities? capabilities,
    List<String>? localIps,
    Map<String, RemoteClientSession>? sessions,
    String? activeSessionId,
    bool clearActiveSession = false,
  }) {
    return RemoteState(
      initialized: initialized ?? this.initialized,
      settings: settings ?? this.settings,
      serverRunning: serverRunning ?? this.serverRunning,
      listeningPort: listeningPort ?? this.listeningPort,
      serverError: clearServerError ? null : (serverError ?? this.serverError),
      capabilities: capabilities ?? this.capabilities,
      localIps: localIps ?? this.localIps,
      sessions: sessions ?? this.sessions,
      activeSessionId: clearActiveSession ? null : (activeSessionId ?? this.activeSessionId),
    );
  }
}

final remoteProvider = NotifierProvider<RemoteService, RemoteState>((ref) {
  return RemoteService();
});

class RemoteService extends Notifier<RemoteState> {
  final RemoteHostServer _hostServer = RemoteHostServer();

  void setRemoteClipboardCallback(RemoteClipboardCallback? callback) {
    _hostServer.setRemoteClipboardCallback(callback);
  }

  @override
  RemoteState init() => const RemoteState();

  Future<File> _settingsFile() async {
    final root = await getApplicationSupportDirectory();
    final dir = Directory(p.join(root.path, 'localsend_chat'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File(p.join(dir.path, 'remote_settings.json'));
  }

  Future<void> initialize() async {
    if (state.initialized) {
      return;
    }
    var loadedSettings = const RemoteHostSettings();
    try {
      final file = await _settingsFile();
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          loadedSettings = RemoteHostSettings.fromJson(jsonDecode(raw) as Map<String, dynamic>);
        }
      }
    } catch (e) {
      _logger.warning('Failed to load remote settings', e);
    }

    final caps = await RemoteNativeBridge.getCapabilities();
    final ips = await _discoverLocalIps();
    state = state.copyWith(
      initialized: true,
      settings: loadedSettings,
      capabilities: caps,
      localIps: ips,
    );

    await restartHostServer();
  }

  Future<void> refreshCapabilities() async {
    final caps = await RemoteNativeBridge.getCapabilities();
    final ips = await _discoverLocalIps();
    state = state.copyWith(capabilities: caps, localIps: ips);
  }

  Future<List<String>> _discoverLocalIps() async {
    final out = <String>[];
    try {
      final interfaces = await NetworkInterface.list();
      for (final iface in interfaces) {
        for (final addr in iface.addresses) {
          if (!addr.isLoopback && !addr.isLinkLocal) {
            out.add(addr.address);
          }
        }
      }
    } catch (_) {}
    return out;
  }

  Future<void> updateHostSettings(RemoteHostSettings next, {bool restartServer = false}) async {
    state = state.copyWith(settings: next);
    try {
      final file = await _settingsFile();
      await file.writeAsString(jsonEncode(next.toJson()), flush: true);
    } catch (e) {
      _logger.warning('Failed to save remote settings', e);
    }
    if (restartServer || !_hostServer.isRunning) {
      await restartHostServer();
    } else {
      _hostServer.updateSettings(next);
    }
  }

  Future<void> restartHostServer() async {
    final securityContext = ref.read(securityProvider);
    try {
      await _hostServer.start(
        securityContext: securityContext,
        settings: state.settings,
        getAlias: () => ref.read(settingsProvider).alias,
        getDeviceModel: () => ref.read(deviceInfoProvider).deviceModel,
        getDeviceType: () => ref.read(deviceInfoProvider).deviceType.name,
        getLocalSendPort: () => ref.read(settingsProvider).port,
        lookupPairToken: (fp) => ref.read(chatProvider).peers[fp]?.pairToken,
        onPairRequest: _handleIncomingPairRequest,
        onPairComplete: _handleIncomingPairComplete,
        onUnpairReceived: (fp) async {
          await ref.notifier(chatProvider).setPeerTrusted(
                fingerprint: fp,
                trusted: false,
                clearPairToken: true,
              );
        },
      );
      state = state.copyWith(
        serverRunning: true,
        listeningPort: _hostServer.boundPort,
        clearServerError: true,
      );
    } catch (e, st) {
      _logger.severe('Failed to start RemoteHostServer', e, st);
      state = state.copyWith(
        serverRunning: false,
        serverError: e.toString(),
      );
    }
  }

  Future<bool> _handleIncomingPairRequest({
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
  }) async {
    final chatService = ref.notifier(chatProvider);
    if (chatService.isPeerTrusted(senderFingerprint)) {
      await chatService.setPeerTrusted(
        fingerprint: senderFingerprint,
        trusted: true,
        pairToken: pairToken,
        alias: senderAlias,
        deviceModel: senderDeviceModel,
        deviceType: senderDeviceType,
        platform: senderPlatform,
        ip: senderIp,
        port: senderLocalSendPort,
        remotePort: senderRemotePort,
        macAddress: senderMacAddress,
      );
      return true;
    }

    if (checkPlatformHasTray() &&
        (await windowManager.isMinimized() || !(await windowManager.isVisible()) || !(await windowManager.isFocused()))) {
      await showFromTray();
    }

    final completer = Completer<bool>();
    final trustRequest = PendingChatTrustRequest(
      sessionId: _uuid.v4(),
      senderFingerprint: senderFingerprint,
      senderAlias: senderAlias,
      senderDeviceModel: senderDeviceModel,
      senderIp: senderIp,
      previewSummary: requestSummary,
      onAcceptAndTrust: () async {
        chatService.setPendingTrustRequest(null);
        await chatService.setPeerTrusted(
          fingerprint: senderFingerprint,
          trusted: true,
          pairToken: pairToken,
          alias: senderAlias,
          deviceModel: senderDeviceModel,
          deviceType: senderDeviceType,
          platform: senderPlatform,
          ip: senderIp,
          port: senderLocalSendPort,
          remotePort: senderRemotePort,
          macAddress: senderMacAddress,
        );
        if (!completer.isCompleted) {
          completer.complete(true);
        }
      },
      onDecline: () {
        chatService.setPendingTrustRequest(null);
        if (!completer.isCompleted) {
          completer.complete(false);
        }
      },
    );

    chatService.setPendingTrustRequest(trustRequest);
    unawaited(
      // ignore: use_build_context_synchronously
      ChatTrustDialog.show(Routerino.context, trustRequest).then(
        (_) {
          if (!completer.isCompleted) {
            trustRequest.onDecline();
          }
        },
        onError: (Object e, StackTrace st) {
          _logger.warning('Failed to display remote pairing ChatTrustDialog', e, st);
          if (!completer.isCompleted) {
            trustRequest.onDecline();
          }
        },
      ),
    );
    return completer.future;
  }

  Future<void> _handleIncomingPairComplete({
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
  }) async {
    await ref.notifier(chatProvider).setPeerTrusted(
          fingerprint: peerFingerprint,
          trusted: true,
          pairToken: pairToken,
          alias: peerAlias,
          deviceModel: peerDeviceModel,
          deviceType: peerDeviceType,
          platform: peerPlatform,
          ip: peerIp,
          port: peerLocalSendPort,
          remotePort: peerRemotePort,
          macAddress: peerMacAddress,
        );
  }

  /// Ensures bidirectional pairing with the target peer (prompting the peer only on the very first time),
  /// then opens or reuses a live [RemoteClientSession].
  Future<RemoteClientSession> ensurePairedAndOpenSession({
    required String peerFingerprint,
    String? overrideHost,
    int? overrideRemotePort,
    String? fallbackPassword,
    bool autoStartDesktop = true,
  }) async {
    final chatState = ref.read(chatProvider);
    final onlineDevice = ref.read(nearbyDevicesProvider).devices[peerFingerprint];
    var peer = chatState.peers[peerFingerprint];

    String? bestOnlineIp = onlineDevice?.ip;
    if (onlineDevice != null && state.localIps.isNotEmpty) {
      final mySlash24 = state.localIps
          .where((ip) => ip.split('.').length == 4)
          .map((ip) => '${ip.substring(0, ip.lastIndexOf('.'))}.')
          .toSet();
      final mySlash16 = state.localIps
          .where((ip) => ip.split('.').length == 4)
          .map((ip) {
            final parts = ip.split('.');
            return '${parts[0]}.${parts[1]}.';
          })
          .toSet();
      String? slash16Match;
      String? anyIpv4Match;
      for (final ch in onlineDevice.channels) {
        if (ch is HttpChannel) {
          if (mySlash24.any((pfx) => ch.host.startsWith(pfx))) {
            bestOnlineIp = ch.host;
            slash16Match = null;
            anyIpv4Match = null;
            break;
          }
          if (slash16Match == null && mySlash16.any((pfx) => ch.host.startsWith(pfx))) {
            slash16Match = ch.host;
          }
          if (anyIpv4Match == null && !ch.host.contains(':')) {
            anyIpv4Match = ch.host;
          }
        }
      }
      bestOnlineIp = slash16Match ?? anyIpv4Match ?? bestOnlineIp;
    }

    final host = overrideHost ?? bestOnlineIp ?? peer?.lastIp;
    if (host == null || host.isEmpty) {
      throw const SocketException('对方设备当前不在线或缺少连接地址');
    }
    final remotePort = overrideRemotePort ?? peer?.remotePort ?? kDefaultRemotePort;

    // Reuse an already-connected session to the same peer if available and healthy.
    for (final existing in state.sessions.values) {
      if (existing.peerFingerprint == peerFingerprint && existing.connected) {
        if (autoStartDesktop) {
          existing.startDesktopStream();
        }
        state = state.copyWith(activeSessionId: existing.sessionId);
        return existing;
      }
    }

    final myInfo = ref.read(deviceFullInfoProvider);
    final caps = state.capabilities;
    String? pairToken = peer?.pairToken;

    // If not paired with a shared remote pairToken yet (and no explicit password override), run one-time pairing!
    if ((pairToken == null || pairToken.isEmpty || peer?.trusted != true) && (fallbackPassword == null || fallbackPassword.isEmpty)) {
      final proposedToken = generatePairToken();
      final probed = await RemoteProtocolClient.requestBidirectionalPairing(
        targetHost: host,
        targetRemotePort: remotePort,
        expectedTargetFingerprint: peerFingerprint,
        myFingerprint: myInfo.fingerprint,
        myAlias: myInfo.alias,
        myDeviceModel: myInfo.deviceModel,
        myDeviceType: myInfo.deviceType.name,
        myRemotePort: state.listeningPort ?? state.settings.remotePort,
        myLocalSendPort: myInfo.port,
        myMacAddress: caps.macAddresses.isNotEmpty ? caps.macAddresses.first : null,
        pairToken: proposedToken,
        summary: '请求建立双向配对（聊天文件互传 + 远程桌面控制）',
      );
      pairToken = proposedToken;
      await ref.notifier(chatProvider).setPeerTrusted(
            fingerprint: probed.fingerprint,
            trusted: true,
            pairToken: proposedToken,
            alias: probed.alias,
            deviceModel: probed.deviceModel,
            deviceType: probed.deviceType,
            platform: probed.platform,
            ip: host,
            port: probed.localSendPort,
            remotePort: probed.remotePort,
            macAddress: probed.macAddress,
          );
      peer = ref.read(chatProvider).peers[probed.fingerprint];
    }

    final sessionId = _uuid.v4();
    final session = RemoteClientSession(
      sessionId: sessionId,
      peerFingerprint: peerFingerprint.toUpperCase(),
      peerAlias: onlineDevice?.alias ?? peer?.alias ?? host,
      host: host,
      port: peer?.remotePort ?? remotePort,
      myFingerprint: myInfo.fingerprint.toUpperCase(),
      pairToken: pairToken,
      fallbackPassword: fallbackPassword,
    );

    final nextSessions = {...state.sessions, sessionId: session};
    state = state.copyWith(sessions: nextSessions, activeSessionId: sessionId);
    await session.connect(autoStartDesktop: autoStartDesktop);
    return session;
  }

  void selectActiveSession(String sessionId) {
    if (state.sessions.containsKey(sessionId)) {
      state = state.copyWith(activeSessionId: sessionId);
    }
  }

  Future<void> closeSession(String sessionId) async {
    final session = state.sessions[sessionId];
    if (session == null) {
      return;
    }
    await session.closeSession();
    final next = {...state.sessions}..remove(sessionId);
    final nextActive = state.activeSessionId == sessionId ? (next.keys.isNotEmpty ? next.keys.last : null) : state.activeSessionId;
    state = state.copyWith(
      sessions: next,
      activeSessionId: nextActive,
      clearActiveSession: nextActive == null,
    );
  }
}
