import 'dart:convert';
import 'dart:io';

import 'package:localsend_app/chat/chat_models.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final _logger = Logger('ChatStorage');

/// Atomic JSON file persistence for trusted chat peers and per-peer message histories.
/// Uses standard dart:io + path_provider so it works identically on Windows, Android, and unit tests.
class ChatStorage {
  final Directory? _overrideBaseDir;
  Directory? _cachedBaseDir;

  ChatStorage({Directory? baseDir}) : _overrideBaseDir = baseDir;

  Future<Directory> _baseDir() async {
    if (_cachedBaseDir != null) {
      return _cachedBaseDir!;
    }
    final root = _overrideBaseDir ?? await getApplicationSupportDirectory();
    final dir = Directory(p.join(root.path, 'localsend_chat'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cachedBaseDir = dir;
    return dir;
  }

  Future<File> _peersFile() async {
    final base = await _baseDir();
    return File(p.join(base.path, 'peers.json'));
  }

  Future<File> _messagesFile(String peerFingerprint) async {
    final base = await _baseDir();
    final msgDir = Directory(p.join(base.path, 'messages'));
    if (!await msgDir.exists()) {
      await msgDir.create(recursive: true);
    }
    final safeName = peerFingerprint.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    return File(p.join(msgDir.path, '$safeName.json'));
  }

  Future<Map<String, ChatPeer>> loadPeers() async {
    try {
      final file = await _peersFile();
      if (!await file.exists()) {
        return {};
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return {};
      }
      final list = jsonDecode(raw) as List<dynamic>;
      final result = <String, ChatPeer>{};
      for (final item in list) {
        final peer = ChatPeer.fromJson(item as Map<String, dynamic>);
        result[peer.fingerprint] = peer;
      }
      return result;
    } catch (e, st) {
      _logger.warning('Failed to load chat peers', e, st);
      return {};
    }
  }

  Future<void> savePeers(Map<String, ChatPeer> peers) async {
    try {
      final file = await _peersFile();
      final encoded = jsonEncode(peers.values.map((e) => e.toJson()).toList());
      await _atomicWrite(file, encoded);
    } catch (e, st) {
      _logger.warning('Failed to save chat peers', e, st);
    }
  }

  Future<List<ChatMessage>> loadMessages(String peerFingerprint) async {
    try {
      final file = await _messagesFile(peerFingerprint);
      if (!await file.exists()) {
        return [];
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return [];
      }
      final list = jsonDecode(raw) as List<dynamic>;
      return list.map((e) => ChatMessage.fromJson(e as Map<String, dynamic>)).toList();
    } catch (e, st) {
      _logger.warning('Failed to load chat messages for $peerFingerprint', e, st);
      return [];
    }
  }

  Future<void> saveMessages(String peerFingerprint, List<ChatMessage> messages) async {
    try {
      final file = await _messagesFile(peerFingerprint);
      final encoded = jsonEncode(messages.map((e) => e.toJson()).toList());
      await _atomicWrite(file, encoded);
    } catch (e, st) {
      _logger.warning('Failed to save chat messages for $peerFingerprint', e, st);
    }
  }

  Future<void> clearMessages(String peerFingerprint) async {
    try {
      final file = await _messagesFile(peerFingerprint);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (e, st) {
      _logger.warning('Failed to clear chat messages for $peerFingerprint', e, st);
    }
  }

  Future<void> _atomicWrite(File target, String content) async {
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    if (await target.exists()) {
      await target.delete();
    }
    await tmp.rename(target.path);
  }
}
