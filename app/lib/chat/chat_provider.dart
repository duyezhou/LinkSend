import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_storage.dart';
import 'package:localsend_app/desktop/drop_shelf_controller.dart';
import 'package:localsend_app/model/cross_file.dart';
import 'package:localsend_app/provider/device_info_provider.dart';
import 'package:localsend_app/provider/http_provider.dart';
import 'package:localsend_app/provider/message_alert_provider.dart';
import 'package:localsend_app/provider/network/nearby_devices_provider.dart';
import 'package:localsend_app/remote/remote_client.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:localsend_app/util/message_preview.dart';
import 'package:localsend_app/util/native/android_native_bridge.dart';
import 'package:localsend_app/util/native/context_menu_helper.dart';
import 'package:localsend_app/util/native/cross_file_converters.dart';
import 'package:localsend_isolates/isolate.dart';
import 'package:localsend_isolates/model/device.dart';
import 'package:localsend_isolates/model/dto/file_dto.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/rust/api/cancel.dart' as rust_cancel;
import 'package:localsend_isolates/rust/api/http.dart' as rust_http;
import 'package:localsend_isolates/rust/api/model.dart' as rust_model;
import 'package:localsend_isolates/util/rust.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:uuid/uuid.dart';

const _uuid = Uuid();
final _logger = Logger('ChatService');

class ChatState {
  final bool initialized;
  final Map<String, ChatPeer> peers;
  final Map<String, List<ChatMessage>> messagesByPeer;
  final String? selectedPeerFingerprint;
  final PendingChatTrustRequest? pendingTrustRequest;
  final DroppedChatPayload? pendingSharePayload;

  const ChatState({
    required this.initialized,
    required this.peers,
    required this.messagesByPeer,
    this.selectedPeerFingerprint,
    this.pendingTrustRequest,
    this.pendingSharePayload,
  });

  int get totalUnreadCount => peers.values.fold(0, (sum, peer) => sum + peer.unreadCount);

  ChatState copyWith({
    bool? initialized,
    Map<String, ChatPeer>? peers,
    Map<String, List<ChatMessage>>? messagesByPeer,
    String? selectedPeerFingerprint,
    bool clearSelectedPeer = false,
    PendingChatTrustRequest? pendingTrustRequest,
    bool clearPendingTrust = false,
    DroppedChatPayload? pendingSharePayload,
    bool clearPendingShare = false,
  }) {
    return ChatState(
      initialized: initialized ?? this.initialized,
      peers: peers ?? this.peers,
      messagesByPeer: messagesByPeer ?? this.messagesByPeer,
      selectedPeerFingerprint: clearSelectedPeer ? null : (selectedPeerFingerprint ?? this.selectedPeerFingerprint),
      pendingTrustRequest: clearPendingTrust ? null : (pendingTrustRequest ?? this.pendingTrustRequest),
      pendingSharePayload: clearPendingShare ? null : (pendingSharePayload ?? this.pendingSharePayload),
    );
  }
}

final chatProvider = NotifierProvider<ChatService, ChatState>((ref) {
  return ChatService();
});

class ChatService extends Notifier<ChatState> {
  final ChatStorage _storage;

  /// Maps (receiveSessionId:fileId) -> (peerFingerprint, chatMessageId, fileName)
  final Map<String, ({String peerFingerprint, String messageId, String fileName})> _incomingFileMap = {};

  /// Tracks which incoming file keys have incremented the Android transfer foreground service ref-count.
  final Set<String> _activeIncomingTransferKeys = {};

  /// Tracks which receive session IDs belong to silent chat transfers (so ReceiveController skips ProgressPage).
  final Set<String> _activeChatReceiveSessions = {};

  /// Sequential send queue so rapid consecutive drops never collide with Rust's single active session limit.
  Future<void> _sendQueue = Future.value();

  final Duration _prepareUploadTimeoutTrusted;
  final Duration _prepareUploadTimeoutUntrusted;
  final Duration _busyRetryDelay;

  ChatService({
    ChatStorage? storage,
    Duration prepareUploadTimeoutTrusted = const Duration(seconds: 20),
    Duration prepareUploadTimeoutUntrusted = const Duration(seconds: 95),
    Duration busyRetryDelay = const Duration(milliseconds: 800),
  }) : _storage = storage ?? ChatStorage(),
       _prepareUploadTimeoutTrusted = prepareUploadTimeoutTrusted,
       _prepareUploadTimeoutUntrusted = prepareUploadTimeoutUntrusted,
       _busyRetryDelay = busyRetryDelay;

  @override
  ChatState init() {
    return const ChatState(
      initialized: false,
      peers: {},
      messagesByPeer: {},
    );
  }

  Future<void> initialize() async {
    if (state.initialized) {
      return;
    }
    final peers = await _storage.loadPeers();
    final messagesByPeer = <String, List<ChatMessage>>{};
    for (final fp in peers.keys) {
      messagesByPeer[fp] = await _storage.loadMessages(fp);
    }
    state = state.copyWith(
      initialized: true,
      peers: peers,
      messagesByPeer: messagesByPeer,
    );
    _syncPlatformShortcuts(peers);
  }

  void _syncPlatformShortcuts(Map<String, ChatPeer> peers) {
    final sorted = peers.values.where((p) => p.trusted).toList()
      ..sort((a, b) {
        if (a.favorite != b.favorite) return a.favorite ? -1 : 1;
        final at = a.lastMessageAt?.millisecondsSinceEpoch ?? 0;
        final bt = b.lastMessageAt?.millisecondsSinceEpoch ?? 0;
        if (at != bt) return bt.compareTo(at);
        return a.alias.toLowerCase().compareTo(b.alias.toLowerCase());
      });
    if (Platform.isWindows) {
      final topPeers = sorted
          .take(3)
          .map((p) => ContextMenuPeer(fingerprint: p.fingerprint, alias: p.alias))
          .toList();
      unawaited(ContextMenuHelper.syncTopPeersIfEnabled(topPeers));
      unawaited(DropShelfController.instance.syncDevices());
    } else if (Platform.isAndroid) {
      final topAndroidPeers = sorted
          .take(4)
          .map((p) => (fingerprint: p.fingerprint, alias: p.alias))
          .toList();
      unawaited(AndroidNativeBridge.instance.syncDirectShareShortcuts(topAndroidPeers));
    }
  }

