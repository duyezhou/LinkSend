import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

const List<String> _kPrivateMediaSubdirs = ['chat_media', 'chat_sent_media'];

class MediaCacheStats {
  final int fileCount;
  final int totalBytes;
  final int receivedCount;
  final int receivedBytes;
  final int sentCount;
  final int sentBytes;

  const MediaCacheStats({
    required this.fileCount,
    required this.totalBytes,
    required this.receivedCount,
    required this.receivedBytes,
    required this.sentCount,
    required this.sentBytes,
  });

  static const MediaCacheStats zero = MediaCacheStats(
    fileCount: 0,
    totalBytes: 0,
    receivedCount: 0,
    receivedBytes: 0,
    sentCount: 0,
    sentBytes: 0,
  );

  String get formattedTotalSize => formatMediaCacheBytes(totalBytes);
}

class MediaCacheCleanResult {
  final int deletedCount;
  final int freedBytes;

  const MediaCacheCleanResult({
    required this.deletedCount,
    required this.freedBytes,
  });
}

String formatMediaCacheBytes(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }
  const kb = 1024.0;
  const mb = kb * 1024.0;
  const gb = mb * 1024.0;
  if (bytes < mb) {
    return '${(bytes / kb).toStringAsFixed(1)} KB';
  }
  if (bytes < gb) {
    return '${(bytes / mb).toStringAsFixed(1)} MB';
  }
  return '${(bytes / gb).toStringAsFixed(2)} GB';
}

bool _isProtectedChatMetadataFile(String filePath) {
  final base = p.basename(filePath).toLowerCase();
  if (base == 'peers.json' || base == 'peers.json.tmp') {
    return true;
  }
  if (base.startsWith('messages_') && base.endsWith('.json')) {
    return true;
  }
  return false;
}

Future<MediaCacheStats> inspectPrivateMediaCache({Directory? baseDir}) async {
  final root = baseDir ?? await getApplicationSupportDirectory();
  var receivedCount = 0;
  var receivedBytes = 0;
  var sentCount = 0;
  var sentBytes = 0;

  for (final sub in _kPrivateMediaSubdirs) {
    final dir = Directory(p.join(root.path, sub));
    if (!await dir.exists()) {
      continue;
    }
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) {
        continue;
      }
      if (_isProtectedChatMetadataFile(entity.path)) {
        continue;
      }
      try {
        final stat = await entity.stat();
        if (stat.type != FileSystemEntityType.file) {
          continue;
        }
        if (sub == 'chat_media') {
          receivedCount++;
          receivedBytes += stat.size;
        } else {
          sentCount++;
          sentBytes += stat.size;
        }
      } catch (_) {}
    }
  }

  return MediaCacheStats(
    fileCount: receivedCount + sentCount,
    totalBytes: receivedBytes + sentBytes,
    receivedCount: receivedCount,
    receivedBytes: receivedBytes,
    sentCount: sentCount,
    sentBytes: sentBytes,
  );
}

/// Cleans app-private media preview copies inside `chat_media/` and `chat_sent_media/` ONLY.
/// Never touches `localsend_chat/`, `peers.json`, `messages_*.json`, or system gallery files.
/// Files modified within [activeSkipWindow] (default 5 minutes) are always skipped to protect active transfers.
Future<int> cleanPrivateMediaCache({
  Duration? olderThan,
  Duration activeSkipWindow = const Duration(minutes: 5),
  Directory? baseDir,
  DateTime? now,
}) async {
  final result = await cleanPrivateMediaCacheWithStats(
    olderThan: olderThan,
    activeSkipWindow: activeSkipWindow,
    baseDir: baseDir,
    now: now,
  );
  return result.deletedCount;
}

Future<MediaCacheCleanResult> cleanPrivateMediaCacheWithStats({
  Duration? olderThan,
  Duration activeSkipWindow = const Duration(minutes: 5),
  Directory? baseDir,
  DateTime? now,
}) async {
  final root = baseDir ?? await getApplicationSupportDirectory();
  final referenceNow = now ?? DateTime.now();
  var deletedCount = 0;
  var freedBytes = 0;

  for (final sub in _kPrivateMediaSubdirs) {
    final dir = Directory(p.join(root.path, sub));
    if (!await dir.exists()) {
      continue;
    }
    final files = <File>[];
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File && !_isProtectedChatMetadataFile(entity.path)) {
        files.add(entity);
      }
    }

    for (final file in files) {
      try {
        final stat = await file.stat();
        if (stat.type != FileSystemEntityType.file) {
          continue;
        }
        final age = referenceNow.difference(stat.modified);
        if (age < activeSkipWindow) {
          continue;
        }
        if (olderThan != null && age < olderThan) {
          continue;
        }
        final size = stat.size;
        await file.delete();
        deletedCount++;
        freedBytes += size;
      } catch (_) {}
    }
  }

  return MediaCacheCleanResult(
    deletedCount: deletedCount,
    freedBytes: freedBytes,
  );
}
