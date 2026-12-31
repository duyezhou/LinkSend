import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:file_selector/file_selector.dart' show XTypeGroup, getSaveLocation;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/ui/linksend_motion.dart';
import 'package:localsend_app/util/native/open_file.dart';
import 'package:localsend_app/util/native/open_folder.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:localsend_isolates/util/file_size_helper.dart';
import 'package:pasteboard/pasteboard.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:url_launcher/url_launcher.dart';

class ChatBubble extends StatelessWidget {
  final ChatMessage message;
  final VoidCallback? onRetry;
  final Future<void> Function({required bool deleteLocalFile})? onDelete;

  const ChatBubble({
    required this.message,
    this.onRetry,
    this.onDelete,
    super.key,
  });

  bool get _isSent => message.direction == ChatMessageDirection.sent;

  /// Resolves a usable local file path or `content://` URI, including recovering historical Android
  /// gallery/download files whose `filePath` was previously recorded as null when `saveToGallery` was active.
  String? get _resolvedPath {
    final raw = message.filePath;
    if (raw != null && raw.isNotEmpty) {
      if (raw.startsWith('content://')) {
        return raw;
      }
      if (File(raw).existsSync()) {
        return raw;
      }
    }
    if (Platform.isAndroid && message.fileName != null && message.fileName!.isNotEmpty) {
      final base = p.basename(message.fileName!);
      const candidateDirs = [
        '/storage/emulated/0/Pictures',
        '/storage/emulated/0/Pictures/LinkSend',
        '/storage/emulated/0/Download',
        '/storage/emulated/0/Download/LinkSend',
        '/storage/emulated/0/Movies',
        '/storage/emulated/0/DCIM/Camera',
      ];
      for (final dir in candidateDirs) {
        final candidate = '$dir/$base';
        try {
          if (File(candidate).existsSync()) {
            return candidate;
          }
        } catch (_) {}
      }
    }
    return null;
  }

