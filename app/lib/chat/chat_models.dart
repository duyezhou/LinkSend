import 'dart:convert';
import 'dart:typed_data';

enum ChatMessageType {
  text,
  link,
  image,
  file,
  folder
  ;

  static ChatMessageType fromName(String? value) {
    return ChatMessageType.values.firstWhere(
      (e) => e.name == value,
      orElse: () => ChatMessageType.text,
    );
  }
}

enum ChatMessageDirection {
  sent,
  received
  ;

  static ChatMessageDirection fromName(String? value) {
    return ChatMessageDirection.values.firstWhere(
      (e) => e.name == value,
      orElse: () => ChatMessageDirection.received,
    );
  }
}

enum ChatMessageStatus {
  queued,
  sending,
  sent,
  failed
  ;

  static ChatMessageStatus fromName(String? value) {
    return ChatMessageStatus.values.firstWhere(
      (e) => e.name == value,
      orElse: () => ChatMessageStatus.sent,
    );
  }
}

class ChatMessage {
  final String id;
  final String peerFingerprint;
  final ChatMessageDirection direction;
  final ChatMessageType type;
  final String? text;
  final String? url;
  final String? fileName;
  final String? filePath;
  final int? fileSize;
  final String? mimeType;
  final ChatMessageStatus status;
  final double progress;
  final String? errorMessage;
  final DateTime createdAt;

  const ChatMessage({
    required this.id,
    required this.peerFingerprint,
    required this.direction,
    required this.type,
    this.text,
    this.url,
    this.fileName,
    this.filePath,
    this.fileSize,
    this.mimeType,
    required this.status,
    this.progress = 1.0,
    this.errorMessage,
    required this.createdAt,
  });

  String get previewText {
    switch (type) {
      case ChatMessageType.text:
        return (text ?? '').trim().replaceAll('\n', ' ');
      case ChatMessageType.link:
        return url ?? (text ?? '').trim();
      case ChatMessageType.image:
        return '[图片] ${fileName ?? 'image'}';
      case ChatMessageType.file:
        return '[文件] ${fileName ?? 'file'}';
      case ChatMessageType.folder:
        return '[文件夹] ${fileName ?? 'folder'}';
    }
  }

  ChatMessage copyWith({
    String? id,
    String? peerFingerprint,
    ChatMessageDirection? direction,
    ChatMessageType? type,
    String? text,
    String? url,
    String? fileName,
    String? filePath,
    int? fileSize,
    String? mimeType,
    ChatMessageStatus? status,
    double? progress,
    String? errorMessage,
    bool clearError = false,
    DateTime? createdAt,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      peerFingerprint: peerFingerprint ?? this.peerFingerprint,
      direction: direction ?? this.direction,
      type: type ?? this.type,
      text: text ?? this.text,
      url: url ?? this.url,
      fileName: fileName ?? this.fileName,
      filePath: filePath ?? this.filePath,
      fileSize: fileSize ?? this.fileSize,
      mimeType: mimeType ?? this.mimeType,
      status: status ?? this.status,
      progress: progress ?? this.progress,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'peerFingerprint': peerFingerprint,
    'direction': direction.name,
    'type': type.name,
    'text': text,
    'url': url,
    'fileName': fileName,
    'filePath': filePath,
    'fileSize': fileSize,
    'mimeType': mimeType,
    'status': status.name,
    'progress': progress,
    'errorMessage': errorMessage,
    'createdAt': createdAt.toUtc().toIso8601String(),
  };

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final parsedStatus = ChatMessageStatus.fromName(json['status'] as String?);
    // Any transfer that was still in-flight when the app closed is marked failed on reload.
    final normalizedStatus = (parsedStatus == ChatMessageStatus.sending || parsedStatus == ChatMessageStatus.queued)
        ? ChatMessageStatus.failed
        : parsedStatus;
    return ChatMessage(
      id: json['id'] as String,
      peerFingerprint: json['peerFingerprint'] as String,
      direction: ChatMessageDirection.fromName(json['direction'] as String?),
      type: ChatMessageType.fromName(json['type'] as String?),
      text: json['text'] as String?,
      url: json['url'] as String?,
      fileName: json['fileName'] as String?,
      filePath: json['filePath'] as String?,
      fileSize: (json['fileSize'] as num?)?.toInt(),
      mimeType: json['mimeType'] as String?,
      status: normalizedStatus,
      progress: (json['progress'] as num?)?.toDouble() ?? 1.0,
      errorMessage: json['errorMessage'] as String?,
      createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '')?.toUtc() ?? DateTime.now().toUtc(),
    );
  }
}

