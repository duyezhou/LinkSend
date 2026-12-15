import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:localsend_app/quick_share/quick_share_html.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

enum QuickShareMode { download, upload }

/// Returns true for virtual tunnel / CGNAT / link-local / loopback addresses
/// that should be deprioritized or excluded from LAN QR sharing.
bool isVirtualOrNonLanIp(String ip) {
  final trimmed = ip.trim();
  if (trimmed.isEmpty || trimmed.contains(':')) return true;
  if (trimmed.startsWith('127.') ||
      trimmed.startsWith('169.254.') ||
      trimmed.startsWith('198.18.') ||
      trimmed.startsWith('198.19.')) {
    return true;
  }
  final parts = trimmed.split('.');
  if (parts.length != 4) return true;
  if (parts[0] == '100') {
    final second = int.tryParse(parts[1]) ?? -1;
    if (second >= 64 && second <= 127) {
      return true; // Tailscale / RFC 6598 CGNAT 100.64.0.0/10
    }
  }
  return false;
}

/// Filters and ranks local IPv4 addresses so physical LAN adapters appear first
/// and Tailscale (100.64.0.0/10) / 198.18.0.0/15 tunnels are excluded when LAN IPs exist.
List<String> filterQuickShareIps(List<String> ips) {
  final uniqueIpv4 = <String>[];
  for (final raw in ips) {
    final ip = raw.trim();
    if (ip.isEmpty || ip.contains(':') || ip.startsWith('127.')) continue;
    if (!uniqueIpv4.contains(ip)) {
      uniqueIpv4.add(ip);
    }
  }
  final physical = uniqueIpv4.where((ip) => !isVirtualOrNonLanIp(ip)).toList();
  return physical.isNotEmpty ? physical : uniqueIpv4;
}

/// Parses a filename from an HTTP `Content-Disposition` header, prioritizing
/// RFC 5987 (`filename*=UTF-8''...`) before falling back to `filename="..."`.
String? parseContentDispositionFileName(String disposition) {
  if (disposition.isEmpty) return null;

  // RFC 5987: filename*=utf-8''%E4%B8%AD%E6%96%87.png (optional language tag)
  final rfc5987 = RegExp(
    r"""filename\*\s*=\s*(?:UTF-8|utf-8)'[^']*'([^;\r\n]+)""",
    caseSensitive: false,
  ).firstMatch(disposition);
  if (rfc5987 != null) {
    final encoded = rfc5987.group(1)!.trim().replaceAll('"', '');
    try {
      final decoded = Uri.decodeComponent(encoded);
      if (decoded.isNotEmpty) return decoded;
    } catch (_) {
      if (encoded.isNotEmpty) return encoded;
    }
  }

  // Standard quoted filename="example.png"
  final quoted = RegExp(r'filename\s*=\s*"((?:\\.|[^"\\])*)"', caseSensitive: false).firstMatch(disposition);
  if (quoted != null) {
    final unescaped = quoted.group(1)!.replaceAll(r'\"', '"').replaceAll(r'\\', r'\');
    if (unescaped.isNotEmpty) return unescaped;
  }

  // Unquoted fallback filename=example.png
  final unquoted = RegExp(r'filename\s*=\s*([^;\r\n]+)', caseSensitive: false).firstMatch(disposition);
  if (unquoted != null) {
    final val = unquoted.group(1)!.trim();
    if (val.isNotEmpty) return val;
  }

  return null;
}

/// Sanitizes an uploaded filename to prevent directory traversal (`../../`) and illegal OS chars.
String sanitizeQuickShareFileName(String raw) {
  final normalized = raw.replaceAll('\\', '/');
  final base = p.basename(normalized);
  final cleaned = base.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_').trim();
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
    return 'upload_${DateTime.now().millisecondsSinceEpoch}';
  }
  return cleaned;
}

class QuickShareServer {
  HttpServer? _server;
  Timer? _autoCloseTimer;
  String _token = '';
  QuickShareMode _mode = QuickShareMode.download;
  List<File> _sharedFiles = [];
  Directory? _uploadDir;
  void Function(File savedFile)? onFileUploaded;
  void Function()? _onClosed;

  int? get port => _server?.port;
  String get token => _token;
  QuickShareMode get mode => _mode;
  bool get isRunning => _server != null;
  List<File> get sharedFiles => List<File>.unmodifiable(_sharedFiles);

