import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const int kDefaultRemotePort = 53318;

enum RemoteToolType {
  desktop('远程桌面'),
  files('远程文件'),
  terminal('远程终端'),
  camera('摄像头与语音'),
  wol('网络唤醒 (WoL)')
  ;

  const RemoteToolType(this.label);
  final String label;
}

enum RemoteQualityPreset {
  original(label: '原画', maxWidth: 0, jpegQuality: 90, fps: 20),
  high(label: '高清', maxWidth: 1920, jpegQuality: 82, fps: 22),
  balanced(label: '均衡', maxWidth: 1366, jpegQuality: 68, fps: 16),
  smooth(label: '流畅', maxWidth: 960, jpegQuality: 50, fps: 12)
  ;

  const RemoteQualityPreset({
    required this.label,
    required this.maxWidth,
    required this.jpegQuality,
    required this.fps,
  });

  final String label;
  final int maxWidth;
  final int jpegQuality;
  final int fps;

  static RemoteQualityPreset fromName(String? name) {
    return RemoteQualityPreset.values.firstWhere(
      (e) => e.name == name,
      orElse: () => RemoteQualityPreset.original,
    );
  }
}

enum RemoteViewMode {
  fit('适应窗口'),
  original('原始比例'),
  stretch('铺满窗口')
  ;

  const RemoteViewMode(this.label);
  final String label;
}

enum WebPermissionProfile {
  viewOnly('仅观看'),
  control('完全控制')
  ;

  const WebPermissionProfile(this.label);
  final String label;

  static WebPermissionProfile fromName(String? name) {
    return WebPermissionProfile.values.firstWhere(
      (e) => e.name == name,
      orElse: () => WebPermissionProfile.control,
    );
  }
}

class RemoteHostSettings {
  final bool discoverable;
  final bool remoteEnabled;
  final int remotePort;
  final String allowedCidrs;
  final String? passwordHash;
  final String? passwordSalt;
  final bool webAccessEnabled;
  final WebPermissionProfile webPermissionProfile;

  const RemoteHostSettings({
    this.discoverable = true,
    this.remoteEnabled = true,
    this.remotePort = kDefaultRemotePort,
    this.allowedCidrs = '',
    this.passwordHash,
    this.passwordSalt,
    this.webAccessEnabled = false,
    this.webPermissionProfile = WebPermissionProfile.control,
  });

  bool get hasPassword => passwordHash != null && passwordHash!.isNotEmpty && passwordSalt != null && passwordSalt!.isNotEmpty;

  RemoteHostSettings copyWith({
    bool? discoverable,
    bool? remoteEnabled,
    int? remotePort,
    String? allowedCidrs,
    String? passwordHash,
    String? passwordSalt,
    bool clearPassword = false,
    bool? webAccessEnabled,
    WebPermissionProfile? webPermissionProfile,
  }) {
    return RemoteHostSettings(
      discoverable: discoverable ?? this.discoverable,
      remoteEnabled: remoteEnabled ?? this.remoteEnabled,
      remotePort: remotePort ?? this.remotePort,
      allowedCidrs: allowedCidrs ?? this.allowedCidrs,
      passwordHash: clearPassword ? null : (passwordHash ?? this.passwordHash),
      passwordSalt: clearPassword ? null : (passwordSalt ?? this.passwordSalt),
      webAccessEnabled: webAccessEnabled ?? this.webAccessEnabled,
      webPermissionProfile: webPermissionProfile ?? this.webPermissionProfile,
    );
  }

  Map<String, dynamic> toJson() => {
    'discoverable': discoverable,
    'remoteEnabled': remoteEnabled,
    'remotePort': remotePort,
    'allowedCidrs': allowedCidrs,
    'passwordHash': passwordHash,
    'passwordSalt': passwordSalt,
    'webAccessEnabled': webAccessEnabled,
    'webPermissionProfile': webPermissionProfile.name,
  };