  bool isPeerTrusted(String? fingerprint) {
    if (fingerprint == null || fingerprint.isEmpty) {
      return false;
    }
    final normFp = fingerprint.trim().toUpperCase();
    return state.peers[normFp]?.trusted == true || state.peers[fingerprint]?.trusted == true;
  }

  bool isChatReceiveSession(String sessionId) => _activeChatReceiveSessions.contains(sessionId);

  void markChatReceiveSession(String sessionId) {
    _activeChatReceiveSessions.add(sessionId);
  }

  void unmarkChatReceiveSession(String sessionId) {
    _activeChatReceiveSessions.remove(sessionId);
    final prefix = '$sessionId:';
    _incomingFileMap.removeWhere((key, _) => key.startsWith(prefix));
    final danglingKeys = _activeIncomingTransferKeys.where((key) => key.startsWith(prefix)).toList();
    for (final key in danglingKeys) {
      _activeIncomingTransferKeys.remove(key);
      AndroidNativeBridge.instance.endTransfer();
    }
  }

  /// Marks all still-in-flight incoming file messages of [sessionId] as failed,
  /// persists the affected conversations, and clears tracking + Android FGS ref-counts.
  Future<void> failIncomingSession(
    String sessionId, {
    String error = '接收中断或超时',
  }) async {
    final prefix = '$sessionId:';
    final affectedPeers = <String>{};
    final entries = _incomingFileMap.entries.where((e) => e.key.startsWith(prefix)).toList();
    for (final entry in entries) {
      final info = entry.value;
      affectedPeers.add(info.peerFingerprint);
      _updateMessageInMemory(
        peerFingerprint: info.peerFingerprint,
        messageId: info.messageId,
        updater: (m) => m.status == ChatMessageStatus.sent
            ? m
            : m.copyWith(
                status: ChatMessageStatus.failed,
                errorMessage: error,
              ),
      );
    }
    unmarkChatReceiveSession(sessionId);
    for (final peerFp in affectedPeers) {
      await _persistMessages(peerFp);
    }
  }

  void setPendingTrustRequest(PendingChatTrustRequest? request) {
    state = request == null ? state.copyWith(clearPendingTrust: true) : state.copyWith(pendingTrustRequest: request);
  }

  void setPendingSharePayload(DroppedChatPayload? payload) {
    state = payload == null ? state.copyWith(clearPendingShare: true) : state.copyWith(pendingSharePayload: payload);
  }

  Future<void> selectPeer(String? fingerprint, {Device? onlineDevice}) async {
    if (fingerprint == null) {
      state = state.copyWith(clearSelectedPeer: true);
      return;
    }

    final normFp = fingerprint.trim().toUpperCase();
    final existing = state.peers[normFp] ?? state.peers[fingerprint];
    final updatedPeer =
        (existing ??
                ChatPeer(
                  fingerprint: normFp,
                  alias: onlineDevice?.alias ?? 'Unknown',
                  deviceModel: onlineDevice?.deviceModel,
                  deviceType: onlineDevice?.deviceType.name,
                  lastIp: onlineDevice?.ip,
                  lastPort: onlineDevice?.port,
                ))
            .copyWith(
              alias: onlineDevice?.alias,
              deviceModel: onlineDevice?.deviceModel,
              deviceType: onlineDevice?.deviceType.name,
              lastIp: onlineDevice?.ip,
              lastPort: onlineDevice?.port,
              unreadCount: 0,
            );

    final nextPeers = {...state.peers, normFp: updatedPeer};
    final loadedMessages = state.messagesByPeer[normFp] ?? await _storage.loadMessages(normFp);
    final nextMessages = {...state.messagesByPeer, normFp: loadedMessages};

    state = state.copyWith(
      peers: nextPeers,
      messagesByPeer: nextMessages,
      selectedPeerFingerprint: normFp,
    );
    await _storage.savePeers(nextPeers);
  }

  Future<void> setPeerTrusted({
    required String fingerprint,
    required bool trusted,
    String? pairToken,
    bool clearPairToken = false,
    String? alias,
    String? deviceModel,
    String? deviceType,
    String? platform,
    String? ip,
    int? port,
    int? remotePort,
    String? macAddress,
  }) async {
    final normFp = fingerprint.toUpperCase();
    final existing = state.peers[normFp];
    final updated =
        (existing ??
                ChatPeer(
                  fingerprint: normFp,
                  alias: alias ?? 'Unknown',
                  deviceModel: deviceModel,
                  deviceType: deviceType,
                  platform: platform,
                  lastIp: ip,
                  lastPort: port,
                  remotePort: remotePort ?? kDefaultRemotePort,
                  macAddress: macAddress,
                ))
            .copyWith(
              alias: alias,
              deviceModel: deviceModel,
              deviceType: deviceType,
              platform: platform,
              lastIp: ip,
              lastPort: port,
              remotePort: remotePort,
              pairToken: pairToken,
              clearPairToken: clearPairToken,
              macAddress: macAddress,
               trusted: trusted,
               trustedAt: trusted ? DateTime.now().toUtc() : existing?.trustedAt,
             );

    final nextPeers = {...state.peers, normFp: updated};
    state = state.copyWith(peers: nextPeers);
    await _storage.savePeers(nextPeers);
    _syncPlatformShortcuts(nextPeers);
  }

  /// Automatically persists updated IP / port / alias when an existing contact comes online on a new DHCP address.
  Future<void> syncOnlineDeviceEndpoint(Device device) async {
    final ip = device.ip?.trim();
    if (ip == null || ip.isEmpty) return;
    final normFp = device.fingerprint.toUpperCase();
    final existing = state.peers[normFp];
    if (existing == null) return;
    if (existing.lastIp == ip && existing.lastPort == device.port && existing.alias == device.alias) {
      return;
    }
    final updated = existing.copyWith(
      alias: device.alias,
      deviceModel: device.deviceModel ?? existing.deviceModel,
      deviceType: device.deviceType.name,
      lastIp: ip,
      lastPort: device.port,
    );
    final nextPeers = {...state.peers, normFp: updated};
    state = state.copyWith(peers: nextPeers);
    await _storage.savePeers(nextPeers);
  }

