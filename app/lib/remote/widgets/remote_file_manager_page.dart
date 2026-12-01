import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:localsend_app/remote/remote_client.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class RemoteFileManagerPage extends StatefulWidget {
  final RemoteClientSession session;

  const RemoteFileManagerPage({
    required this.session,
    super.key,
  });

  @override
  State<RemoteFileManagerPage> createState() => _RemoteFileManagerPageState();
}

class _RemoteFileManagerPageState extends State<RemoteFileManagerPage> {
  List<RemoteFileEntry> _roots = const [];
  List<RemoteFileEntry> _entries = const [];
  String? _currentPath;
  bool _showHidden = false;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadRoots());
  }

  Future<void> _loadRoots() async {
    setState(() {
      _loading = true;
      _error = null;
      _currentPath = null;
    });
    try {
      final roots = await widget.session.listRoots();
      if (mounted) {
        setState(() {
          _roots = roots;
          _entries = roots;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _openDirectory(String dirPath) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.session.listDirectory(dirPath, showHidden: _showHidden);
      if (mounted) {
        setState(() {
          _currentPath = dirPath;
          _entries = list;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  void _navigateUp() {
    final cur = _currentPath;
    if (cur == null) {
      return;
    }
    final parent = p.dirname(cur);
    if (parent == cur || parent.isEmpty) {
      unawaited(_loadRoots());
    } else {
      unawaited(_openDirectory(parent));
    }
  }

  Future<void> _uploadFiles() async {
    final cur = _currentPath;
    if (cur == null) {
      context.showSnackBar('请先进入一个远程目标文件夹后再上传');
      return;
    }
    final files = await openFiles();
    if (files.isEmpty) {
      return;
    }
    setState(() => _loading = true);
    try {
      for (final xFile in files) {
        await widget.session.uploadFileToRemote(
          localFilePath: xFile.path,
          remoteDirPath: cur,
          fileName: xFile.name,
        );
      }
      if (mounted) {
        context.showSnackBar('成功上传 ${files.length} 个文件至远端目录');
      }
      await _openDirectory(cur);
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        context.showSnackBar('上传失败：$e');
      }
    }
  }

  Future<void> _downloadEntry(RemoteFileEntry entry) async {
    try {
      final baseDir = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
      final savePath = p.join(baseDir.path, entry.name);
      if (mounted) {
        context.showSnackBar('正在下载「${entry.name}」...');
      }
      await widget.session.downloadRemoteFile(
        remotePath: entry.path,
        localSavePath: savePath,
      );
      if (mounted) {
        context.showSnackBar('已下载至：$savePath');
      }
    } catch (e) {
      if (mounted) {
        context.showSnackBar('下载失败：$e');
      }
    }
  }

  Future<void> _promptCreateFolder() async {
    final cur = _currentPath;
    if (cur == null) {
      return;
    }
    final ctrl = TextEditingController();
    final folderName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('新建远程文件夹'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(hintText: '输入文件夹名称'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('创建')),
        ],
      ),
    );
    if (folderName != null && folderName.isNotEmpty) {
      final sep = cur.contains('\\') ? '\\' : '/';
      final full = cur.endsWith(sep) ? '$cur$folderName' : '$cur$sep$folderName';
      await widget.session.createRemoteDirectory(full);
      await _openDirectory(cur);
    }
  }

  Future<void> _promptRename(RemoteFileEntry entry) async {
    final ctrl = TextEditingController(text: entry.name);
    final nextName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('重命名'),
        content: TextField(controller: ctrl, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('保存')),
        ],
      ),
    );
    if (nextName != null && nextName.isNotEmpty && nextName != entry.name && _currentPath != null) {
      await widget.session.renameRemoteEntry(entry.path, nextName);
      await _openDirectory(_currentPath!);
    }
  }

  Future<void> _confirmDelete(RemoteFileEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认删除'),
        content: Text('确定要删除远程设备上的「${entry.name}」吗？此操作不可撤销。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed == true && _currentPath != null) {
      await widget.session.deleteRemoteEntry(entry.path);
      await _openDirectory(_currentPath!);
    }
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fmt = DateFormat('yyyy-MM-dd HH:mm');
    return Scaffold(
      appBar: AppBar(
        title: Text('${widget.session.peerAlias} · 远程文件管理'),
        actions: [
          IconButton(
            tooltip: _showHidden ? '隐藏点文件' : '显示隐藏文件',
            icon: Icon(_showHidden ? Icons.visibility : Icons.visibility_off_outlined),
            onPressed: () {
              setState(() => _showHidden = !_showHidden);
              if (_currentPath != null) {
                unawaited(_openDirectory(_currentPath!));
              }
            },
          ),
          if (_currentPath != null) ...[
            IconButton(
              tooltip: '新建文件夹',
              icon: const Icon(Icons.create_new_folder_outlined),
              onPressed: _promptCreateFolder,
            ),
            IconButton(
              tooltip: '上传文件到此目录',
              icon: const Icon(Icons.upload_file_rounded),
              onPressed: _uploadFiles,
            ),
          ],
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh_rounded),
            onPressed: () => _currentPath == null ? _loadRoots() : _openDirectory(_currentPath!),
          ),
        ],
      ),
      body: Column(
        children: [
          Material(
            color: theme.colorScheme.surfaceContainerLow,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.home_outlined),
                    tooltip: '驱动器与常用目录',
                    onPressed: _loadRoots,
                  ),
                  if (_currentPath != null)
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.arrow_upward_rounded),
                      tooltip: '上一级目录',
                      onPressed: _navigateUp,
                    ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SelectableText(
                      _currentPath ?? '远端磁盘与常用目录',
                      style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_roots.isNotEmpty && _currentPath != null)
            SizedBox(
              height: 44,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                children: _roots
                    .map(
                      (r) => Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ActionChip(
                          label: Text(r.name),
                          onPressed: () => _openDirectory(r.path),
                        ),
                      ),
                    )
                    .toList(),
              ),
            ),
          const Divider(height: 1),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                    ? Center(child: Text(_error!, style: TextStyle(color: theme.colorScheme.error)))
                    : _entries.isEmpty
                        ? const Center(child: Text('当前目录为空'))
                        : ListView.separated(
                            itemCount: _entries.length,
                            separatorBuilder: (_, _) => const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final item = _entries[index];
                              return ListTile(
                                leading: Icon(
                                  item.isDrive
                                      ? Icons.storage_rounded
                                      : (item.isDirectory ? Icons.folder_rounded : Icons.insert_drive_file_outlined),
                                  color: item.isDirectory ? Colors.amber.shade700 : theme.colorScheme.primary,
                                ),
                                title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                                subtitle: item.isDrive
                                    ? Text(item.path)
                                    : Text(
                                        '${item.isDirectory ? '文件夹' : _formatSize(item.size)}'
                                        '${item.modifiedAt != null ? ' · ${fmt.format(item.modifiedAt!)}' : ''}',
                                      ),
                                onTap: item.isDirectory ? () => _openDirectory(item.path) : () => _downloadEntry(item),
                                trailing: item.isDrive
                                    ? const Icon(Icons.chevron_right)
                                    : PopupMenuButton<String>(
                                        onSelected: (action) {
                                          switch (action) {
                                            case 'download':
                                              unawaited(_downloadEntry(item));
                                            case 'rename':
                                              unawaited(_promptRename(item));
                                            case 'delete':
                                              unawaited(_confirmDelete(item));
                                          }
                                        },
                                        itemBuilder: (_) => [
                                          if (!item.isDirectory)
                                            const PopupMenuItem(value: 'download', child: Text('下载到本机')),
                                          const PopupMenuItem(value: 'rename', child: Text('重命名')),
                                          const PopupMenuItem(value: 'delete', child: Text('删除')),
                                        ],
                                      ),
                              );
                            },
                          ),
          ),
        ],
      ),
    );
  }
}