  factory RemoteHostSettings.fromJson(Map<String, dynamic> json) {
    final rawPort = (json['remotePort'] as num?)?.toInt();
    final migratedPort = (rawPort == null || rawPort == 21118) ? kDefaultRemotePort : rawPort;
    return RemoteHostSettings(
      discoverable: json['discoverable'] as bool? ?? true,
      remoteEnabled: json['remoteEnabled'] as bool? ?? true,
      remotePort: migratedPort,
      allowedCidrs: json['allowedCidrs'] as String? ?? '',
      passwordHash: json['passwordHash'] as String?,
      passwordSalt: json['passwordSalt'] as String?,
      webAccessEnabled: json['webAccessEnabled'] as bool? ?? false,
      webPermissionProfile: WebPermissionProfile.fromName(json['webPermissionProfile'] as String?),
    );
  }

  static ({String hash, String salt}) hashPassword(String plainPassword) {
    final rng = Random.secure();
    final saltBytes = List<int>.generate(16, (_) => rng.nextInt(256));
    final saltHex = saltBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    final hashHex = _deriveHash(plainPassword, saltHex);
    return (hash: hashHex, salt: saltHex);
  }

  bool verifyPassword(String candidate) {
    if (!hasPassword) {
      return false;
    }
    final computed = _deriveHash(candidate, passwordSalt!);
    return constantTimeEquals(computed, passwordHash!);
  }

  static String _deriveHash(String password, String saltHex) {
    List<int> digest = utf8.encode('$saltHex:$password');
    // Iterative SHA-256 stretching to slow brute-force guesses without native C deps.
    for (var i = 0; i < 10000; i++) {
      digest = sha256.convert([...digest, ...utf8.encode(saltHex)]).bytes;
    }
    return digest.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }
}

class RemoteDisplayInfo {
  final int index;
  final String name;
  final int left;
  final int top;
  final int width;
  final int height;
  final double scaleFactor;
  final bool isPrimary;

  const RemoteDisplayInfo({
    required this.index,
    required this.name,
    this.left = 0,
    this.top = 0,
    required this.width,
    required this.height,
    this.scaleFactor = 1.0,
    this.isPrimary = false,
  });

  Map<String, dynamic> toJson() => {
    'index': index,
    'name': name,
    'left': left,
    'top': top,
    'width': width,
    'height': height,
    'scaleFactor': scaleFactor,
    'isPrimary': isPrimary,
  };

  factory RemoteDisplayInfo.fromJson(Map<String, dynamic> json) {
    return RemoteDisplayInfo(
      index: (json['index'] as num?)?.toInt() ?? 0,
      name: json['name'] as String? ?? '显示器 1',
      left: (json['left'] as num?)?.toInt() ?? 0,
      top: (json['top'] as num?)?.toInt() ?? 0,
      width: (json['width'] as num?)?.toInt() ?? 1920,
      height: (json['height'] as num?)?.toInt() ?? 1080,
      scaleFactor: (json['scaleFactor'] as num?)?.toDouble() ?? 1.0,
      isPrimary: json['isPrimary'] as bool? ?? false,
    );
  }
}

class NativeHostCapabilities {
  final String platform;
  final bool screenCaptureSupported;
  final bool screenCaptureGranted;
  final bool inputControlSupported;
  final bool inputControlGranted;
  final bool cameraSupported;
  final bool cameraGranted;
  final bool audioSupported;
  final bool audioGranted;
  final List<String> macAddresses;
  final List<RemoteDisplayInfo> displays;

  const NativeHostCapabilities({
    this.platform = 'unknown',
    this.screenCaptureSupported = false,
    this.screenCaptureGranted = false,
    this.inputControlSupported = false,
    this.inputControlGranted = false,
    this.cameraSupported = false,
    this.cameraGranted = false,
    this.audioSupported = false,
    this.audioGranted = false,
    this.macAddresses = const [],
    this.displays = const [],
  });

