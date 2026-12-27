import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class ClipboardHistoryEntry {
  final String id;
  final String text;
  final String sourceAlias;
  final bool isRemote;
  final DateTime createdAt;

  const ClipboardHistoryEntry({
    required this.id,
    required this.text,
    required this.sourceAlias,
    required this.isRemote,
    required this.createdAt,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'sourceAlias': sourceAlias,
        'isRemote': isRemote,
        'createdAt': createdAt.toUtc().toIso8601String(),
      };

  factory ClipboardHistoryEntry.fromJson(Map<String, dynamic> json) {
    final createdRaw = json['createdAt'] as String?;
    return ClipboardHistoryEntry(
      id: (json['id'] as String? ?? '').trim(),
      text: json['text'] as String? ?? '',
      sourceAlias: (json['sourceAlias'] as String? ?? '本机').trim(),
      isRemote: json['isRemote'] == true,
      createdAt: (createdRaw != null ? DateTime.tryParse(createdRaw) : null)?.toUtc() ?? DateTime.now().toUtc(),
    );
  }
}

/// Zero-dependency Encrypt-then-MAC cipher:
/// - Key derivation: SHA-256(master || "enc") and SHA-256(master || "mac")
/// - Stream cipher: SHA-256-CTR with random 16-byte nonce
/// - Integrity: HMAC-SHA256(macKey, version(1B) || nonce(16B) || ciphertext)
class ClipboardHistoryCipher {
  static const int version = 1;
  static const int keyLength = 32;
  static const int nonceLength = 16;
  static const int macLength = 32;

  static Uint8List generateKey() {
    final rng = Random.secure();
    return Uint8List.fromList(List<int>.generate(keyLength, (_) => rng.nextInt(256)));
  }

  static Uint8List _deriveSubKey(Uint8List masterKey, String label) {
    final labelBytes = utf8.encode(label);
    final combined = Uint8List(masterKey.length + labelBytes.length)
      ..setRange(0, masterKey.length, masterKey)
      ..setRange(masterKey.length, masterKey.length + labelBytes.length, labelBytes);
    return Uint8List.fromList(sha256.convert(combined).bytes);
  }

  static Uint8List _xorCtr(Uint8List encKey, Uint8List nonce, Uint8List input) {
    final out = Uint8List(input.length);
    final blockInput = Uint8List(encKey.length + nonce.length + 4)
      ..setRange(0, encKey.length, encKey)
      ..setRange(encKey.length, encKey.length + nonce.length, nonce);
    final counterOffset = encKey.length + nonce.length;

    var counter = 0;
    var offset = 0;
    while (offset < input.length) {
      blockInput[counterOffset] = (counter >> 24) & 0xff;
      blockInput[counterOffset + 1] = (counter >> 16) & 0xff;
      blockInput[counterOffset + 2] = (counter >> 8) & 0xff;
      blockInput[counterOffset + 3] = counter & 0xff;
      final keystream = sha256.convert(blockInput).bytes;
      final remaining = input.length - offset;
      final chunkLen = remaining < keystream.length ? remaining : keystream.length;
      for (var i = 0; i < chunkLen; i++) {
        out[offset + i] = input[offset + i] ^ keystream[i];
      }
      offset += chunkLen;
      counter++;
    }
    return out;
  }

  static bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static Uint8List encrypt(Uint8List masterKey, Uint8List plaintext) {
    if (masterKey.length != keyLength) {
      throw ArgumentError('Master key must be $keyLength bytes');
    }
    final encKey = _deriveSubKey(masterKey, 'enc');
    final macKey = _deriveSubKey(masterKey, 'mac');
    final rng = Random.secure();
    final nonce = Uint8List.fromList(List<int>.generate(nonceLength, (_) => rng.nextInt(256)));
    final ciphertext = _xorCtr(encKey, nonce, plaintext);

    final macInput = Uint8List(1 + nonceLength + ciphertext.length);
    macInput[0] = version;
    macInput.setRange(1, 1 + nonceLength, nonce);
    macInput.setRange(1 + nonceLength, macInput.length, ciphertext);
    final mac = Hmac(sha256, macKey).convert(macInput).bytes;

    final out = Uint8List(macInput.length + macLength);
    out.setRange(0, macInput.length, macInput);
    out.setRange(macInput.length, out.length, mac);
    return out;
  }

  static Uint8List decrypt(Uint8List masterKey, Uint8List blob) {
    if (masterKey.length != keyLength) {
      throw ArgumentError('Master key must be $keyLength bytes');
    }
    const minLen = 1 + nonceLength + macLength;
    if (blob.length < minLen) {
      throw const FormatException('Encrypted clipboard history payload is truncated');
    }
    if (blob[0] != version) {
      throw FormatException('Unsupported clipboard history format version: ${blob[0]}');
    }
    final encKey = _deriveSubKey(masterKey, 'enc');
    final macKey = _deriveSubKey(masterKey, 'mac');
    final payloadEnd = blob.length - macLength;
    final macInput = Uint8List.sublistView(blob, 0, payloadEnd);
    final actualMac = Uint8List.sublistView(blob, payloadEnd);
    final expectedMac = Hmac(sha256, macKey).convert(macInput).bytes;
    if (!_constantTimeEquals(expectedMac, actualMac)) {
      throw const FormatException('Encrypted clipboard history MAC verification failed');
    }
    final nonce = Uint8List.sublistView(blob, 1, 1 + nonceLength);
    final ciphertext = Uint8List.sublistView(blob, 1 + nonceLength, payloadEnd);
    return _xorCtr(encKey, nonce, ciphertext);
  }
}

class ClipboardHistoryStore {
  static const int maxEntries = 50;
  static const String _keyFileName = 'clipboard_history.key';
  static const String _dataFileName = 'clipboard_history.enc';

  final Directory? overrideDir;

  ClipboardHistoryStore({this.overrideDir});

  Future<Directory> _resolveDir() async {
    final base = overrideDir ?? await getApplicationSupportDirectory();
    if (!await base.exists()) {
      await base.create(recursive: true);
    }
    return base;
  }

  Future<Uint8List> _loadOrCreateKey(Directory dir) async {
    final keyFile = File(p.join(dir.path, _keyFileName));
    if (await keyFile.exists()) {
      final bytes = await keyFile.readAsBytes();
      if (bytes.length == ClipboardHistoryCipher.keyLength) {
        return Uint8List.fromList(bytes);
      }
    }
    final generated = ClipboardHistoryCipher.generateKey();
    await keyFile.writeAsBytes(generated, flush: true);
    return generated;
  }

  Future<List<ClipboardHistoryEntry>> load() async {
    try {
      final dir = await _resolveDir();
      final dataFile = File(p.join(dir.path, _dataFileName));
      if (!await dataFile.exists()) {
        return const [];
      }
      final key = await _loadOrCreateKey(dir);
      final blob = await dataFile.readAsBytes();
      final plainBytes = ClipboardHistoryCipher.decrypt(key, Uint8List.fromList(blob));
      final decoded = jsonDecode(utf8.decode(plainBytes));
      if (decoded is! List) {
        return const [];
      }
      return decoded
          .whereType<Map<dynamic, dynamic>>()
          .map((m) => ClipboardHistoryEntry.fromJson(Map<String, dynamic>.from(m)))
          .where((e) => e.text.isNotEmpty)
          .take(maxEntries)
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<List<ClipboardHistoryEntry>> save(List<ClipboardHistoryEntry> entries) async {
    final trimmed = entries.take(maxEntries).toList();
    final dir = await _resolveDir();
    final key = await _loadOrCreateKey(dir);
    final plainBytes = Uint8List.fromList(utf8.encode(jsonEncode(trimmed.map((e) => e.toJson()).toList())));
    final encrypted = ClipboardHistoryCipher.encrypt(key, plainBytes);
    final dataFile = File(p.join(dir.path, _dataFileName));
    await dataFile.writeAsBytes(encrypted, flush: true);
    return trimmed;
  }

  Future<List<ClipboardHistoryEntry>> addEntry(ClipboardHistoryEntry entry) async {
    final current = await load();
    final deduped = <ClipboardHistoryEntry>[
      entry,
      ...current.where((e) => e.text != entry.text),
    ];
    return save(deduped);
  }

  Future<void> clear() async {
    final dir = await _resolveDir();
    final dataFile = File(p.join(dir.path, _dataFileName));
    if (await dataFile.exists()) {
      await dataFile.delete();
    }
  }
}
