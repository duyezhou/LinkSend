import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart' show openFiles;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/provider/local_ip_provider.dart';
import 'package:localsend_app/provider/settings_provider.dart';
import 'package:localsend_app/quick_share/quick_share_server.dart';
import 'package:localsend_app/util/native/directories.dart';
import 'package:localsend_app/util/native/open_file.dart';
import 'package:localsend_app/util/native/open_folder.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_isolates/model/file_type.dart';
import 'package:path/path.dart' as p;
import 'package:pretty_qr_code/pretty_qr_code.dart';
import 'package:refena_flutter/refena_flutter.dart';

class QuickShareDialog extends StatefulWidget {
  final QuickShareMode initialMode;
  final List<String> initialPaths;

  const QuickShareDialog({
    this.initialMode = QuickShareMode.download,
    this.initialPaths = const [],
    super.key,
  });

  static Future<void> open(
    BuildContext context, {
    QuickShareMode initialMode = QuickShareMode.download,
    List<String> initialPaths = const [],
  }) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => QuickShareDialog(
        initialMode: initialMode,
        initialPaths: initialPaths,
      ),
    );
  }

  @override
  State<QuickShareDialog> createState() => _QuickShareDialogState();
}

class _QuickShareDialogState extends State<QuickShareDialog> with Refena {
  static const _sessionTtl = Duration(minutes: 15);

  final QuickShareServer _server = QuickShareServer();
  late QuickShareMode _mode;
  final List<File> _sharedFiles = [];
  final List<File> _uploadedFiles = [];

  List<String> _availableIps = [];
  String? _selectedIp;
  String? _uploadDirPath;
  String? _error;
  bool _starting = false;
  DateTime? _expiresAt;
  Timer? _countdownTimer;

  @override
  void initState() {
    super.initState();
    _mode = widget.initialMode;
    ensureRef((ref) async {
      await _initFilesFromPaths(widget.initialPaths);
      await _refreshIpsAndStart(ref);
    });
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    unawaited(_server.stop(notify: false));
    super.dispose();
  }

  Future<void> _initFilesFromPaths(List<String> paths) async {
    final resolved = <File>[];
    for (final raw in paths) {
      final f = File(raw);
      if (await f.exists()) {
        resolved.add(f);
      } else {
        final d = Directory(raw);
        if (await d.exists()) {
          await for (final entity in d.list(recursive: true, followLinks: false)) {
            if (entity is File) {
              resolved.add(entity);
            }
          }
        }
      }
    }
    if (mounted) {
      setState(() {
        _sharedFiles
          ..clear()
          ..addAll(resolved);
      });
    }
  }

  Future<void> _refreshIpsAndStart(Ref ref) async {
    final ips = filterQuickShareIps(ref.read(localIpProvider).localIps);
    final configuredDest = ref.read(settingsProvider).destination;
    final uploadPath = configuredDest ?? await getDefaultDestinationDirectory();
    if (!mounted) return;
    setState(() {
      _availableIps = ips;
      _selectedIp = (ips.contains(_selectedIp)) ? _selectedIp : (ips.isNotEmpty ? ips.first : null);
      _uploadDirPath = uploadPath;
    });
    await _restartServer();
  }