class ChatPeer {
  final String fingerprint;
  final String alias;
  final String? deviceModel;
  final String? deviceType;
  final String? platform;
  final String? lastIp;
  final int? lastPort;
  final int remotePort;
  final String? pairToken;
  final String? macAddress;
  final bool favorite;
  final String? groupName;
  final bool trusted;
  final DateTime? trustedAt;
  final String? lastMessagePreview;
  final DateTime? lastMessageAt;
  final int unreadCount;

  const ChatPeer({
    required this.fingerprint,
    required this.alias,
    this.deviceModel,
    this.deviceType,
    this.platform,
    this.lastIp,
    this.lastPort,
    this.remotePort = 53318,
    this.pairToken,
    this.macAddress,
    this.favorite = false,
    this.groupName,
    this.trusted = false,
    this.trustedAt,
    this.lastMessagePreview,
    this.lastMessageAt,
    this.unreadCount = 0,
  });

  ChatPeer copyWith({
    String? alias,
    String? deviceModel,
    String? deviceType,
    String? platform,
    String? lastIp,
    int? lastPort,
    int? remotePort,
    String? pairToken,
    bool clearPairToken = false,
    String? macAddress,
    bool? favorite,
    String? groupName,
    bool clearGroupName = false,
    bool? trusted,
    DateTime? trustedAt,
    String? lastMessagePreview,
    DateTime? lastMessageAt,
    int? unreadCount,
  }) {
    return ChatPeer(
      fingerprint: fingerprint,
      alias: alias ?? this.alias,
      deviceModel: deviceModel ?? this.deviceModel,
      deviceType: deviceType ?? this.deviceType,
      platform: platform ?? this.platform,
      lastIp: lastIp ?? this.lastIp,
      lastPort: lastPort ?? this.lastPort,
      remotePort: remotePort ?? this.remotePort,
      pairToken: clearPairToken ? null : (pairToken ?? this.pairToken),
      macAddress: macAddress ?? this.macAddress,
      favorite: favorite ?? this.favorite,
      groupName: clearGroupName ? null : (groupName ?? this.groupName),
      trusted: trusted ?? this.trusted,
      trustedAt: trustedAt ?? this.trustedAt,
      lastMessagePreview: lastMessagePreview ?? this.lastMessagePreview,
      lastMessageAt: lastMessageAt ?? this.lastMessageAt,
      unreadCount: unreadCount ?? this.unreadCount,
    );
  }

  Map<String, dynamic> toJson() => {
    'fingerprint': fingerprint,
    'alias': alias,
    'deviceModel': deviceModel,
    'deviceType': deviceType,
    'platform': platform,
    'lastIp': lastIp,
    'lastPort': lastPort,
    'remotePort': remotePort,
    'pairToken': pairToken,
    'macAddress': macAddress,
    'favorite': favorite,
    'groupName': groupName,
    'trusted': trusted,
    'trustedAt': trustedAt?.toUtc().toIso8601String(),
    'lastMessagePreview': lastMessagePreview,
    'lastMessageAt': lastMessageAt?.toUtc().toIso8601String(),
    'unreadCount': unreadCount,
  };