  factory NativeHostCapabilities.fromMap(Map<Object?, Object?> map) {
    final rawMacs = (map['macAddresses'] as List<Object?>?) ?? const [];
    final rawDisplays = (map['displays'] as List<Object?>?) ?? const [];
    return NativeHostCapabilities(
      platform: map['platform'] as String? ?? 'unknown',
      screenCaptureSupported: map['screenCaptureSupported'] as bool? ?? false,
      screenCaptureGranted: map['screenCaptureGranted'] as bool? ?? false,
      inputControlSupported: map['inputControlSupported'] as bool? ?? false,
      inputControlGranted: map['inputControlGranted'] as bool? ?? false,
      cameraSupported: map['cameraSupported'] as bool? ?? false,
      cameraGranted: map['cameraGranted'] as bool? ?? false,
      audioSupported: map['audioSupported'] as bool? ?? false,
      audioGranted: map['audioGranted'] as bool? ?? false,
      macAddresses: rawMacs.whereType<String>().toList(),
      displays: rawDisplays
          .whereType<Map<Object?, Object?>>()
          .map((m) => RemoteDisplayInfo.fromJson(m.map((k, v) => MapEntry(k.toString(), v))))
          .toList(),
    );
  }
}

class CapturedScreenFrame {
  final Uint8List? jpegBytes;
  final int width;
  final int height;
  final int displayIndex;
  final bool unchanged;

  const CapturedScreenFrame({
    this.jpegBytes,
    required this.width,
    required this.height,
    required this.displayIndex,
    this.unchanged = false,
  });
}

class RemoteFileEntry {
  final String name;
  final String path;
  final bool isDirectory;
  final bool isDrive;
  final int size;
  final DateTime? modifiedAt;

  const RemoteFileEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    this.isDrive = false,
    required this.size,
    this.modifiedAt,
  });

  Map<String, dynamic> toJson() => {
    'name': name,
    'path': path,
    'isDirectory': isDirectory,
    'isDrive': isDrive,
    'size': size,
    'modifiedAt': modifiedAt?.toUtc().toIso8601String(),
  };

  factory RemoteFileEntry.fromJson(Map<String, dynamic> json) {
    return RemoteFileEntry(
      name: json['name'] as String? ?? '',
      path: json['path'] as String? ?? '',
      isDirectory: json['isDirectory'] as bool? ?? false,
      isDrive: json['isDrive'] as bool? ?? false,
      size: (json['size'] as num?)?.toInt() ?? 0,
      modifiedAt: json['modifiedAt'] != null ? DateTime.tryParse(json['modifiedAt'] as String)?.toLocal() : null,
    );
  }
}

class ProbedRemotePeer {
  final String fingerprint;
  final String alias;
  final String? deviceModel;
  final String? deviceType;
  final String platform;
  final String host;
  final int remotePort;
  final int localSendPort;
  final bool remoteEnabled;
  final String? macAddress;

  const ProbedRemotePeer({
    required this.fingerprint,
    required this.alias,
    this.deviceModel,
    this.deviceType,
    required this.platform,
    required this.host,
    required this.remotePort,
    required this.localSendPort,
    required this.remoteEnabled,
    this.macAddress,
  });

  factory ProbedRemotePeer.fromJson(Map<String, dynamic> json, {required String host, required int fallbackPort}) {
    return ProbedRemotePeer(
      fingerprint: json['fingerprint'] as String? ?? '',
      alias: json['alias'] as String? ?? host,
      deviceModel: json['deviceModel'] as String?,
      deviceType: json['deviceType'] as String?,
      platform: json['platform'] as String? ?? 'unknown',
      host: host,
      remotePort: (json['remotePort'] as num?)?.toInt() ?? fallbackPort,
      localSendPort: (json['localSendPort'] as num?)?.toInt() ?? 53317,
      remoteEnabled: json['remoteEnabled'] as bool? ?? true,
      macAddress: json['macAddress'] as String?,
    );
  }
}

String generatePairToken() {
  final rng = Random.secure();
  final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

String computeRemoteAuthHmac({
  required String pairToken,
  required String clientFingerprint,
  required String serverFingerprint,
  required int timestampSec,
  required String path,
}) {
  final hmac = Hmac(sha256, utf8.encode(pairToken));
  final payload = utf8.encode('$clientFingerprint|$serverFingerprint|$timestampSec|$path');
  return hmac.convert(payload).toString();
}

bool constantTimeEquals(String a, String b) {
  final aBytes = utf8.encode(a);
  final bBytes = utf8.encode(b);
  if (aBytes.length != bBytes.length) {
    return false;
  }
  var diff = 0;
  for (var i = 0; i < aBytes.length; i++) {
    diff |= aBytes[i] ^ bBytes[i];
  }
  return diff == 0;
}