  Future<void> unpairPeer(String fingerprint, {String? onlineIp}) async {
    final normFp = fingerprint.toUpperCase();
    final existing = state.peers[normFp];
    final targetIp = onlineIp ?? existing?.lastIp;
    final token = existing?.pairToken;
    await setPeerTrusted(
      fingerprint: normFp,
      trusted: false,
      clearPairToken: true,
    );
    if (targetIp != null && targetIp.isNotEmpty && token != null && token.isNotEmpty) {
      final myFp = ref.read(deviceFullInfoProvider).fingerprint;
      unawaited(
        RemoteProtocolClient.notifyUnpair(
          targetHost: targetIp,
          targetRemotePort: existing?.remotePort ?? kDefaultRemotePort,
          targetFingerprint: normFp,
          myFingerprint: myFp,
          pairToken: token,
        ),
      );
    }
  }

  Future<void> deletePeer(String fingerprint, {String? onlineIp}) async {
    final normFp = fingerprint.toUpperCase();
    final existing = state.peers[normFp];
    final targetIp = onlineIp ?? existing?.lastIp;
    final token = existing?.pairToken;

    final nextPeers = {...state.peers}..remove(normFp);
    final nextMessages = {...state.messagesByPeer}..remove(normFp);
    final clearSelected = state.selectedPeerFingerprint?.toUpperCase() == normFp;

    state = state.copyWith(
      peers: nextPeers,
      messagesByPeer: nextMessages,
      clearSelectedPeer: clearSelected,
    );

    try {
      ref.redux(nearbyDevicesProvider).dispatch(RemoveFoundDeviceAction(normFp));
    } catch (_) {}

    await Future.wait([
      _storage.savePeers(nextPeers),
      _storage.clearMessages(normFp),
    ]);
    _syncPlatformShortcuts(nextPeers);

    if (targetIp != null && targetIp.isNotEmpty && token != null && token.isNotEmpty) {
      try {
        final myFp = ref.read(deviceFullInfoProvider).fingerprint;
        unawaited(
          RemoteProtocolClient.notifyUnpair(
            targetHost: targetIp,
            targetRemotePort: existing?.remotePort ?? kDefaultRemotePort,
            targetFingerprint: normFp,
            myFingerprint: myFp,
            pairToken: token,
          ),
        );
      } catch (_) {}
    }
  }

  Future<void> deleteMessage({
    required String peerFingerprint,
    required String messageId,
    bool deleteLocalFile = false,
  }) async {
    final normFp = peerFingerprint.toUpperCase();
    final existingList = state.messagesByPeer[normFp];
    if (existingList == null) {
      return;
    }
    final targetMsg = existingList.where((m) => m.id == messageId).firstOrNull;
    final nextList = existingList.where((m) => m.id != messageId).toList();
    final nextMessagesByPeer = {...state.messagesByPeer, normFp: nextList};

    final existingPeer = state.peers[normFp];
    final nextPeers = {...state.peers};
    if (existingPeer != null) {
      final lastMsg = nextList.isNotEmpty ? nextList.last : null;
      nextPeers[normFp] = ChatPeer(
        fingerprint: existingPeer.fingerprint,
        alias: existingPeer.alias,
        deviceModel: existingPeer.deviceModel,
        deviceType: existingPeer.deviceType,
        platform: existingPeer.platform,
        lastIp: existingPeer.lastIp,
        lastPort: existingPeer.lastPort,
        remotePort: existingPeer.remotePort,
        pairToken: existingPeer.pairToken,
        macAddress: existingPeer.macAddress,
        favorite: existingPeer.favorite,
        groupName: existingPeer.groupName,
        trusted: existingPeer.trusted,
        trustedAt: existingPeer.trustedAt,
        lastMessagePreview: lastMsg?.previewText,
        lastMessageAt: lastMsg?.createdAt,
        unreadCount: existingPeer.unreadCount,
      );
    }

    state = state.copyWith(
      peers: nextPeers,
      messagesByPeer: nextMessagesByPeer,
    );

    await Future.wait([
      _storage.savePeers(nextPeers),
      _storage.saveMessages(normFp, nextList),
    ]);

    if (deleteLocalFile && targetMsg?.filePath != null && !targetMsg!.filePath!.startsWith('content://')) {
      try {
        final f = File(targetMsg.filePath!);
        if (await f.exists()) {
          await f.delete();
        }
      } catch (_) {}
    }
  }

  Future<void> updatePeerOrganization({
    required String fingerprint,
    String? alias,
    bool? favorite,
    String? groupName,
    bool clearGroupName = false,
    String? macAddress,
  }) async {
    final normFp = fingerprint.toUpperCase();
    final existing = state.peers[normFp];
    final updated =
        (existing ??
                ChatPeer(
                  fingerprint: normFp,
                  alias: alias ?? 'Unknown',
                ))
            .copyWith(
              alias: alias,
              favorite: favorite,
              groupName: groupName,
              clearGroupName: clearGroupName,
              macAddress: macAddress,
            );
    final nextPeers = {...state.peers, normFp: updated};
    state = state.copyWith(peers: nextPeers);
    await _storage.savePeers(nextPeers);
    _syncPlatformShortcuts(nextPeers);
  }

  Future<void> registerProbedPeer(ProbedRemotePeer probed) async {
    final normFp = probed.fingerprint.toUpperCase();
    final existing = state.peers[normFp];
    final updated =
        (existing ??
                ChatPeer(
                  fingerprint: normFp,
                  alias: probed.alias,
                ))
            .copyWith(
              alias: probed.alias,
              deviceModel: probed.deviceModel,
              deviceType: probed.deviceType,
              platform: probed.platform,
              lastIp: probed.host,
              lastPort: probed.localSendPort,
              remotePort: probed.remotePort,
              macAddress: probed.macAddress,
            );
    final loadedMessages = state.messagesByPeer[normFp] ?? await _storage.loadMessages(normFp);
    final nextPeers = {...state.peers, normFp: updated};
    state = state.copyWith(
      peers: nextPeers,
      messagesByPeer: {...state.messagesByPeer, normFp: loadedMessages},
      selectedPeerFingerprint: normFp,
    );
    await _storage.savePeers(nextPeers);
  }

  Future<void> clearConversation(String peerFingerprint) async {
    final normFp = peerFingerprint.trim().toUpperCase();
    final nextMessages = {...state.messagesByPeer, normFp: <ChatMessage>[]};
    final existingPeer = state.peers[normFp] ?? state.peers[peerFingerprint];
    final nextPeers = {...state.peers};
    if (existingPeer != null) {
      nextPeers[normFp] = existingPeer.copyWith(
        lastMessagePreview: '',
        unreadCount: 0,
      );
    }
    state = state.copyWith(
      peers: nextPeers,
      messagesByPeer: nextMessages,
    );
    await _storage.clearMessages(normFp);
    await _storage.savePeers(nextPeers);
  }

