import 'dart:async';

import 'package:flutter/material.dart';
import 'package:localsend_app/util/native/android_native_bridge.dart';

const _ignoredTempExtensions = <String>{
  'tmp',
  'temp',
  'crdownload',
  'part',
  'downloading',
  'bak',
};

class RecentDownloadedFile {
  final String path;
  final String name;
  final int size;
  final int modifiedMs;
  final String source;
  final String sourceLabel;
  final String extension;

  const RecentDownloadedFile({
    required this.path,
    required this.name,
    required this.size,
    required this.modifiedMs,
    required this.source,
    required this.sourceLabel,
    required this.extension,
  });

  factory RecentDownloadedFile.fromMap(Map<dynamic, dynamic> map) {
    final path = (map['path'] as String? ?? '').trim();
    final name = (map['name'] as String? ?? '').trim();
    final classified = classifyRecentFileSource(path);
    final source = (map['source'] as String? ?? '').trim();
    final sourceLabel = (map['sourceLabel'] as String? ?? '').trim();
    final extRaw = (map['extension'] as String? ?? '').trim().toLowerCase();
    final dotIdx = name.lastIndexOf('.');
    final derivedExt = (dotIdx >= 0 && dotIdx < name.length - 1) ? name.substring(dotIdx + 1).toLowerCase() : '';
    return RecentDownloadedFile(
      path: path,
      name: name.isNotEmpty ? name : path.split(RegExp(r'[\\/]')).last,
      size: (map['size'] as num?)?.toInt() ?? 0,
      modifiedMs: (map['modifiedMs'] as num?)?.toInt() ?? 0,
      source: source.isNotEmpty ? source : classified.source,
      sourceLabel: sourceLabel.isNotEmpty ? sourceLabel : classified.label,
      extension: extRaw.isNotEmpty ? extRaw : derivedExt,
    );
  }
}

({String source, String label}) classifyRecentFileSource(String path) {
  final norm = path.replaceAll('\\', '/').toLowerCase();
  if (norm.contains('/download/weixin/') || norm.contains('/tencent/micromsg/download/')) {
    return (source: 'wechat', label: '微信');
  }
  if (norm.contains('/download/dingtalk/') || norm.contains('/dingtalk/')) {
    return (source: 'dingtalk', label: '钉钉');
  }
  if (norm.contains('/download/qqfile_recv/')) {
    return (source: 'qq', label: 'QQ');
  }
  if (norm.contains('/download/feishu/') || norm.contains('/download/lark/')) {
    return (source: 'feishu', label: '飞书');
  }
  if (norm.contains('/documents/')) {
    return (source: 'documents', label: '文档');
  }
  return (source: 'download', label: '下载');
}

bool isIgnoredTempFileName(String name) {
  final trimmed = name.trim();
  if (trimmed.isEmpty || trimmed.startsWith('.')) {
    return true;
  }
  final dotIdx = trimmed.lastIndexOf('.');
  if (dotIdx > 0 && dotIdx < trimmed.length - 1) {
    final ext = trimmed.substring(dotIdx + 1).toLowerCase();
    if (_ignoredTempExtensions.contains(ext)) {
      return true;
    }
  }
  return false;
}

String formatRelativeFileTime(int modifiedMs, DateTime now) {
  if (modifiedMs <= 0) return '';
  final modified = DateTime.fromMillisecondsSinceEpoch(modifiedMs);
  final diff = now.difference(modified);
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays == 1) return '昨天';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  final m = modified.month.toString().padLeft(2, '0');
  final d = modified.day.toString().padLeft(2, '0');
  return '$m-$d';
}

String formatCompactFileSize(int bytes) {
  if (bytes < 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024.0;
  if (kb < 1024) return '${kb.toStringAsFixed(kb < 10 ? 1 : 0)} KB';
  final mb = kb / 1024.0;
  if (mb < 1024) return '${mb.toStringAsFixed(mb < 10 ? 1 : 0)} MB';
  final gb = mb / 1024.0;
  return '${gb.toStringAsFixed(2)} GB';
}

Future<List<String>?> showRecentDownloadsSheet({
  required BuildContext context,
  required Future<void> Function() onOpenSystemPicker,
}) {
  return showModalBottomSheet<List<String>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _RecentDownloadsSheet(
      onOpenSystemPicker: onOpenSystemPicker,
    ),
  );
}

class _RecentDownloadsSheet extends StatefulWidget {
  final Future<void> Function() onOpenSystemPicker;

  const _RecentDownloadsSheet({
    required this.onOpenSystemPicker,
  });

  @override
  State<_RecentDownloadsSheet> createState() => _RecentDownloadsSheetState();
}