  bool get _hasLocalPosixFile {
    final path = _resolvedPath;
    return path != null && !path.startsWith('content://');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final glass = LinkSendGlassColors.of(context);
    final fgColor = _isSent ? theme.colorScheme.onPrimaryContainer : theme.colorScheme.onSurface;

    return Align(
      alignment: _isSent ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onSecondaryTapUp: (details) => _showContextMenu(context, details.globalPosition),
          onLongPressStart: (details) => _showContextMenu(context, details.globalPosition),
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 12),
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
            decoration: BoxDecoration(
              gradient: _isSent
                  ? LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: glass.sentBubbleGradient,
                    )
                  : null,
              color: _isSent ? null : glass.receivedBubbleColor,
              border: Border.all(
                color: _isSent ? glass.sentBubbleBorder : glass.borderColor,
                width: 1,
              ),
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(18),
                topRight: const Radius.circular(18),
                bottomLeft: Radius.circular(_isSent ? 18 : 5),
                bottomRight: Radius.circular(_isSent ? 5 : 18),
              ),
              boxShadow: [
                BoxShadow(
                  color: glass.shadowColor.withValues(alpha: 0.16),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildBody(context, theme, fgColor),
                const SizedBox(height: 5),
                _buildFooter(context, theme, fgColor),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showContextMenu(BuildContext context, Offset globalPos) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;

    final path = _resolvedPath;
    final hasFile = _hasLocalPosixFile;
    final hasAnyOpenablePath = path != null;
    final isImage = message.type == ChatMessageType.image;
    final isFileOrFolder = message.type == ChatMessageType.file || message.type == ChatMessageType.folder;
    final isTextOrLink = message.type == ChatMessageType.text || message.type == ChatMessageType.link;
    final urls = isTextOrLink ? extractUrls(message.url ?? message.text ?? '') : const <String>[];
    final isDesktop = Platform.isWindows || Platform.isMacOS || Platform.isLinux;

    final items = <PopupMenuEntry<String>>[];

    if (isImage && hasFile) {
      items.addAll([
        const PopupMenuItem(
          value: 'copy_image',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.copy_rounded, size: 19),
            title: Text('复制图片'),
          ),
        ),
        const PopupMenuItem(
          value: 'save_quick',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.download_rounded, size: 19),
            title: Text('保存图片'),
          ),
        ),
        if (isDesktop)
          const PopupMenuItem(
            value: 'save_as',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.save_alt_rounded, size: 19),
              title: Text('另存为...'),
            ),
          ),
        const PopupMenuItem(
          value: 'preview',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.zoom_in_rounded, size: 19),
            title: Text('查看大图'),
          ),
        ),
        const PopupMenuItem(
          value: 'reveal',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.folder_open_rounded, size: 19),
            title: Text('打开所在文件夹'),
          ),
        ),
      ]);
    } else if (isImage && Platform.isAndroid) {
      items.add(
        const PopupMenuItem(
          value: 'open_gallery',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.photo_library_outlined, size: 19),
            title: Text('在系统相册中查看'),
          ),
        ),
      );
    } else if (isFileOrFolder && hasAnyOpenablePath) {
      if (hasFile && isDesktop) {
        items.add(
          const PopupMenuItem(
            value: 'copy_file',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.file_copy_outlined, size: 19),
              title: Text('复制文件'),
            ),
          ),
        );
      }
      if (hasFile && message.type == ChatMessageType.file) {
        items.add(
          PopupMenuItem(
            value: isDesktop ? 'save_as' : 'save_quick',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.save_alt_rounded, size: 19),
              title: Text(isDesktop ? '另存为...' : '保存副本'),
            ),
          ),
        );
      }
      items.addAll([
        const PopupMenuItem(
          value: 'open_file',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.open_in_new_rounded, size: 19),
            title: Text('打开'),
          ),
        ),
        const PopupMenuItem(
          value: 'reveal',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.folder_open_rounded, size: 19),
            title: Text('打开所在文件夹'),
          ),
        ),
      ]);
    } else if (isTextOrLink) {
      items.add(
        const PopupMenuItem(
          value: 'copy_text',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.copy_rounded, size: 19),
            title: Text('复制文本'),
          ),
        ),
      );
      if (urls.isNotEmpty || (message.url != null && message.url!.isNotEmpty)) {
        items.add(
          const PopupMenuItem(
            value: 'open_url',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.open_in_browser_rounded, size: 19),
              title: Text('打开链接'),
            ),
          ),
        );
      }
    }

    if (onDelete != null) {
      if (items.isNotEmpty) {
        items.add(const PopupMenuDivider());
      }
      items.add(
        PopupMenuItem(
          value: 'delete_msg',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.delete_outline_rounded, size: 19, color: Theme.of(context).colorScheme.error),
            title: Text('删除记录', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        ),
      );
      if (hasFile && !_isSent) {
        items.add(
          PopupMenuItem(
            value: 'delete_both',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.delete_forever_rounded, size: 19, color: Theme.of(context).colorScheme.error),
              title: Text('删除记录及本地文件', style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ),
          ),
        );
      }
    }

    if (items.isEmpty) return;

    final selected = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(globalPos.dx, globalPos.dy, 1, 1),
        Offset.zero & overlay.size,
      ),
      items: items,
    );

    if (selected == null || !context.mounted) return;

    switch (selected) {
      case 'copy_image':
        if (path != null) await _copyImageToClipboard(context, path);
      case 'copy_file':
        if (path != null) await _copyFileToClipboard(context, path);
      case 'save_quick':
        if (path != null) await _quickSaveCopy(context, path);
      case 'save_as':
        if (path != null) await _saveFileAs(context, path);
      case 'preview':
        if (path != null) _showImageLightbox(context, path);
      case 'open_file':
        if (path != null) {
          await openFile(
            context,
            message.type == ChatMessageType.image ? FileType.image : FileType.other,
            path,
          );
        }
      case 'open_gallery':
        try {
          await const MethodChannel('org.localsend.localsend_app/localsend').invokeMethod<void>('openGallery');
        } catch (_) {}
      case 'reveal':
        if (path != null) await _revealInFolder(context, path);
      case 'copy_text':
        await Clipboard.setData(ClipboardData(text: message.text ?? message.url ?? ''));
        if (context.mounted) context.showSnackBar('已复制到剪贴板');
      case 'open_url':
        final u = message.url ?? (urls.isNotEmpty ? urls.first : '');
        if (u.isNotEmpty) await _openUrl(context, u);
      case 'delete_msg':
        await onDelete?.call(deleteLocalFile: false);
      case 'delete_both':
        await onDelete?.call(deleteLocalFile: true);
    }
  }

  static Future<Uint8List?> _ensurePngBytes(String path) async {
    final raw = await File(path).readAsBytes();
    if (raw.length > 8 && raw[0] == 0x89 && raw[1] == 0x50 && raw[2] == 0x4E && raw[3] == 0x47) {
      return raw;
    }
    return Isolate.run(() {
      final decoded = img.decodeImage(raw);
      if (decoded == null) return null;
      return Uint8List.fromList(img.encodePng(decoded));
    });
  }

  Future<void> _copyImageToClipboard(BuildContext context, String path) async {
    try {
      final pngBytes = await _ensurePngBytes(path);
      final sysClip = SystemClipboard.instance;
      if (sysClip != null && pngBytes != null) {
        final item = DataWriterItem();
        item.add(Formats.png(pngBytes));
        item.add(Formats.fileUri(Uri.file(path, windows: Platform.isWindows)));
        await sysClip.write([item]);
      } else if (pngBytes != null) {
        await Pasteboard.writeImage(pngBytes);
      } else {
        await Pasteboard.writeFiles([path]);
      }
      if (context.mounted) {
        context.showSnackBar('已复制图片到剪贴板');
      }
    } catch (e) {
      try {
        await Pasteboard.writeFiles([path]);
        if (context.mounted) context.showSnackBar('已复制图片文件到剪贴板');
      } catch (_) {
        if (context.mounted) context.showSnackBar('复制图片失败：$e');
      }
    }
  }

  Future<void> _copyFileToClipboard(BuildContext context, String path) async {
    try {
      final sysClip = SystemClipboard.instance;
      if (sysClip != null) {
        final item = DataWriterItem();
        item.add(Formats.fileUri(Uri.file(path, windows: Platform.isWindows)));
        await sysClip.write([item]);
      } else {
        await Pasteboard.writeFiles([path]);
      }
      if (context.mounted) context.showSnackBar('已复制文件到剪贴板');
    } catch (e) {
      if (context.mounted) context.showSnackBar('复制文件失败：$e');
    }
  }

  static Future<String> _sniffImageExtension(String path) async {
    try {
      final header = await File(path).openRead(0, 12).fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk));
      if (header.length >= 8 && header[0] == 0x89 && header[1] == 0x50 && header[2] == 0x4E && header[3] == 0x47) {
        return '.png';
      }
      if (header.length >= 3 && header[0] == 0xFF && header[1] == 0xD8 && header[2] == 0xFF) {
        return '.jpg';
      }
      if (header.length >= 12 &&
          header[0] == 0x52 &&
          header[1] == 0x49 &&
          header[2] == 0x46 &&
          header[3] == 0x46 &&
          header[8] == 0x57 &&
          header[9] == 0x45 &&
          header[10] == 0x42 &&
          header[11] == 0x50) {
        return '.webp';
      }
      if (header.length >= 4 && header[0] == 0x47 && header[1] == 0x49 && header[2] == 0x46 && header[3] == 0x38) {
        return '.gif';
      }
    } catch (_) {}
    return '.jpg';
  }

  Future<void> _quickSaveCopy(BuildContext context, String sourcePath) async {
    try {
      var fileName = message.fileName != null ? p.basename(message.fileName!) : p.basename(sourcePath);
      if (p.extension(fileName).isEmpty) {
        final srcExt = p.extension(sourcePath);
        final fallbackExt = srcExt.isNotEmpty
            ? srcExt
            : (message.type == ChatMessageType.image ? await _sniffImageExtension(sourcePath) : '');
        if (fallbackExt.isNotEmpty) {
          fileName = '$fileName$fallbackExt';
        }
      }
      Directory targetDir;
      if (Platform.isWindows) {
        final userProfile = Platform.environment['USERPROFILE'];
        final basePics = userProfile != null ? Directory(p.join(userProfile, 'Pictures', 'LinkSend')) : null;
        if (basePics != null && message.type == ChatMessageType.image) {
          targetDir = basePics;
        } else {
          final dl = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
          targetDir = Directory(p.join(dl.path, 'LinkSend'));
        }
      } else if (Platform.isAndroid) {
        targetDir = Directory(
          message.type == ChatMessageType.image ? '/storage/emulated/0/Pictures/LinkSend' : '/storage/emulated/0/Download/LinkSend',
        );
      } else {
        final dl = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
        targetDir = Directory(p.join(dl.path, 'LinkSend'));
      }

      if (!await targetDir.exists()) {
        await targetDir.create(recursive: true);
      }

      var dstPath = p.join(targetDir.path, fileName);
      if (p.equals(p.normalize(sourcePath), p.normalize(dstPath))) {
        if (context.mounted) context.showSnackBar('已保存在：$dstPath');
        return;
      }
      var counter = 1;
      final stem = p.basenameWithoutExtension(fileName);
      final ext = p.extension(fileName);
      while (await File(dstPath).exists()) {
        dstPath = p.join(targetDir.path, '$stem ($counter)$ext');
        counter++;
      }

      await File(sourcePath).copy(dstPath);
      if (Platform.isAndroid) {
        unawaited(
          const MethodChannel('org.localsend.localsend_app/localsend').invokeMethod<bool>('scanFile', {'path': dstPath}),
        );
      }
      if (context.mounted) {
        context.showSnackBar('已保存至：$dstPath');
      }
    } catch (e) {
      if (context.mounted) {
        context.showSnackBar('保存失败：$e');
      }
    }
  }

  Future<void> _saveFileAs(BuildContext context, String sourcePath) async {
    try {
      var suggested = message.fileName != null ? p.basename(message.fileName!) : p.basename(sourcePath);
      var defaultExt = p.extension(suggested);
      if (defaultExt.isEmpty) {
        defaultExt = p.extension(sourcePath);
      }
      if (defaultExt.isEmpty && message.type == ChatMessageType.image) {
        defaultExt = await _sniffImageExtension(sourcePath);
      }
      if (p.extension(suggested).isEmpty && defaultExt.isNotEmpty) {
        suggested = '$suggested$defaultExt';
      }
      final extNoDot = defaultExt.replaceFirst('.', '');
      final loc = await getSaveLocation(
        suggestedName: suggested,
        acceptedTypeGroups: extNoDot.isNotEmpty
            ? [
                XTypeGroup(
                  label: '${extNoDot.toUpperCase()} 文件 (*.$extNoDot)',
                  extensions: [extNoDot],
                ),
              ]
            : const [],
      );
      if (loc == null || loc.path.isEmpty) return;

      final savePath = resolveSaveAsDestinationPath(
        chosenPath: loc.path,
        defaultExtension: defaultExt,
      );

      if (!p.equals(p.normalize(loc.path), p.normalize(savePath)) &&
          !p.equals(p.normalize(sourcePath), p.normalize(savePath)) &&
          await File(savePath).exists()) {
        if (!context.mounted) return;
        final overwrite = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('确认覆盖文件'),
            content: Text('目标位置已存在「${p.basename(savePath)}」，是否替换现有文件？'),
            actions: [
              TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('取消')),
              FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('替换')),
            ],
          ),
        );
        if (overwrite != true) return;
      }

      if (!p.equals(p.normalize(sourcePath), p.normalize(savePath))) {
        if (message.type == ChatMessageType.image &&
            p.extension(savePath).toLowerCase() == '.png' &&
            defaultExt.toLowerCase() != '.png') {
          final pngBytes = await _ensurePngBytes(sourcePath);
          if (pngBytes != null) {
            await File(savePath).writeAsBytes(pngBytes, flush: true);
          } else {
            await File(sourcePath).copy(savePath);
          }
        } else {
          await File(sourcePath).copy(savePath);
        }
      }
      if (context.mounted) {
        context.showSnackBar('已另存至：$savePath');
      }
    } catch (e) {
      if (context.mounted) {
        context.showSnackBar('另存为失败：$e');
      }
    }
  }

  Widget _buildBody(BuildContext context, ThemeData theme, Color fgColor) {
    switch (message.type) {
      case ChatMessageType.text:
        return _buildTextBody(context, theme, fgColor);
      case ChatMessageType.link:
        return _buildLinkBody(context, theme, fgColor);
      case ChatMessageType.image:
        return _buildImageBody(context, theme, fgColor);
      case ChatMessageType.file:
      case ChatMessageType.folder:
        return _buildFileBody(context, theme, fgColor);
    }
  }

  Widget _buildTextBody(BuildContext context, ThemeData theme, Color fgColor) {
    final content = message.text ?? '';
    final urls = extractUrls(content);
    if (urls.isEmpty) {
      return SelectableText(
        content,
        contextMenuBuilder: (_, _) => const SizedBox.shrink(),
        style: theme.textTheme.bodyMedium?.copyWith(color: fgColor, height: 1.35),
      );
    }

    final spans = <InlineSpan>[];
    int cursor = 0;
    for (final url in urls) {
      final idx = content.indexOf(url, cursor);
      if (idx < 0) {
        continue;
      }
      if (idx > cursor) {
        spans.add(TextSpan(text: content.substring(cursor, idx)));
      }
      spans.add(
        TextSpan(
          text: url,
          style: TextStyle(
            color: theme.colorScheme.primary,
            decoration: TextDecoration.underline,
          ),
          recognizer: TapGestureRecognizer()..onTap = () => _openUrl(context, url),
        ),
      );
      cursor = idx + url.length;
    }
    if (cursor < content.length) {
      spans.add(TextSpan(text: content.substring(cursor)));
    }

    return SelectableText.rich(
      TextSpan(
        style: theme.textTheme.bodyMedium?.copyWith(color: fgColor, height: 1.35),
        children: spans,
      ),
      contextMenuBuilder: (_, _) => const SizedBox.shrink(),
    );
  }

  Widget _buildLinkBody(BuildContext context, ThemeData theme, Color fgColor) {
    final targetUrl = message.url ?? message.text ?? '';
    final uri = Uri.tryParse(targetUrl);
    final host = uri?.host.isNotEmpty == true ? uri!.host : targetUrl;
    final extraText = (message.text != null && message.text!.trim() != targetUrl.trim()) ? message.text!.trim() : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (extraText != null) ...[
          SelectableText(
            extraText,
            contextMenuBuilder: (_, _) => const SizedBox.shrink(),
            style: theme.textTheme.bodyMedium?.copyWith(color: fgColor),
          ),
          const SizedBox(height: 6),
        ],
        InkWell(
          onTap: () => _openUrl(context, targetUrl),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface.withValues(alpha: 0.7),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.link_rounded, color: theme.colorScheme.primary, size: 22),
                const SizedBox(width: 8),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        host,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        targetUrl,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: (_isSent && theme.brightness == Brightness.dark)
                              ? const Color(0xFFCCFBF1).withValues(alpha: 0.82)
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.open_in_new,
                  size: 16,
                  color: (_isSent && theme.brightness == Brightness.dark)
                      ? const Color(0xFFCCFBF1).withValues(alpha: 0.82)
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildImageBody(BuildContext context, ThemeData theme, Color fgColor) {
    final path = _resolvedPath;
    final canRenderLocal = _hasLocalPosixFile && path != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (canRenderLocal)
          GestureDetector(
            onTap: () => _showImageLightbox(context, path),
            onSecondaryTapUp: (d) => _showContextMenu(context, d.globalPosition),
            onLongPressStart: (d) => _showContextMenu(context, d.globalPosition),
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: LinkSendGlassColors.of(context).borderColor),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(11),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 280, maxHeight: 280),
                  child: Image.file(
                    File(path),
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => _buildFileBody(context, theme, fgColor),
                  ),
                ),
              ),
            ),
          )
        else
          _buildFileBody(context, theme, fgColor),
        if (message.status == ChatMessageStatus.sending || message.status == ChatMessageStatus.queued) ...[
          const SizedBox(height: 8),
          LiquidProgressBar(value: message.status == ChatMessageStatus.queued ? null : message.progress),
        ],
        if (canRenderLocal && message.fileName != null) ...[
          const SizedBox(height: 5),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  message.fileName!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(color: fgColor.withValues(alpha: 0.8)),
                ),
              ),
              const SizedBox(width: 4),
              MorphCopyButton(
                tooltip: '复制图片',
                size: 15,
                padding: const EdgeInsets.all(2),
                color: fgColor.withValues(alpha: 0.85),
                onCopy: () => _copyImageToClipboard(context, path),
              ),
              const SizedBox(width: 4),
              Tooltip(
                message: Platform.isWindows || Platform.isMacOS || Platform.isLinux ? '另存为...' : '保存图片',
                child: InkWell(
                  onTap: () => (Platform.isWindows || Platform.isMacOS || Platform.isLinux)
                      ? _saveFileAs(context, path)
                      : _quickSaveCopy(context, path),
                  child: Icon(Icons.save_alt_rounded, size: 16, color: fgColor.withValues(alpha: 0.85)),
                ),
              ),
              const SizedBox(width: 6),
              Tooltip(
                message: Platform.isAndroid ? '用系统应用打开' : '打开所在目录',
                child: InkWell(
                  onTap: () => _revealInFolder(context, path),
                  child: Icon(
                    Platform.isAndroid ? Icons.open_in_new_rounded : Icons.folder_open,
                    size: 16,
                    color: fgColor.withValues(alpha: 0.85),
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildFileBody(BuildContext context, ThemeData theme, Color fgColor) {
    final path = _resolvedPath;
    final sizeText = message.fileSize != null ? message.fileSize!.asReadableFileSize : '';
    final isTransferring = message.status == ChatMessageStatus.sending || message.status == ChatMessageStatus.queued;

    VoidCallback? onTapAction;
    if (path != null) {
      onTapAction = () => openFile(
            context,
            message.type == ChatMessageType.image ? FileType.image : FileType.other,
            path,
          );
    } else if (Platform.isAndroid && message.type == ChatMessageType.image && !isTransferring) {
      onTapAction = () async {
        try {
          await const MethodChannel('org.localsend.localsend_app/localsend').invokeMethod<void>('openGallery');
        } catch (_) {}
      };
    }

    final glass = LinkSendGlassColors.of(context);
    final secondaryTextColor = (_isSent && theme.brightness == Brightness.dark)
        ? const Color(0xFFCCFBF1).withValues(alpha: 0.82)
        : theme.colorScheme.onSurfaceVariant;
    final labelStyle = (theme.textTheme.labelMedium ?? const TextStyle(fontSize: 12)).copyWith(
      fontSize: 12,
      color: secondaryTextColor,
    );
    return InkWell(
      onTap: onTapAction,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        constraints: const BoxConstraints(minWidth: 228),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        decoration: BoxDecoration(
          color: theme.brightness == Brightness.dark
              ? Colors.black.withValues(alpha: 0.28)
              : Colors.white.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isTransferring ? glass.accent.withValues(alpha: 0.42) : glass.borderColor,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: glass.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: glass.accent.withValues(alpha: 0.28)),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    message.type == ChatMessageType.image ? Icons.image_outlined : Icons.insert_drive_file_outlined,
                    size: 22,
                    color: glass.accent,
                  ),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        message.fileName ?? '文件',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                      ),
                      if (sizeText.isNotEmpty)
                        Text(
                          sizeText,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: secondaryTextColor,
                          ),
                        ),
                    ],
                  ),
                ),
                AnimatedSwitcher(
                  duration: LinkSendMotion.effectiveDuration(context, LinkSendMotion.fast),
                  switchInCurve: LinkSendMotion.snappy,
                  switchOutCurve: Curves.easeOut,
                  child: isTransferring
                      ? Padding(
                          key: const ValueKey('ring'),
                          padding: const EdgeInsets.only(left: 8),
                          child: LiquidProgressRing(
                            value: message.status == ChatMessageStatus.queued ? null : message.progress,
                            size: 46,
                          ),
                        )
                      : (path != null
                          ? Padding(
                              key: const ValueKey('open_action'),
                              padding: const EdgeInsets.only(left: 8),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.check_circle_rounded, size: 16, color: glass.onlineText),
                                  const SizedBox(width: 2),
                                  IconButton(
                                    tooltip: Platform.isAndroid ? '打开文件' : '打开所在目录',
                                    visualDensity: VisualDensity.compact,
                                    icon: Icon(Platform.isAndroid ? Icons.open_in_new_rounded : Icons.folder_open, size: 18),
                                    onPressed: () => _revealInFolder(context, path),
                                  ),
                                ],
                              ),
                            )
                          : const SizedBox.shrink(key: ValueKey('empty_action'))),
                ),
              ],
            ),
            if (isTransferring) ...[
              const SizedBox(height: 10),
              LiquidProgressBar(value: message.status == ChatMessageStatus.queued ? null : message.progress),
              if (message.status == ChatMessageStatus.queued) ...[
                const SizedBox(height: 4),
                Text('排队中...', style: labelStyle),
              ],
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFooter(BuildContext context, ThemeData theme, Color fgColor) {
    final localTime = message.createdAt.toLocal();
    final hh = localTime.hour.toString().padLeft(2, '0');
    final mm = localTime.minute.toString().padLeft(2, '0');
    final subtle = (_isSent && theme.brightness == Brightness.dark)
        ? const Color(0xFFCCFBF1).withValues(alpha: 0.82)
        : fgColor.withValues(alpha: 0.72);

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('$hh:$mm', style: theme.textTheme.labelSmall?.copyWith(color: subtle)),
        if (message.type == ChatMessageType.text || message.type == ChatMessageType.link) ...[
          const SizedBox(width: 4),
          MorphCopyButton(
            tooltip: '复制文本',
            size: 13,
            padding: const EdgeInsets.all(2),
            color: subtle,
            onCopy: () async {
              await Clipboard.setData(ClipboardData(text: message.text ?? message.url ?? ''));
              if (context.mounted) {
                context.showSnackBar('已复制到剪贴板');
              }
            },
          ),
        ],
        if (_isSent) ...[
          const SizedBox(width: 6),
          switch (message.status) {
            ChatMessageStatus.queued => Icon(Icons.schedule, size: 14, color: subtle),
            ChatMessageStatus.sending => SizedBox(
              width: 12,
              height: 12,
              child: CircularProgressIndicator(strokeWidth: 1.6, color: subtle),
            ),
            ChatMessageStatus.sent => Icon(Icons.done_all, size: 14, color: theme.colorScheme.primary),
            ChatMessageStatus.failed => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline, size: 14, color: theme.colorScheme.error),
                const SizedBox(width: 4),
                Text(
                  message.errorMessage ?? '发送失败',
                  style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.error),
                ),
                if (onRetry != null) ...[
                  const SizedBox(width: 4),
                  InkWell(
                    onTap: onRetry,
                    child: Text(
                      '重试',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.bold,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          },
        ],
      ],
    );
  }

  Future<void> _openUrl(BuildContext context, String rawUrl) async {
    final uri = Uri.tryParse(rawUrl);
    if (uri != null && await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else if (context.mounted) {
      context.showSnackBar('无法打开链接：$rawUrl');
    }
  }

  Future<void> _revealInFolder(BuildContext context, String path) async {
    if (path.startsWith('content://')) {
      await openFile(
        context,
        message.type == ChatMessageType.image ? FileType.image : FileType.other,
        path,
      );
      return;
    }
    if (Platform.isAndroid && path.startsWith('/data/')) {
      await openFile(
        context,
        message.type == ChatMessageType.image ? FileType.image : FileType.other,
        path,
      );
      return;
    }
    await openFolder(folderPath: p.dirname(path), fileName: p.basename(path));
  }

  void _showImageLightbox(BuildContext context, String path) {
    final isDesktop = Platform.isWindows || Platform.isMacOS || Platform.isLinux;
    unawaited(
      showDialog<void>(
        context: context,
        builder: (dlgCtx) => Dialog(
          backgroundColor: Colors.black87,
          insetPadding: const EdgeInsets.all(16),
          child: Stack(
            children: [
              InteractiveViewer(
                minScale: 0.5,
                maxScale: 5.0,
                child: Center(child: Image.file(File(path))),
              ),
              Positioned(
                top: 10,
                right: 10,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton.filledTonal(
                      tooltip: '复制图片',
                      icon: const Icon(Icons.copy_rounded),
                      onPressed: () => _copyImageToClipboard(context, path),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filledTonal(
                      tooltip: isDesktop ? '另存为...' : '保存图片',
                      icon: const Icon(Icons.save_alt_rounded),
                      onPressed: () => isDesktop ? _saveFileAs(context, path) : _quickSaveCopy(context, path),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filled(
                      tooltip: '关闭',
                      icon: const Icon(Icons.close),
                      onPressed: () => Navigator.of(dlgCtx).pop(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Ensures paths returned by native desktop Save-As dialogs keep [defaultExtension]
/// when the user enters a custom name without typing an extension (e.g. `水平仪` -> `水平仪.jpg`).
String resolveSaveAsDestinationPath({
  required String chosenPath,
  required String defaultExtension,
}) {
  final trimmed = chosenPath.trim();
  if (trimmed.isEmpty) return trimmed;
  var normExt = defaultExtension.trim();
  if (normExt.isEmpty) return trimmed;
  if (!normExt.startsWith('.')) {
    normExt = '.$normExt';
  }
  final currentExt = p.extension(trimmed);
  if (currentExt.isEmpty || currentExt == '.') {
    final base = trimmed.endsWith('.') ? trimmed.substring(0, trimmed.length - 1) : trimmed;
    return '$base$normExt';
  }
  return trimmed;
}