  // ---------------------------------------------------------------------------
  // Incoming hooks (invoked by ReceiveController)
  // ---------------------------------------------------------------------------

  Future<void> recordIncomingTextMessage({
    required String peerFingerprint,
    required String peerAlias,
    String? deviceModel,
    String? deviceType,
    String? ip,
    int? port,
    required String rawMessage,
  }) async {
    final envelope = ChatWireEnvelope.tryDecode(rawMessage);
    final String msgId;
    final ChatMessageType msgType;
    final String text;
    final String? url;

    if (envelope != null) {
      msgId = envelope.id;
      msgType = envelope.type;
      text = envelope.text;
      url = envelope.url;
    } else {
      msgId = _uuid.v4();
      final standaloneUrl = detectStandaloneUrl(rawMessage);
      msgType = standaloneUrl != null ? ChatMessageType.link : ChatMessageType.text;
      text = rawMessage;
      url = standaloneUrl;
    }

    final msg = ChatMessage(
      id: msgId,
      peerFingerprint: peerFingerprint,
      direction: ChatMessageDirection.received,
      type: msgType,
      text: text,
      url: url,
      status: ChatMessageStatus.sent,
      progress: 1.0,
      createdAt: DateTime.now().toUtc(),
    );

    await _appendMessage(
      peerFingerprint: peerFingerprint,
      peerAlias: peerAlias,
      deviceModel: deviceModel,
      deviceType: deviceType,
      ip: ip,
      port: port,
      message: msg,
      incrementUnreadIfNotSelected: true,
    );
  }

  Future<void> registerIncomingFileMessage({
    required String sessionId,
    required String fileId,
    required String peerFingerprint,
    required String peerAlias,
    String? deviceModel,
    String? deviceType,
    String? ip,
    int? port,
    required String fileName,
    required int fileSize,
    required FileType fileType,
  }) async {
    final msgId = _uuid.v4();
    final incomingKey = '$sessionId:$fileId';
    _incomingFileMap[incomingKey] = (peerFingerprint: peerFingerprint, messageId: msgId, fileName: fileName);
    if (_activeIncomingTransferKeys.add(incomingKey)) {
      AndroidNativeBridge.instance.beginTransfer('正在接收：$fileName');
    }

    final type = fileType == FileType.image ? ChatMessageType.image : ChatMessageType.file;
    final msg = ChatMessage(
      id: msgId,
      peerFingerprint: peerFingerprint,
      direction: ChatMessageDirection.received,
      type: type,
      fileName: fileName,
      fileSize: fileSize,
      status: ChatMessageStatus.sending,
      progress: 0.0,
      createdAt: DateTime.now().toUtc(),
    );

    await _appendMessage(
      peerFingerprint: peerFingerprint,
      peerAlias: peerAlias,
      deviceModel: deviceModel,
      deviceType: deviceType,
      ip: ip,
      port: port,
      message: msg,
      incrementUnreadIfNotSelected: true,
    );
  }

  void updateIncomingFileProgress({
    required String sessionId,
    required String fileId,
    required double progress,
  }) {
    final entry = _incomingFileMap['$sessionId:$fileId'];
    if (entry == null) {
      return;
    }
    final clamped = progress.clamp(0.0, 1.0);
    AndroidNativeBridge.instance.reportTransferProgress('正在接收：${entry.fileName}', clamped);
    _updateMessageInMemory(
      peerFingerprint: entry.peerFingerprint,
      messageId: entry.messageId,
      updater: (m) => m.copyWith(
        status: ChatMessageStatus.sending,
        progress: clamped,
      ),
    );
  }

  Future<void> completeIncomingFile({
    required String sessionId,
    required String fileId,
    String? savedPath,
    String? error,
  }) async {
    final incomingKey = '$sessionId:$fileId';
    final entry = _incomingFileMap.remove(incomingKey);
    if (_activeIncomingTransferKeys.remove(incomingKey)) {
      AndroidNativeBridge.instance.endTransfer();
    }
    if (entry == null) {
      return;
    }
    _updateMessageInMemory(
      peerFingerprint: entry.peerFingerprint,
      messageId: entry.messageId,
      updater: (m) => m.copyWith(
        filePath: savedPath ?? m.filePath,
        status: error == null ? ChatMessageStatus.sent : ChatMessageStatus.failed,
        progress: error == null ? 1.0 : m.progress,
        errorMessage: error,
        clearError: error == null,
      ),
    );
    await _persistMessages(entry.peerFingerprint);
  }

  // ---------------------------------------------------------------------------
  // Outgoing send methods (serialized through _sendQueue)
  // ---------------------------------------------------------------------------

  Future<void> sendTextOrLink({
    required Device target,
    required String rawText,
    String? explicitUrl,
  }) async {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty && (explicitUrl == null || explicitUrl.trim().isEmpty)) {
      return;
    }
    final resolvedUrl = explicitUrl?.trim().isNotEmpty == true ? explicitUrl!.trim() : detectStandaloneUrl(trimmed);
    final isLink = resolvedUrl != null;
    final displayText = trimmed.isNotEmpty ? trimmed : resolvedUrl!;
    final msgId = _uuid.v4();

    final msg = ChatMessage(
      id: msgId,
      peerFingerprint: target.fingerprint,
      direction: ChatMessageDirection.sent,
      type: isLink ? ChatMessageType.link : ChatMessageType.text,
      text: displayText,
      url: resolvedUrl,
      status: ChatMessageStatus.queued,
      progress: 0.0,
      createdAt: DateTime.now().toUtc(),
    );

    await _appendMessage(
      peerFingerprint: target.fingerprint,
      peerAlias: target.alias,
      deviceModel: target.deviceModel,
      deviceType: target.deviceType.name,
      ip: target.ip,
      port: target.port,
      message: msg,
      incrementUnreadIfNotSelected: false,
    );