  Future<void> _restartServer() async {
    if (_starting) return;
    setState(() {
      _starting = true;
      _error = null;
    });

    try {
      final uploadDir = _uploadDirPath != null ? Directory(_uploadDirPath!) : null;
      await _server.start(
        mode: _mode,
        sharedFiles: _sharedFiles,
        uploadDir: uploadDir,
        ttl: _sessionTtl,
        onUploaded: (savedFile) {
          if (!mounted) return;
          setState(() {
            _uploadedFiles.insert(0, savedFile);
          });
        },
        onClosed: () {
          if (!mounted) return;
          setState(() {
            _expiresAt = null;
          });
        },
      );
      _expiresAt = DateTime.now().add(_sessionTtl);
      _countdownTimer?.cancel();
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() {});
      });
    } catch (e) {
      if (mounted) {
        setState(() => _error = '无法启动临时快传服务：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _starting = false);
      }
    }
  }

  Future<void> _pickFiles() async {
    final picked = await openFiles();
    if (picked.isEmpty) return;
    final added = <File>[];
    final existingPaths = _sharedFiles.map((e) => e.path.toLowerCase()).toSet();
    for (final x in picked) {
      if (x.path.isEmpty) continue;
      if (existingPaths.add(x.path.toLowerCase())) {
        added.add(File(x.path));
      }
    }
    if (added.isEmpty) return;
    setState(() {
      _sharedFiles.addAll(added);
    });
    await _restartServer();
  }

  String _formatRemaining() {
    final exp = _expiresAt;
    if (exp == null || !_server.isRunning) return '已关闭';
    final diff = exp.difference(DateTime.now());
    if (diff.isNegative) return '已过期';
    final mins = diff.inMinutes.toString().padLeft(2, '0');
    final secs = (diff.inSeconds % 60).toString().padLeft(2, '0');
    return '$mins:$secs 后自动销毁';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final url = (_server.isRunning && _selectedIp != null) ? _server.buildUrl(_selectedIp!) : null;

    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.qr_code_2_rounded, size: 22),
          const SizedBox(width: 8),
          const Expanded(child: Text('局域网临时扫码快传')),
          Text(
            _formatRemaining(),
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary),
          ),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SegmentedButton<QuickShareMode>(
                segments: const [
                  ButtonSegment(
                    value: QuickShareMode.download,
                    icon: Icon(Icons.file_upload_outlined, size: 18),
                    label: Text('扫码下载文件'),
                  ),
                  ButtonSegment(
                    value: QuickShareMode.upload,
                    icon: Icon(Icons.file_download_outlined, size: 18),
                    label: Text('扫码传给我'),
                  ),
                ],
                selected: {_mode},
                onSelectionChanged: (sel) async {
                  final next = sel.first;
                  if (next == _mode) return;
                  setState(() => _mode = next);
                  await _restartServer();
                },
              ),
              const SizedBox(height: 14),
              if (_availableIps.isNotEmpty)
                Row(
                  children: [
                    Text('局域网网卡：', style: theme.textTheme.bodySmall),
                    const SizedBox(width: 8),
                    Expanded(
                      child: DropdownButton<String>(
                        isExpanded: true,
                        isDense: true,
                        value: _selectedIp,
                        items: _availableIps
                            .map((ip) => DropdownMenuItem(value: ip, child: Text(ip)))
                            .toList(),
                        onChanged: (v) {
                          if (v != null) {
                            setState(() => _selectedIp = v);
                          }
                        },
                      ),
                    ),
                  ],
                )
              else
                Text(
                  '未检测到可用局域网 IPv4 地址，请检查 Wi-Fi 或以太网连接。',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.error),
                ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
              ],
              const SizedBox(height: 12),
              if (url != null)
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: theme.colorScheme.outlineVariant),
                    ),
                    child: SizedBox(
                      width: 192,
                      height: 192,
                      child: PrettyQrView.data(
                        errorCorrectLevel: QrErrorCorrectLevel.Q,
                        data: url,
                        decoration: const PrettyQrDecoration(
                          shape: PrettyQrSmoothSymbol(
                            roundFactor: 0,
                            color: Colors.black,
                          ),
                        ),
                      ),
                    ),
                  ),
                )
              else if (_starting)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 32),
                  child: Center(child: CircularProgressIndicator()),
                ),
              if (url != null) ...[
                const SizedBox(height: 10),
                InkWell(
                  borderRadius: BorderRadius.circular(8),
                  onTap: () async {
                    await Clipboard.setData(ClipboardData(text: url));
                    if (context.mounted) {
                      context.showSnackBar('已复制临时快传链接');
                    }
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            url,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Icon(Icons.copy_rounded, size: 16),
                      ],
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              if (_mode == QuickShareMode.download) ...[
                Row(
                  children: [
                    Text('待分享文件 (${_sharedFiles.length})', style: theme.textTheme.titleSmall),
                    const Spacer(),
                    TextButton.icon(
                      onPressed: _pickFiles,
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('添加文件'),
                    ),
                  ],
                ),
                if (_sharedFiles.isEmpty)
                  Text(
                    '点击「添加文件」选择要分享的原图或文件，对方微信/Safari 扫码即可下载。',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 140),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: _sharedFiles.length,
                      itemBuilder: (ctx, i) {
                        final f = _sharedFiles[i];
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.insert_drive_file_outlined, size: 18),
                          title: Text(p.basename(f.path), maxLines: 1, overflow: TextOverflow.ellipsis),
                          trailing: IconButton(
                            icon: const Icon(Icons.close, size: 16),
                            onPressed: () async {
                              setState(() => _sharedFiles.removeAt(i));
                              await _restartServer();
                            },
                          ),
                        );
                      },
                    ),
                  ),
              ] else ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '已收到文件 (${_uploadedFiles.length})',
                        style: theme.textTheme.titleSmall,
                      ),
                    ),
                    if (_uploadDirPath != null)
                      TextButton.icon(
                        onPressed: () => openFolder(folderPath: _uploadDirPath!),
                        icon: const Icon(Icons.folder_open_outlined, size: 16),
                        label: const Text('打开目录'),
                      ),
                  ],
                ),
                if (_uploadedFiles.isEmpty)
                  Text(
                    '对方浏览器扫码选择文件后，将直接保存至：${_uploadDirPath ?? '下载目录'}',
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 140),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: _uploadedFiles.length,
                      itemBuilder: (ctx, i) {
                        final f = _uploadedFiles[i];
                        return ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.check_circle_outline, size: 18, color: Colors.green),
                          title: Text(p.basename(f.path), maxLines: 1, overflow: TextOverflow.ellipsis),
                          onTap: () => openFile(ctx, FileType.other, f.path),
                        );
                      },
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () async {
            await _server.stop(notify: false);
            if (context.mounted) {
              Navigator.of(context).pop();
            }
          },
          child: const Text('关闭并销毁链接'),
        ),
      ],
    );
  }
}