  Future<int> start({
    required QuickShareMode mode,
    List<File> sharedFiles = const [],
    Directory? uploadDir,
    Duration ttl = const Duration(minutes: 15),
    void Function(File savedFile)? onUploaded,
    void Function()? onClosed,
  }) async {
    await stop(notify: false);
    _mode = mode;
    _sharedFiles = List<File>.from(sharedFiles);
    _uploadDir = uploadDir;
    onFileUploaded = onUploaded;
    _onClosed = onClosed;
    _token = _generateToken(16); // 128-bit URL-safe token

    _server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    _server!.listen(
      _handleRequest,
      onError: (_) {},
      cancelOnError: false,
    );
    _autoCloseTimer = Timer(ttl, () {
      unawaited(stop());
    });
    return _server!.port;
  }

  Future<void> stop({bool notify = true}) async {
    _autoCloseTimer?.cancel();
    _autoCloseTimer = null;
    final srv = _server;
    _server = null;
    if (srv != null) {
      await srv.close(force: true);
      if (notify) {
        _onClosed?.call();
      }
    }
  }

  String buildUrl(String ip) {
    final currentPort = _server?.port;
    if (currentPort == null) {
      throw StateError('QuickShareServer is not running');
    }
    return 'http://$ip:$currentPort/s/$_token';
  }

  Future<void> _handleRequest(HttpRequest req) async {
    final segments = req.uri.pathSegments;
    // Enforce /s/<token> boundary on every route
    if (segments.length < 2 || segments[0] != 's' || segments[1] != _token) {
      req.response
        ..statusCode = HttpStatus.forbidden
        ..write('Forbidden');
      await _safeClose(req.response);
      return;
    }

    final subPath = segments.length > 2 ? segments.sublist(2).join('/') : '';
    try {
      if (req.method == 'GET' && subPath.isEmpty) {
        req.response
          ..headers.contentType = ContentType.html
          ..headers.set(HttpHeaders.cacheControlHeader, 'no-store')
          ..write(
            buildQuickShareHtml(
              mode: _mode == QuickShareMode.download ? 'download' : 'upload',
              token: _token,
              files: _sharedFiles
                  .asMap()
                  .entries
                  .map(
                    (e) => <String, dynamic>{
                      'index': e.key,
                      'name': p.basename(e.value.path),
                      'size': e.value.existsSync() ? e.value.lengthSync() : 0,
                    },
                  )
                  .toList(),
            ),
          );
        await _safeClose(req.response);
        return;
      }

      if (req.method == 'GET' && subPath.startsWith('dl/') && _mode == QuickShareMode.download) {
        final idx = int.tryParse(subPath.substring(3));
        if (idx == null || idx < 0 || idx >= _sharedFiles.length) {
          req.response.statusCode = HttpStatus.notFound;
          await _safeClose(req.response);
          return;
        }
        final file = _sharedFiles[idx];
        if (!await file.exists()) {
          req.response.statusCode = HttpStatus.notFound;
          await _safeClose(req.response);
          return;
        }
        await _serveFileWithRange(req, file);
        return;
      }

      if (req.method == 'POST' && subPath == 'upload' && _mode == QuickShareMode.upload) {
        await _handleUpload(req);
        return;
      }

      req.response.statusCode = HttpStatus.notFound;
      await _safeClose(req.response);
    } catch (e) {
      try {
        req.response
          ..statusCode = HttpStatus.internalServerError
          ..write('Error: $e');
      } catch (_) {}
      await _safeClose(req.response);
    }
  }

  Future<void> _serveFileWithRange(HttpRequest req, File file) async {
    final total = await file.length();
    final contentDisposition = buildQuickShareContentDisposition(p.basename(file.path));
    req.response.headers
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..set('Content-Disposition', contentDisposition)
      ..contentType = ContentType.binary;

    // 0-byte file always succeeds with 200 OK + Content-Length: 0.
    if (total == 0) {
      req.response
        ..statusCode = HttpStatus.ok
        ..contentLength = 0;
      await _safeClose(req.response);
      return;
    }

    final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
    if (rangeHeader != null) {
      final parsed = _parseByteRange(rangeHeader.trim(), total);
      if (parsed == null) {
        req.response
          ..statusCode = HttpStatus.requestedRangeNotSatisfiable
          ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total')
          ..contentLength = 0;
        await _safeClose(req.response);
        return;
      }

      final (start, end) = parsed;
      req.response
        ..statusCode = HttpStatus.partialContent
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/$total')
        ..contentLength = (end - start + 1);
      await req.response.addStream(file.openRead(start, end + 1));
      await _safeClose(req.response);
      return;
    }

    req.response
      ..statusCode = HttpStatus.ok
      ..contentLength = total;
    await req.response.addStream(file.openRead());
    await _safeClose(req.response);
  }