    await _enqueueSend(() => _executeSendTextMessage(target: target, message: msg));
  }

  Future<void> sendFiles({
    required Device target,
    required List<CrossFile> files,
  }) async {
    if (files.isEmpty) {
      return;
    }

    final prepared = <({String messageId, CrossFile file})>[];
    for (var file in files) {
      // On mobile, picker files live in temporary /cache/ which ClearCacheAction wipes on next app launch.
      // Persist <=50MB picked files into app support chat_media so sent bubbles remain previewable & openable permanently.
      if ((Platform.isAndroid || Platform.isIOS) &&
          file.path != null &&
          file.path!.contains('/cache/') &&
          file.size <= 50 * 1024 * 1024) {
        try {
          final supportDir = await getApplicationSupportDirectory();
          final sentMediaDir = Directory(p.join(supportDir.path, 'chat_sent_media'));
          if (!await sentMediaDir.exists()) {
            await sentMediaDir.create(recursive: true);
          }
          final safeBase = p.basename(file.name.isNotEmpty ? file.name : file.path!);
          final dstPath = p.join(sentMediaDir.path, '${_uuid.v4().substring(0, 8)}_$safeBase');
          await File(file.path!).copy(dstPath);
          file = file.copyWith(path: dstPath);
        } catch (_) {}
      }

      final msgId = _uuid.v4();
      prepared.add((messageId: msgId, file: file));
      final msg = ChatMessage(
        id: msgId,
        peerFingerprint: target.fingerprint,
        direction: ChatMessageDirection.sent,
        type: file.fileType == FileType.image ? ChatMessageType.image : ChatMessageType.file,
        fileName: file.name,
        filePath: file.path,
        fileSize: file.size,
        status: ChatMessageStatus.queued,
        progress: 0.0,
        createdAt: DateTime.now().toUtc(),
      );
      await _appendMessage(
        peerFingerprint: target.fingerprint,
        peerAlias: target.alias,
        deviceModel: target.deviceModel,
        deviceType: target.deviceType.name,
        ip: target.ip,
        port: target.port,
        message: msg,
        incrementUnreadIfNotSelected: false,
      );
    }

    await _enqueueSend(() => _executeSendFiles(target: target, items: prepared));
  }

  /// Unified handler for anything dropped or pasted into the chat conversation:
  /// files, directories, raw images (browser drag / screenshots), URLs, and plain text.
  Future<void> sendDroppedPayload({
    required Device target,
    required DroppedChatPayload payload,
  }) async {
    if (payload.isEmpty) {
      return;
    }

    final collectedFiles = <CrossFile>[];

    // 1. Inline images (e.g., dragged from browser or pasted screenshot)
    if (payload.inlineImages.isNotEmpty) {
      final tempDir = await getTemporaryDirectory();
      final outDir = Directory(p.join(tempDir.path, 'localsend_chat_out'));
      if (!await outDir.exists()) {
        await outDir.create(recursive: true);
      }
      for (final img in payload.inlineImages) {
        final safeName = img.fileName.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
        final tempFile = File(p.join(outDir.path, '${_uuid.v4()}_$safeName'));
        await tempFile.writeAsBytes(img.bytes, flush: true);
        collectedFiles.add(
          CrossFile(
            name: safeName,
            fileType: FileType.image,
            size: img.bytes.length,
            thumbnail: null,
            asset: null,
            path: tempFile.path,
            bytes: null,
            lastModified: DateTime.now().toUtc().toIso8601String(),
            lastAccessed: DateTime.now().toUtc().toIso8601String(),
          ),
        );
      }
    }

    // 2. Local files
    for (final path in payload.filePaths) {
      final file = File(path);
      if (await file.exists()) {
        collectedFiles.add(await CrossFileConverters.convertFile(file));
      }
    }

    // 3. Local directories (recursively expanded with relative paths)
    for (final dirPath in payload.directoryPaths) {
      final dir = Directory(dirPath);
      if (!await dir.exists()) {
        continue;
      }
      final baseName = p.basename(dirPath);
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is File) {
          final rel = p.relative(entity.path, from: dirPath).replaceAll('\\', '/');
          final cf = await CrossFileConverters.convertFile(entity);
          collectedFiles.add(cf.copyWith(name: '$baseName/$rel'));
        }
      }
    }

    if (collectedFiles.isNotEmpty) {
      await sendFiles(target: target, files: collectedFiles);
    }

    // 4. URL or Text
    final hasUrl = payload.url != null && payload.url!.trim().isNotEmpty;
    final hasText = payload.text != null && payload.text!.trim().isNotEmpty;
    if (hasUrl || hasText) {
      await sendTextOrLink(
        target: target,
        rawText: hasText ? payload.text! : payload.url!,
        explicitUrl: hasUrl ? payload.url : null,
      );
    }
  }

  Future<void> retryMessage({
    required Device target,
    required ChatMessage message,
  }) async {
    if (message.type == ChatMessageType.text || message.type == ChatMessageType.link) {
      _updateMessageInMemory(
        peerFingerprint: message.peerFingerprint,
        messageId: message.id,
        updater: (m) => m.copyWith(status: ChatMessageStatus.queued, progress: 0.0, clearError: true),
      );
      await _enqueueSend(() => _executeSendTextMessage(target: target, message: message));
      return;
    }

    final filePath = message.filePath;
    if (filePath == null || !File(filePath).existsSync()) {
      _updateMessageInMemory(
        peerFingerprint: message.peerFingerprint,
        messageId: message.id,
        updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: '本地文件不存在，无法重发'),
      );
      await _persistMessages(message.peerFingerprint);
      return;
    }

    final crossFile = await CrossFileConverters.convertFile(File(filePath));
    _updateMessageInMemory(
      peerFingerprint: message.peerFingerprint,
      messageId: message.id,
      updater: (m) => m.copyWith(status: ChatMessageStatus.queued, progress: 0.0, clearError: true),
    );
    await _enqueueSend(() => _executeSendFiles(target: target, items: [(messageId: message.id, file: crossFile)]));
  }

  Future<void> _enqueueSend(Future<void> Function() task) {
    final completer = Completer<void>();
    _sendQueue = _sendQueue.then((_) async {
      try {
        await task();
      } catch (e, st) {
        _logger.warning('Queued chat send task failed', e, st);
      } finally {
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
    });
    return completer.future;
  }

  Future<void> _cancelRemoteSession(
    rust_http.RsHttpClient client,
    Device target,
    String remoteSessionId,
  ) async {
    final ip = target.ip;
    if (ip == null || ip.isEmpty || remoteSessionId.isEmpty) {
      return;
    }
    try {
      await client
          .cancel(
            protocol: target.getProtocolType(),
            ip: ip,
            port: target.port,
            sessionId: remoteSessionId,
          )
          .timeout(const Duration(seconds: 5));
    } catch (e) {
      _logger.fine('Best-effort cancel for remote session $remoteSessionId failed: $e');
    }
  }

  /// Sends `prepareUpload` with a finite timeout and cancellation guard so a stuck
  /// receiver never blocks `_sendQueue` forever. For already-trusted peers, retries
  /// once after a short backoff on HTTP 409 (e.g. tail-end collision with a previous transfer).
  Future<rust_http.PrepareUploadResult> _prepareUploadWithGuard({
    required rust_http.RsHttpClient client,
    required Device target,
    required rust_model.PrepareUploadRequestDto payload,
  }) async {
    final trusted = isPeerTrusted(target.fingerprint);
    final timeout = trusted ? _prepareUploadTimeoutTrusted : _prepareUploadTimeoutUntrusted;
    final maxAttempts = trusted ? 2 : 1;

    for (var attempt = 1; ; attempt++) {
      final cancelToken = rust_cancel.createCancellationToken();
      var timedOut = false;

      final requestFuture = client.prepareUpload(
        protocol: target.getProtocolType(),
        ip: target.ip!,
        port: target.port,
        payload: payload,
        publicKey: null,
        pin: null,
        cancelToken: cancelToken,
      );

      // If the receiver answered 200 OK right as our local timeout fired, cancel the
      // newly created remote session immediately so we don't strand the receiver in 409.
      unawaited(
        requestFuture.then(
          (res) {
            if (timedOut && res.response != null) {
              unawaited(_cancelRemoteSession(client, target, res.response!.sessionId));
            }
          },
          onError: (_) {},
        ),
      );

      try {
        return await requestFuture.timeout(
          timeout,
          onTimeout: () {
            timedOut = true;
            cancelToken.cancel();
            throw TimeoutException('prepareUpload timed out after ${timeout.inSeconds}s');
          },
        );
      } on rust_http.RsHttpClientError_StatusCode catch (e) {
        if (e.status == 409 && attempt < maxAttempts) {
          await Future<void>.delayed(_busyRetryDelay);
          continue;
        }
        rethrow;
      }
    }
  }

  Future<void> _executeSendTextMessage({
    required Device target,
    required ChatMessage message,
  }) async {
    if (target.ip == null || target.ip!.isEmpty) {
      _updateMessageInMemory(
        peerFingerprint: target.fingerprint,
        messageId: message.id,
        updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: '设备当前离线'),
      );
      await _persistMessages(target.fingerprint);
      return;
    }

    _updateMessageInMemory(
      peerFingerprint: target.fingerprint,
      messageId: message.id,
      updater: (m) => m.copyWith(status: ChatMessageStatus.sending, clearError: true),
    );

    final envelope = ChatWireEnvelope(
      id: message.id,
      type: message.type,
      text: message.text ?? message.url ?? '',
      url: message.url,
    ).encode();
    final encodedBytes = utf8.encode(envelope);

    final originDevice = ref.read(deviceFullInfoProvider);
    final fileDto = FileDto(
      id: message.id,
      fileName: ChatWireEnvelope.wireFileName,
      size: encodedBytes.length,
      fileType: FileType.text,
      hash: null,
      preview: envelope,
      metadata: null,
    );

    final requestDto = rust_model.PrepareUploadRequestDto(
      info: rust_model.RegisterDto(
        alias: originDevice.alias,
        version: originDevice.version,
        deviceModel: originDevice.deviceModel,
        deviceType: originDevice.deviceType.toRust(),
        token: originDevice.fingerprint,
        port: originDevice.port,
        protocol: originDevice.https ? rust_model.ProtocolType.https : rust_model.ProtocolType.http,
        hasWebInterface: originDevice.download,
      ),
      files: {
        message.id: fileDto.toRust(),
      },
    );

    final client = ref.read(httpProvider).pinnedTo(target.fingerprint);

    AndroidNativeBridge.instance.beginTransfer('正在发送消息');
    try {
      final response = await _prepareUploadWithGuard(
        client: client,
        target: target,
        payload: requestDto,
      );

      if (response.statusCode == 204 || response.response == null) {
        _updateMessageInMemory(
          peerFingerprint: target.fingerprint,
          messageId: message.id,
          updater: (m) => m.copyWith(status: ChatMessageStatus.sent, progress: 1.0, clearError: true),
        );
      } else {
        // Older receivers treat text payloads > maxMessagePreviewBytes (16 KB) as a file upload
        // and open an Active session (200 OK). Upload the bytes or cancel to prevent 409 deadlock.
        final remoteSessionId = response.response!.sessionId;
        final token = response.response!.files[message.id];
        if (token == null) {
          await _cancelRemoteSession(client, target, remoteSessionId);
          _updateMessageInMemory(
            peerFingerprint: target.fingerprint,
            messageId: message.id,
            updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: '对方跳过了此消息'),
          );
        } else {
          var uploadedOk = false;
          String? uploadError;
          try {
            final taskResult = ref
                .redux(parentIsolateProvider)
                .dispatchTakeResult(
                  IsolateHttpUploadFilesAction(
                    remoteSessionId: remoteSessionId,
                    files: [
                      HttpUploadFile(
                        remoteFileToken: token,
                        fileId: message.id,
                        filePath: null,
                        fileBytes: encodedBytes,
                        fileSize: encodedBytes.length,
                      ),
                    ],
                    device: target,
                  ),
                );
            await for (final event in taskResult.events) {
              switch (event) {
                case HttpUploadFileFinishedEvent():
                  uploadedOk = true;
                case HttpUploadFileFailedEvent():
                  uploadError = event.error;
                case HttpUploadFileStartedEvent():
                case HttpUploadFileProgressEvent():
                  break;
              }
            }
          } catch (e) {
            _logger.warning('Failed uploading large text payload (size=${encodedBytes.length}, limit=$maxMessagePreviewBytes)', e);
            uploadError = '上传中断';
          }

          if (uploadedOk) {
            _updateMessageInMemory(
              peerFingerprint: target.fingerprint,
              messageId: message.id,
              updater: (m) => m.copyWith(status: ChatMessageStatus.sent, progress: 1.0, clearError: true),
            );
          } else {
            await _cancelRemoteSession(client, target, remoteSessionId);
            _updateMessageInMemory(
              peerFingerprint: target.fingerprint,
              messageId: message.id,
              updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: uploadError ?? '上传中断'),
            );
          }
        }
      }
    } on TimeoutException {
      _updateMessageInMemory(
        peerFingerprint: target.fingerprint,
        messageId: message.id,
        updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: '发送超时：对方未响应，请重试'),
      );
    } on rust_http.RsHttpClientError_StatusCode catch (e) {
      final errText = switch (e.status) {
        403 => '对方拒绝了对话请求',
        409 => '对方正忙，请点击重试',
        _ => '发送失败 (HTTP ${e.status})',
      };
      _updateMessageInMemory(
        peerFingerprint: target.fingerprint,
        messageId: message.id,
        updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: errText),
      );
    } catch (e) {
      _logger.warning('Failed to send chat text message', e);
      _updateMessageInMemory(
        peerFingerprint: target.fingerprint,
        messageId: message.id,
        updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: '发送失败：设备离线或网络中断'),
      );
    } finally {
      AndroidNativeBridge.instance.endTransfer();
    }

    await _persistMessages(target.fingerprint);
  }

  Future<void> _executeSendFiles({
    required Device target,
    required List<({String messageId, CrossFile file})> items,
  }) async {
    if (target.ip == null || target.ip!.isEmpty) {
      for (final item in items) {
        _updateMessageInMemory(
          peerFingerprint: target.fingerprint,
          messageId: item.messageId,
          updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: '设备当前离线'),
        );
      }
      await _persistMessages(target.fingerprint);
      return;
    }

    for (final item in items) {
      _updateMessageInMemory(
        peerFingerprint: target.fingerprint,
        messageId: item.messageId,
        updater: (m) => m.copyWith(status: ChatMessageStatus.sending, progress: 0.0, clearError: true),
      );
    }

    final originDevice = ref.read(deviceFullInfoProvider);
    final filesDto = <String, rust_model.FileDto>{};
    for (final item in items) {
      final dto = FileDto(
        id: item.messageId,
        fileName: item.file.name,
        size: item.file.size,
        fileType: item.file.fileType,
        hash: null,
        preview: null,
        metadata: item.file.lastModified != null || item.file.lastAccessed != null
            ? FileMetadata(
                lastModified: item.file.lastModified,
                lastAccessed: item.file.lastAccessed,
              )
            : null,
      );
      filesDto[item.messageId] = dto.toRust();
    }

    final requestDto = rust_model.PrepareUploadRequestDto(
      info: rust_model.RegisterDto(
        alias: originDevice.alias,
        version: originDevice.version,
        deviceModel: originDevice.deviceModel,
        deviceType: originDevice.deviceType.toRust(),
        token: originDevice.fingerprint,
        port: originDevice.port,
        protocol: originDevice.https ? rust_model.ProtocolType.https : rust_model.ProtocolType.http,
        hasWebInterface: originDevice.download,
      ),
      files: filesDto,
    );

    final client = ref.read(httpProvider).pinnedTo(target.fingerprint);
    final fgsTitle = items.length == 1 ? '正在发送：${items.first.file.name}' : '正在发送 ${items.length} 个文件';

    // Start foreground service BEFORE prepareUpload so Android 12+/Samsung One UI
    // cannot freeze the process during session negotiation.
    AndroidNativeBridge.instance.beginTransfer(fgsTitle);
    try {
      rust_http.PrepareUploadResult response;
      try {
        response = await _prepareUploadWithGuard(
          client: client,
          target: target,
          payload: requestDto,
        );
      } on TimeoutException {
        for (final item in items) {
          _updateMessageInMemory(
            peerFingerprint: target.fingerprint,
            messageId: item.messageId,
            updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: '发送超时：对方未响应，请重试'),
          );
        }
        await _persistMessages(target.fingerprint);
        return;
      } on rust_http.RsHttpClientError_StatusCode catch (e) {
        final errText = switch (e.status) {
          403 => '对方拒绝了对话请求',
          409 => '对方正忙，请点击重试',
          _ => '发送失败 (HTTP ${e.status})',
        };
        for (final item in items) {
          _updateMessageInMemory(
            peerFingerprint: target.fingerprint,
            messageId: item.messageId,
            updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: errText),
          );
        }
        await _persistMessages(target.fingerprint);
        return;
      } catch (e) {
        _logger.warning('Failed prepareUpload for chat files', e);
        for (final item in items) {
          _updateMessageInMemory(
            peerFingerprint: target.fingerprint,
            messageId: item.messageId,
            updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: '发送失败：设备离线或网络中断'),
          );
        }
        await _persistMessages(target.fingerprint);
        return;
      }

      if (response.statusCode == 204 || response.response == null) {
        for (final item in items) {
          _updateMessageInMemory(
            peerFingerprint: target.fingerprint,
            messageId: item.messageId,
            updater: (m) => m.copyWith(status: ChatMessageStatus.sent, progress: 1.0, clearError: true),
          );
        }
        await _persistMessages(target.fingerprint);
        return;
      }

      final remoteSessionId = response.response!.sessionId;
      final tokenMap = response.response!.files;
      final uploadFiles = <HttpUploadFile>[];
      for (final item in items) {
        final token = tokenMap[item.messageId];
        if (token == null) {
          _updateMessageInMemory(
            peerFingerprint: target.fingerprint,
            messageId: item.messageId,
            updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: '对方跳过了此文件'),
          );
          continue;
        }
        uploadFiles.add(
          HttpUploadFile(
            remoteFileToken: token,
            fileId: item.messageId,
            filePath: item.file.path,
            fileBytes: item.file.bytes,
            fileSize: item.file.size,
          ),
        );
      }

      if (uploadFiles.isEmpty) {
        await _cancelRemoteSession(client, target, remoteSessionId);
        await _persistMessages(target.fingerprint);
        return;
      }

      final fileProgressById = <String, double>{
        for (final f in uploadFiles) f.fileId: 0.0,
      };
      final finishedIds = <String>{};
      var needsRemoteCancel = false;

      try {
        final taskResult = ref
            .redux(parentIsolateProvider)
            .dispatchTakeResult(
              IsolateHttpUploadFilesAction(
                remoteSessionId: remoteSessionId,
                files: uploadFiles,
                device: target,
              ),
            );

        await for (final event in taskResult.events) {
          switch (event) {
            case HttpUploadFileStartedEvent():
              fileProgressById[event.fileId] = 0.0;
              _updateMessageInMemory(
                peerFingerprint: target.fingerprint,
                messageId: event.fileId,
                updater: (m) => m.copyWith(status: ChatMessageStatus.sending, progress: 0.0),
              );
            case HttpUploadFileProgressEvent():
              final clamped = event.progress.clamp(0.0, 1.0);
              fileProgressById[event.fileId] = clamped;
              final avg = fileProgressById.values.fold<double>(0.0, (a, b) => a + b) / uploadFiles.length;
              AndroidNativeBridge.instance.reportTransferProgress(fgsTitle, avg);
              _updateMessageInMemory(
                peerFingerprint: target.fingerprint,
                messageId: event.fileId,
                updater: (m) => m.copyWith(status: ChatMessageStatus.sending, progress: clamped),
              );
            case HttpUploadFileFinishedEvent():
              finishedIds.add(event.fileId);
              fileProgressById[event.fileId] = 1.0;
              final avg = fileProgressById.values.fold<double>(0.0, (a, b) => a + b) / uploadFiles.length;
              AndroidNativeBridge.instance.reportTransferProgress(fgsTitle, avg);
              _updateMessageInMemory(
                peerFingerprint: target.fingerprint,
                messageId: event.fileId,
                updater: (m) => m.copyWith(status: ChatMessageStatus.sent, progress: 1.0, clearError: true),
              );
            case HttpUploadFileFailedEvent():
              needsRemoteCancel = true;
              _updateMessageInMemory(
                peerFingerprint: target.fingerprint,
                messageId: event.fileId,
                updater: (m) => m.copyWith(status: ChatMessageStatus.failed, errorMessage: event.error),
              );
          }
        }
        // Mark any file that neither finished nor failed (e.g. cancelled stream) as failed.
        for (final file in uploadFiles) {
          if (!finishedIds.contains(file.fileId)) {
            needsRemoteCancel = true;
          }
          _updateMessageInMemory(
            peerFingerprint: target.fingerprint,
            messageId: file.fileId,
            updater: (m) => (m.status == ChatMessageStatus.sending || m.status == ChatMessageStatus.queued)
                ? m.copyWith(status: ChatMessageStatus.failed, errorMessage: '上传中断')
                : m,
          );
        }
      } catch (e) {
        needsRemoteCancel = true;
        _logger.warning('Chat file upload stream failed', e);
        for (final file in uploadFiles) {
          _updateMessageInMemory(
            peerFingerprint: target.fingerprint,
            messageId: file.fileId,
            updater: (m) => m.status == ChatMessageStatus.sent ? m : m.copyWith(status: ChatMessageStatus.failed, errorMessage: '上传中断'),
          );
        }
      }

      if (needsRemoteCancel) {
        // Release the receiver's Rust v2.session slot immediately if any file failed
        // before entering/completing on the receiver, avoiding permanent HTTP 409 deadlock.
        await _cancelRemoteSession(client, target, remoteSessionId);
      }

      await _persistMessages(target.fingerprint);
    } finally {
      AndroidNativeBridge.instance.endTransfer();
    }
  }

  // ---------------------------------------------------------------------------
  // Internal helpers
  // ---------------------------------------------------------------------------

  Future<void> _appendMessage({
    required String peerFingerprint,
    required String peerAlias,
    String? deviceModel,
    String? deviceType,
    String? ip,
    int? port,
    required ChatMessage message,
    required bool incrementUnreadIfNotSelected,
  }) async {
    final normFp = peerFingerprint.trim().toUpperCase();
    final existingMessages = List<ChatMessage>.from(state.messagesByPeer[normFp] ?? const []);
    // Deduplicate by message ID
    final existingIdx = existingMessages.indexWhere((m) => m.id == message.id);
    final isNewMessage = existingIdx < 0;
    if (existingIdx >= 0) {
      existingMessages[existingIdx] = message;
    } else {
      existingMessages.add(message);
    }

    final existingPeer = state.peers[normFp];
    final isSelected = state.selectedPeerFingerprint?.toUpperCase() == normFp;
    final nextUnread = incrementUnreadIfNotSelected && !isSelected ? (existingPeer?.unreadCount ?? 0) + 1 : (existingPeer?.unreadCount ?? 0);

    final updatedPeer =
        (existingPeer ??
                ChatPeer(
                  fingerprint: normFp,
                  alias: peerAlias,
                  deviceModel: deviceModel,
                  deviceType: deviceType,
                  lastIp: ip,
                  lastPort: port,
                ))
            .copyWith(
              alias: peerAlias,
              deviceModel: deviceModel,
              deviceType: deviceType,
              lastIp: ip,
              lastPort: port,
              lastMessagePreview: message.previewText,
              lastMessageAt: message.createdAt,
              unreadCount: nextUnread,
            );

    final nextPeers = {...state.peers, normFp: updatedPeer};
    final nextMessagesByPeer = {...state.messagesByPeer, normFp: existingMessages};

    state = state.copyWith(
      peers: nextPeers,
      messagesByPeer: nextMessagesByPeer,
    );

    if (isNewMessage && message.direction == ChatMessageDirection.received) {
      unawaited(ref.notifier(messageAlertProvider).notifyIncomingMessage());
    }

    await Future.wait([
      _storage.savePeers(nextPeers),
      _storage.saveMessages(normFp, existingMessages),
    ]);
  }

  void _updateMessageInMemory({
    required String peerFingerprint,
    required String messageId,
    required ChatMessage Function(ChatMessage) updater,
  }) {
    final normFp = peerFingerprint.trim().toUpperCase();
    final list = state.messagesByPeer[normFp];
    if (list == null) {
      return;
    }
    final idx = list.indexWhere((m) => m.id == messageId);
    if (idx < 0) {
      return;
    }
    final nextList = List<ChatMessage>.from(list);
    nextList[idx] = updater(nextList[idx]);
    state = state.copyWith(
      messagesByPeer: {...state.messagesByPeer, normFp: nextList},
    );
  }

  Future<void> _persistMessages(String peerFingerprint) async {
    final normFp = peerFingerprint.trim().toUpperCase();
    final list = state.messagesByPeer[normFp];
    if (list != null) {
      await _storage.saveMessages(normFp, list);
    }
  }
}