  factory ChatPeer.fromJson(Map<String, dynamic> json) {
    return ChatPeer(
      fingerprint: (json['fingerprint'] as String).toUpperCase(),
      alias: json['alias'] as String? ?? 'Unknown',
      deviceModel: json['deviceModel'] as String?,
      deviceType: json['deviceType'] as String?,
      platform: json['platform'] as String?,
      lastIp: json['lastIp'] as String?,
      lastPort: (json['lastPort'] as num?)?.toInt(),
      remotePort: switch ((json['remotePort'] as num?)?.toInt()) {
        null || 21118 => 53318,
        final p => p,
      },
      pairToken: json['pairToken'] as String?,
      macAddress: json['macAddress'] as String?,
      favorite: json['favorite'] as bool? ?? false,
      groupName: json['groupName'] as String?,
      trusted: json['trusted'] as bool? ?? false,
      trustedAt: json['trustedAt'] != null ? DateTime.tryParse(json['trustedAt'] as String)?.toUtc() : null,
      lastMessagePreview: json['lastMessagePreview'] as String?,
      lastMessageAt: json['lastMessageAt'] != null ? DateTime.tryParse(json['lastMessageAt'] as String)?.toUtc() : null,
      unreadCount: (json['unreadCount'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Wire envelope carried inside LocalSend v2 text preview for instant 204 chat messages.
class ChatWireEnvelope {
  static const int currentVersion = 1;
  static const String wireFileName = '__lschat_v1__.txt';

  final String id;
  final ChatMessageType type;
  final String text;
  final String? url;

  const ChatWireEnvelope({
    required this.id,
    required this.type,
    required this.text,
    this.url,
  });

  String encode() {
    return jsonEncode({
      '__lschat': currentVersion,
      'id': id,
      'type': type.name,
      'text': text,
      if (url != null) 'url': url,
    });
  }

  /// Parses a wire envelope if present, or falls back to interpreting plain text / URL.
  static ChatWireEnvelope? tryDecode(String raw) {
    final trimmed = raw.trim();
    if (!trimmed.startsWith('{')) {
      return null;
    }
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map<String, dynamic> || decoded['__lschat'] == null) {
        return null;
      }
      final id = decoded['id'] as String?;
      final text = decoded['text'] as String?;
      if (id == null || text == null) {
        return null;
      }
      return ChatWireEnvelope(
        id: id,
        type: ChatMessageType.fromName(decoded['type'] as String?),
        text: text,
        url: decoded['url'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

class InlineDroppedImage {
  final String fileName;
  final Uint8List bytes;
  final String mimeType;

  const InlineDroppedImage({
    required this.fileName,
    required this.bytes,
    required this.mimeType,
  });
}

/// Unified container for anything dragged or pasted into the chat conversation window.
class DroppedChatPayload {
  final String? text;
  final String? url;
  final List<String> filePaths;
  final List<String> directoryPaths;
  final List<InlineDroppedImage> inlineImages;

  const DroppedChatPayload({
    this.text,
    this.url,
    this.filePaths = const [],
    this.directoryPaths = const [],
    this.inlineImages = const [],
  });

  bool get isEmpty =>
      (text == null || text!.trim().isEmpty) &&
      (url == null || url!.trim().isEmpty) &&
      filePaths.isEmpty &&
      directoryPaths.isEmpty &&
      inlineImages.isEmpty;
}

class PendingChatTrustRequest {
  final String sessionId;
  final String senderFingerprint;
  final String senderAlias;
  final String? senderDeviceModel;
  final String senderIp;
  final String previewSummary;
  final Future<void> Function() onAcceptAndTrust;
  final void Function() onDecline;

  const PendingChatTrustRequest({
    required this.sessionId,
    required this.senderFingerprint,
    required this.senderAlias,
    this.senderDeviceModel,
    required this.senderIp,
    required this.previewSummary,
    required this.onAcceptAndTrust,
    required this.onDecline,
  });
}

final RegExp _urlRegex = RegExp(
  r'(https?:\/\/[^\s<>\[\]"'
  "'"
  r']+)',
  caseSensitive: false,
);

/// Returns the URL if [raw] is primarily a single URL, otherwise null.
String? detectStandaloneUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.contains('\n') || trimmed.contains(' ')) {
    return null;
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || (uri.scheme != 'http' && uri.scheme != 'https') || uri.host.isEmpty) {
    return null;
  }
  return trimmed;
}

/// Extracts all HTTP/HTTPS URLs found inside [raw].
List<String> extractUrls(String raw) {
  return _urlRegex.allMatches(raw).map((m) => m.group(0)!).toList();
}