  /// Parses `Range: bytes=start-end` against [total] (> 0).
  /// Returns `(start, end)` inclusive, or `null` if invalid or out of bounds.
  (int, int)? _parseByteRange(String header, int total) {
    final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header);
    if (match == null) return null;
    final startStr = match.group(1)!;
    final endStr = match.group(2)!;
    if (startStr.isEmpty && endStr.isEmpty) return null;

    if (startStr.isEmpty) {
      // Suffix byte range: bytes=-N (last N bytes)
      final suffix = int.tryParse(endStr);
      if (suffix == null || suffix <= 0) return null;
      final start = max(0, total - suffix);
      return (start, total - 1);
    }

    final start = int.tryParse(startStr);
    if (start == null || start < 0 || start >= total) return null;

    if (endStr.isEmpty) {
      return (start, total - 1);
    }
    final parsedEnd = int.tryParse(endStr);
    if (parsedEnd == null || parsedEnd < start) return null;
    final end = min(parsedEnd, total - 1);
    return (start, end);
  }

  Future<void> _handleUpload(HttpRequest req) async {
    final dir = _uploadDir;
    if (dir == null) {
      req.response.statusCode = HttpStatus.internalServerError;
      await _safeClose(req.response);
      return;
    }
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }

    final contentType = req.headers.contentType;
    var boundary = contentType?.parameters['boundary'];
    if (boundary == null || boundary.isEmpty) {
      req.response.statusCode = HttpStatus.badRequest;
      await _safeClose(req.response);
      return;
    }
    if (boundary.startsWith('"') && boundary.endsWith('"') && boundary.length >= 2) {
      boundary = boundary.substring(1, boundary.length - 1);
    }

    final transformer = MimeMultipartTransformer(boundary);
    final savedNames = <String>[];
    final activePartFiles = <File>[];
    final outerError = Completer<Object>();
    final parts = StreamController<MimeMultipart>();
    final outerSub = transformer.bind(req).listen(
      parts.add,
      onError: (Object err, StackTrace st) {
        if (!outerError.isCompleted) {
          outerError.complete(err);
        }
        if (!parts.isClosed) {
          parts.addError(err, st);
        }
      },
      onDone: () {
        if (!parts.isClosed) {
          unawaited(parts.close());
        }
      },
      cancelOnError: true,
    );

    try {
      await for (final part in parts.stream) {
        final disposition = part.headers['content-disposition'] ?? '';
        final rawFileName = parseContentDispositionFileName(disposition);
        if (rawFileName == null) {
          final drainDone = Completer<void>();
          late StreamSubscription<List<int>> drainSub;
          drainSub = part.listen(
            (_) {},
            onError: (Object err, StackTrace st) {
              if (!drainDone.isCompleted) drainDone.completeError(err, st);
            },
            onDone: () {
              if (!drainDone.isCompleted) drainDone.complete();
            },
            cancelOnError: true,
          );
          final aborted = await Future.any<Object?>([
            drainDone.future.then<Object?>((_) => null),
            outerError.future,
          ]);
          await drainSub.cancel();
          if (aborted != null) throw aborted;
          continue;
        }

        final safeName = sanitizeQuickShareFileName(rawFileName);
        final partFile = File(
          p.join(dir.path, '.ls_qs_${DateTime.now().microsecondsSinceEpoch}_${_generateToken(6)}.part'),
        );
        activePartFiles.add(partFile);

        final sink = partFile.openWrite();
        var completed = false;
        StreamSubscription<List<int>>? partSub;
        try {
          final partDone = Completer<void>();
          var pendingBytes = 0;
          partSub = part.listen(
            (chunk) {
              sink.add(chunk);
              pendingBytes += chunk.length;
              if (pendingBytes >= 2 * 1024 * 1024) {
                pendingBytes = 0;
                partSub?.pause();
                unawaited(
                  sink.flush().then(
                    (_) {
                      if (!partDone.isCompleted && !outerError.isCompleted) {
                        partSub?.resume();
                      }
                    },
                    onError: (Object err, StackTrace st) {
                      if (!partDone.isCompleted) partDone.completeError(err, st);
                    },
                  ),
                );
              }
            },
            onError: (Object err, StackTrace st) {
              if (!partDone.isCompleted) partDone.completeError(err, st);
            },
            onDone: () {
              if (!partDone.isCompleted) partDone.complete();
            },
            cancelOnError: true,
          );

          final aborted = await Future.any<Object?>([
            partDone.future.then<Object?>((_) => null),
            outerError.future,
          ]);
          if (aborted != null) {
            throw aborted;
          }
          await sink.flush();
          await sink.close();
          completed = true;
        } finally {
          try {
            await partSub?.cancel();
          } catch (_) {}
          if (!completed) {
            try {
              await sink.close();
            } catch (_) {}
            try {
              if (await partFile.exists()) {
                await partFile.delete();
              }
            } catch (_) {}
          }
        }

        final target = await _uniqueFile(dir, safeName);
        try {
          await partFile.rename(target.path);
        } catch (_) {
          await partFile.copy(target.path);
          if (await partFile.exists()) {
            await partFile.delete();
          }
        }
        activePartFiles.remove(partFile);
        savedNames.add(p.basename(target.path));
        onFileUploaded?.call(target);
      }

      req.response
        ..statusCode = HttpStatus.ok
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'ok': true, 'files': savedNames}));
      await _safeClose(req.response);
    } catch (_) {
      // Ensure any residual .part files are wiped on aborted or malformed upload.
      for (final partFile in activePartFiles) {
        try {
          if (await partFile.exists()) {
            await partFile.delete();
          }
        } catch (_) {}
      }
      try {
        req.response.statusCode = HttpStatus.badRequest;
      } catch (_) {}
      await _safeClose(req.response);
    } finally {
      try {
        await outerSub.cancel();
      } catch (_) {}
      if (!parts.isClosed) {
        await parts.close();
      }
    }
  }

  Future<File> _uniqueFile(Directory dir, String name) async {
    var candidate = File(p.join(dir.path, name));
    if (!await candidate.exists()) return candidate;
    final stem = p.basenameWithoutExtension(name);
    final ext = p.extension(name);
    for (var i = 1; i < 9999; i++) {
      candidate = File(p.join(dir.path, '${stem}_$i$ext'));
      if (!await candidate.exists()) return candidate;
    }
    return candidate;
  }

  String _generateToken(int bytes) {
    final rng = Random.secure();
    final data = List<int>.generate(bytes, (_) => rng.nextInt(256));
    return base64UrlEncode(data).replaceAll('=', '');
  }

  Future<void> _safeClose(HttpResponse response) async {
    try {
      await response.close();
    } catch (_) {}
  }
}

