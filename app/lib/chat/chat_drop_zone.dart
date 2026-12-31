import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/ui/linksend_motion.dart';
import 'package:logging/logging.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

final _logger = Logger('ChatDropZone');

/// Reads a single [DataReader] (from drag-and-drop or clipboard) and extracts
/// files, directories, raw images (PNG/JPEG/GIF/WEBP), URLs, and plain text.
Future<void> _collectFromReader(
  DataReader reader, {
  required List<String> filePaths,
  required List<String> directoryPaths,
  required List<InlineDroppedImage> inlineImages,
  required List<String> urls,
  required List<String> texts,
}) async {
  // 1. Local file or directory URI (highest priority when dragging from Explorer/Finder)
  if (reader.canProvide(Formats.fileUri)) {
    final uri = await _readValue(reader, Formats.fileUri);
    if (uri != null) {
      final path = uri.toFilePath(windows: Platform.isWindows);
      if (Directory(path).existsSync()) {
        directoryPaths.add(path);
        return;
      } else if (File(path).existsSync()) {
        filePaths.add(path);
        return;
      }
    }
  }

  // 2. Inline image data (e.g., dragged from browser or pasted screenshot)
  final imageFormats = <(SimpleFileFormat, String, String)>[
    (Formats.png, 'png', 'image/png'),
    (Formats.jpeg, 'jpg', 'image/jpeg'),
    (Formats.gif, 'gif', 'image/gif'),
    (Formats.webp, 'webp', 'image/webp'),
  ];
  for (final (format, ext, mime) in imageFormats) {
    if (reader.canProvide(format)) {
      final bytes = await _readFileBytes(reader, format);
      if (bytes != null && bytes.isNotEmpty) {
        final suggested = await reader.getSuggestedName();
        final fileName = (suggested != null && suggested.trim().isNotEmpty)
            ? (suggested.contains('.') ? suggested : '$suggested.$ext')
            : 'image_${DateTime.now().millisecondsSinceEpoch}.$ext';
        inlineImages.add(InlineDroppedImage(fileName: fileName, bytes: bytes, mimeType: mime));
        return;
      }
    }
  }

  // 3. Dragged URL / link (e.g., from browser address bar or webpage anchor)
  if (reader.canProvide(Formats.uri)) {
    final namedUri = await _readValue(reader, Formats.uri);
    if (namedUri != null) {
      final uriStr = namedUri.uri.toString().trim();
      if (uriStr.startsWith('http://') || uriStr.startsWith('https://')) {
        urls.add(uriStr);
        final name = namedUri.name?.trim();
        if (name != null && name.isNotEmpty && name != uriStr) {
          texts.add('$name\n$uriStr');
        }
        return;
      }
    }
  }

  // 4. Plain text
  if (reader.canProvide(Formats.plainText)) {
    final text = await _readValue(reader, Formats.plainText);
    if (text != null && text.trim().isNotEmpty) {
      texts.add(text);
    }
  }
}

Future<T?> _readValue<T extends Object>(DataReader reader, ValueFormat<T> format) {
  final completer = Completer<T?>();
  final progress = reader.getValue<T>(
    format,
    (value) {
      if (!completer.isCompleted) {
        completer.complete(value);
      }
    },
    onError: (err) {
      _logger.warning('Failed reading value format $format', err);
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    },
  );
  if (progress == null && !completer.isCompleted) {
    completer.complete(null);
  }
  return completer.future;
}

Future<Uint8List?> _readFileBytes(DataReader reader, FileFormat format) {
  final completer = Completer<Uint8List?>();
  final progress = reader.getFile(
    format,
    (file) async {
      try {
        final bytes = await file.readAll();
        if (!completer.isCompleted) {
          completer.complete(bytes);
        }
      } catch (e) {
        _logger.warning('Failed reading file stream for $format', e);
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      }
    },
    onError: (err) {
      _logger.warning('Failed reading file format $format', err);
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    },
  );
  if (progress == null && !completer.isCompleted) {
    completer.complete(null);
  }
  return completer.future;
}

/// Reads the system clipboard and turns whatever is on it (files, screenshots, URLs, or text)
/// into a [DroppedChatPayload] ready to send.
Future<DroppedChatPayload> readClipboardAsDroppedPayload() async {
  final clipboard = SystemClipboard.instance;
  if (clipboard == null) {
    return const DroppedChatPayload();
  }
  final reader = await clipboard.read();
  final filePaths = <String>[];
  final directoryPaths = <String>[];
  final inlineImages = <InlineDroppedImage>[];
  final urls = <String>[];
  final texts = <String>[];

  for (final item in reader.items) {
    await _collectFromReader(
      item,
      filePaths: filePaths,
      directoryPaths: directoryPaths,
      inlineImages: inlineImages,
      urls: urls,
      texts: texts,
    );
  }

  return DroppedChatPayload(
    filePaths: filePaths,
    directoryPaths: directoryPaths,
    inlineImages: inlineImages,
    url: urls.isNotEmpty ? urls.first : null,
    text: texts.isNotEmpty ? texts.join('\n') : null,
  );
}