class _RecentDownloadsSheetState extends State<_RecentDownloadsSheet> with WidgetsBindingObserver {
  bool _loading = true;
  bool _hasPermission = true;
  List<RecentDownloadedFile> _files = const [];
  String _selectedSource = 'all';
  final Set<String> _selectedPaths = <String>{};
  bool _waitingPermissionReturn = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AndroidNativeBridge.instance.setRecentDownloadsChangedCallback(_onLiveFilesChanged);
    unawaited(_refresh(startWatch: true));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    AndroidNativeBridge.instance.setRecentDownloadsChangedCallback(null);
    unawaited(AndroidNativeBridge.instance.stopRecentDownloadsWatch());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _waitingPermissionReturn) {
      _waitingPermissionReturn = false;
      unawaited(_refresh(startWatch: true));
    }
  }

  void _onLiveFilesChanged() {
    if (!mounted) return;
    unawaited(_reloadFilesOnly());
  }

  Future<void> _refresh({bool startWatch = false}) async {
    if (mounted) {
      setState(() => _loading = true);
    }
    final granted = await AndroidNativeBridge.instance.hasAllFilesPermission();
    final files = granted ? await _loadFilteredList() : const <RecentDownloadedFile>[];
    if (startWatch && granted) {
      unawaited(AndroidNativeBridge.instance.startRecentDownloadsWatch());
    }
    if (!mounted) return;
    setState(() {
      _hasPermission = granted;
      _files = files;
      _loading = false;
      final available = _availableSources(files).map((e) => e.source).toSet();
      if (_selectedSource != 'all' && !available.contains(_selectedSource)) {
        _selectedSource = 'all';
      }
      final validPaths = files.map((e) => e.path).toSet();
      _selectedPaths.removeWhere((p) => !validPaths.contains(p));
    });
  }

  Future<void> _reloadFilesOnly() async {
    final files = await _loadFilteredList();
    if (!mounted) return;
    setState(() {
      _files = files;
      final validPaths = files.map((e) => e.path).toSet();
      _selectedPaths.removeWhere((p) => !validPaths.contains(p));
    });
  }

  Future<List<RecentDownloadedFile>> _loadFilteredList() async {
    final raw = await AndroidNativeBridge.instance.listRecentDownloadedFiles(
      maxAgeDays: 7,
      limit: 50,
    );
    return raw
        .map(RecentDownloadedFile.fromMap)
        .where((f) => f.path.isNotEmpty && !isIgnoredTempFileName(f.name))
        .toList();
  }

  List<({String source, String label})> _availableSources(List<RecentDownloadedFile> files) {
    final map = <String, String>{};
    for (final f in files) {
      map.putIfAbsent(f.source, () => f.sourceLabel);
    }
    const order = ['wechat', 'dingtalk', 'qq', 'feishu', 'download', 'documents'];
    final list = <({String source, String label})>[];
    for (final key in order) {
      if (map.containsKey(key)) {
        list.add((source: key, label: map[key]!));
      }
    }
    for (final entry in map.entries) {
      if (!order.contains(entry.key)) {
        list.add((source: entry.key, label: entry.value));
      }
    }
    return list;
  }

  IconData _iconForExtension(String ext) {
    switch (ext.toLowerCase()) {
      case 'pdf':
        return Icons.picture_as_pdf_rounded;
      case 'doc':
      case 'docx':
      case 'txt':
      case 'md':
      case 'rtf':
        return Icons.description_rounded;
      case 'xls':
      case 'xlsx':
      case 'csv':
        return Icons.table_chart_rounded;
      case 'ppt':
      case 'pptx':
        return Icons.slideshow_rounded;
      case 'zip':
      case 'rar':
      case '7z':
      case 'tar':
      case 'gz':
        return Icons.folder_zip_rounded;
      case 'jpg':
      case 'jpeg':
      case 'png':
      case 'webp':
      case 'gif':
        return Icons.image_rounded;
      case 'mp4':
      case 'mov':
      case 'mkv':
      case 'avi':
        return Icons.movie_rounded;
      case 'mp3':
      case 'wav':
      case 'm4a':
      case 'flac':
        return Icons.audio_file_rounded;
      case 'apk':
        return Icons.android_rounded;
      default:
        return Icons.insert_drive_file_rounded;
    }
  }

  Future<void> _openPermissionSettings() async {
    _waitingPermissionReturn = true;
    await AndroidNativeBridge.instance.openAllFilesPermissionSettings();
  }

  Future<void> _openSystemPicker() async {
    Navigator.of(context).pop();
    await widget.onOpenSystemPicker();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final now = DateTime.now();
    final sources = _availableSources(_files);
    final visibleFiles = _selectedSource == 'all'
        ? _files
        : _files.where((f) => f.source == _selectedSource).toList();

    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.72,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
            child: Row(
              children: [
                Text(
                  '选择附件',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                IconButton(
                  tooltip: '刷新',
                  onPressed: () => unawaited(_refresh(startWatch: _hasPermission)),
                  icon: const Icon(Icons.refresh_rounded),
                ),
                TextButton.icon(
                  onPressed: _openSystemPicker,
                  icon: const Icon(Icons.folder_open_rounded, size: 18),
                  label: const Text('系统文件'),
                ),
              ],
            ),
          ),
          if (!_hasPermission)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Material(
                color: theme.colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(12),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '需要开启所有文件访问权限',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.onSecondaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '开启后可即时显示微信、钉钉等目录新下载的文档；仅读取公共下载目录，可随时关闭。',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSecondaryContainer,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          FilledButton.tonal(
                            onPressed: _openPermissionSettings,
                            child: const Text('开启权限'),
                          ),
                          const SizedBox(width: 8),
                          TextButton(
                            onPressed: _openSystemPicker,
                            child: const Text('使用系统文件'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (_hasPermission && sources.isNotEmpty)
            SizedBox(
              height: 42,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text('全部 (${_files.length})'),
                      selected: _selectedSource == 'all',
                      onSelected: (_) => setState(() => _selectedSource = 'all'),
                    ),
                  ),
                  for (final src in sources)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(src.label),
                        selected: _selectedSource == src.source,
                        onSelected: (_) => setState(() => _selectedSource = src.source),
                      ),
                    ),
                ],
              ),
            ),
          const Divider(height: 1),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : !_hasPermission
                    ? Center(
                        child: Text(
                          '授权后返回此页面将自动显示最新文件',
                          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                      )
                    : visibleFiles.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.inbox_outlined, size: 48, color: theme.colorScheme.outline),
                                  const SizedBox(height: 10),
                                  Text(
                                    '近 7 天未发现新下载文档',
                                    style: theme.textTheme.titleSmall,
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    '微信文档需点击保存到手机才会出现在 Download/WeiXin 中；也可以点右上角「系统文件」选择。',
                                    textAlign: TextAlign.center,
                                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : ListView.builder(
                            itemCount: visibleFiles.length,
                            itemBuilder: (context, index) {
                              final file = visibleFiles[index];
                              final selected = _selectedPaths.contains(file.path);
                              return ListTile(
                                selected: selected,
                                leading: Stack(
                                  alignment: Alignment.bottomRight,
                                  children: [
                                    Container(
                                      width: 40,
                                      height: 40,
                                      decoration: BoxDecoration(
                                        color: selected
                                            ? theme.colorScheme.primaryContainer
                                            : theme.colorScheme.surfaceContainerHighest,
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Icon(
                                        selected ? Icons.check_rounded : _iconForExtension(file.extension),
                                        color: selected ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                                title: Text(
                                  file.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                      decoration: BoxDecoration(
                                        color: theme.colorScheme.secondaryContainer,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        file.sourceLabel,
                                        style: theme.textTheme.labelSmall?.copyWith(
                                          color: theme.colorScheme.onSecondaryContainer,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      '${formatCompactFileSize(file.size)} · ${formatRelativeFileTime(file.modifiedMs, now)}',
                                      style: theme.textTheme.bodySmall?.copyWith(
                                        color: theme.colorScheme.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                                trailing: IconButton(
                                  tooltip: '直接发送',
                                  icon: Icon(Icons.send_rounded, color: theme.colorScheme.primary),
                                  onPressed: () => Navigator.of(context).pop([file.path]),
                                ),
                                onTap: () {
                                  setState(() {
                                    if (selected) {
                                      _selectedPaths.remove(file.path);
                                    } else {
                                      _selectedPaths.add(file.path);
                                    }
                                  });
                                },
                              );
                            },
                          ),
          ),
          if (_selectedPaths.isNotEmpty)
            Material(
              elevation: 4,
              color: theme.colorScheme.surfaceContainerLow,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  child: Row(
                    children: [
                      TextButton(
                        onPressed: () => setState(() => _selectedPaths.clear()),
                        child: const Text('取消选择'),
                      ),
                      const Spacer(),
                      FilledButton.icon(
                        onPressed: () => Navigator.of(context).pop(_selectedPaths.toList()),
                        icon: const Icon(Icons.send_rounded, size: 18),
                        label: Text('发送已选 (${_selectedPaths.length})'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