/// Builds a standards-compliant Content-Disposition header with both an ASCII
/// `filename="..."` fallback (for WeChat / older Android WebViews) and an
/// RFC 5987 `filename*=UTF-8''...` parameter (with `'`, `(`, `)`, `*` escaped).
String buildQuickShareContentDisposition(String rawFileName) {
  final baseName = p.basename(rawFileName).replaceAll(RegExp(r'[\r\n\x00-\x1F\x7F]'), '_').trim();
  final safeBase = baseName.isEmpty ? 'download.bin' : baseName;

  var asciiFallback = safeBase
      .replaceAll('"', '_')
      .replaceAll('\\', '_')
      .replaceAll(RegExp(r'[^\x20-\x7E]'), '_');
  if (asciiFallback.replaceAll('_', '').replaceAll('.', '').trim().isEmpty) {
    final ext = p.extension(safeBase).replaceAll(RegExp(r'[^a-zA-Z0-9.]'), '');
    asciiFallback = ext.isNotEmpty ? 'download$ext' : 'download.bin';
  }

  final rfc5987 = Uri.encodeComponent(safeBase)
      .replaceAll("'", '%27')
      .replaceAll('(', '%28')
      .replaceAll(')', '%29')
      .replaceAll('*', '%2A');

  return 'attachment; filename="$asciiFallback"; filename*=UTF-8\'\'$rfc5987';
}