/// Full-area drag-and-drop wrapper for a chat conversation that accepts files, folders,
/// images, URLs, and plain text directly from Explorer, browsers, or any desktop app.
class ChatDropZone extends StatefulWidget {
  final Widget child;
  final bool enabled;
  final Future<void> Function(DroppedChatPayload payload) onDropPayload;

  const ChatDropZone({
    required this.child,
    required this.onDropPayload,
    this.enabled = true,
    super.key,
  });

  @override
  State<ChatDropZone> createState() => _ChatDropZoneState();
}

class _ChatDropZoneState extends State<ChatDropZone> {
  bool _isDragging = false;

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) {
      return widget.child;
    }

    final theme = Theme.of(context);
    return DropRegion(
      formats: const [
        Formats.fileUri,
        Formats.png,
        Formats.jpeg,
        Formats.gif,
        Formats.webp,
        Formats.uri,
        Formats.plainText,
      ],
      onDropOver: (event) {
        if (!_isDragging) {
          setState(() => _isDragging = true);
        }
        return DropOperation.copy;
      },
      onDropLeave: (_) {
        if (_isDragging) {
          setState(() => _isDragging = false);
        }
      },
      onPerformDrop: (event) async {
        if (_isDragging) {
          setState(() => _isDragging = false);
        }

        final filePaths = <String>[];
        final directoryPaths = <String>[];
        final inlineImages = <InlineDroppedImage>[];
        final urls = <String>[];
        final texts = <String>[];

        for (final item in event.session.items) {
          final reader = item.dataReader;
          if (reader == null) {
            continue;
          }
          await _collectFromReader(
            reader,
            filePaths: filePaths,
            directoryPaths: directoryPaths,
            inlineImages: inlineImages,
            urls: urls,
            texts: texts,
          );
        }

        final payload = DroppedChatPayload(
          filePaths: filePaths,
          directoryPaths: directoryPaths,
          inlineImages: inlineImages,
          url: urls.isNotEmpty ? urls.first : null,
          text: texts.isNotEmpty ? texts.join('\n') : null,
        );

        if (!payload.isEmpty) {
          await widget.onDropPayload(payload);
        }
      },
      child: Stack(
        children: [
          widget.child,
          if (_isDragging)
            Positioned.fill(
              child: IgnorePointer(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween<double>(begin: 0.0, end: 1.0),
                    duration: LinkSendMotion.effectiveDuration(context, LinkSendMotion.medium),
                    curve: LinkSendMotion.snappy,
                    builder: (context, t, child) => Opacity(
                      opacity: t,
                      child: Transform.scale(
                        scale: 0.96 + 0.04 * t,
                        child: child,
                      ),
                    ),
                    child: Builder(
                      builder: (context) {
                        final glass = LinkSendGlassColors.of(context);
                        final isDark = theme.brightness == Brightness.dark;
                        return LinkSendGlassSurface(
                          enableBlur: true,
                          blurSigma: 18,
                          prismRim: true,
                          borderRadius: BorderRadius.circular(18),
                          color: isDark
                              ? const Color(0xFF0B1320).withValues(alpha: 0.78)
                              : Colors.white.withValues(alpha: 0.80),
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: RadialGradient(
                                center: Alignment.center,
                                radius: 0.95,
                                colors: [
                                  glass.accent.withValues(alpha: isDark ? 0.22 : 0.14),
                                  glass.accentSecondary.withValues(alpha: isDark ? 0.10 : 0.06),
                                  Colors.transparent,
                                ],
                                stops: const [0.0, 0.55, 1.0],
                              ),
                            ),
                            child: Center(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 72,
                                    height: 72,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: glass.accent.withValues(alpha: isDark ? 0.18 : 0.12),
                                      border: Border.all(
                                        color: glass.accent.withValues(alpha: 0.45),
                                        width: 1.5,
                                      ),
                                    ),
                                    alignment: Alignment.center,
                                    child: Icon(
                                      Icons.file_upload_outlined,
                                      size: 36,
                                      color: glass.accent,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Text(
                                    '松手直接发送到对话',
                                    style: theme.textTheme.titleLarge?.copyWith(
                                      color: theme.colorScheme.onSurface,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    '支持文件、文件夹、图片、文字、网页链接',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
