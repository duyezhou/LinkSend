import 'dart:io';

import 'package:flutter/material.dart';
import 'package:localsend_app/provider/update_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';

class UpdateDialog extends StatelessWidget {
  const UpdateDialog({super.key});

  static bool _isOpen = false;

  static Future<void> open(BuildContext context) async {
    if (_isOpen || !context.mounted) return;
    _isOpen = true;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (_) => const UpdateDialog(),
      );
    } finally {
      _isOpen = false;
    }
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 MB';
    final mb = bytes / (1024 * 1024);
    return '${mb.toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final updateState = context.ref.watch(appUpdateProvider);
    final notifier = context.ref.notifier(appUpdateProvider);
    final release = updateState.release;
    final theme = Theme.of(context);

    if (release == null) {
      return AlertDialog(
        title: const Text('软件更新'),
        content: Text(
          updateState.errorMessage ?? '当前已是最新版本。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      );
    }

    final isReady = updateState.status == AppUpdateStatus.readyToInstall;
    final isDownloading = updateState.status == AppUpdateStatus.downloading;
    final isInstalling = updateState.status == AppUpdateStatus.installing;
    final hasAsset = updateState.selectedAsset != null;
    final progress = updateState.downloadProgress;

    return AlertDialog(
      title: Row(
        children: [
          Icon(
            isReady ? Icons.system_update_alt_rounded : Icons.new_releases_outlined,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              isReady ? '新版本 v${release.version} 已就绪' : '发现新版本 v${release.version}',
            ),
          ),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 380),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (updateState.currentVersion != null)
                Text(
                  '当前版本 v${updateState.currentVersion}  →  最新版本 v${release.version}',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              if (updateState.selectedAsset != null) ...[
                const SizedBox(height: 4),
                Text(
                  '安装包：${updateState.selectedAsset!.name}（${_formatBytes(updateState.selectedAsset!.size)}）',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (release.body.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: SelectableText(
                    release.body,
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.45),
                  ),
                ),
              ],
              if (isDownloading) ...[
                const SizedBox(height: 16),
                LinearProgressIndicator(value: progress),
                const SizedBox(height: 6),
                Text(
                  progress != null
                      ? '正在下载：${(progress * 100).toStringAsFixed(0)}%（${_formatBytes(updateState.downloadedBytes)} / ${_formatBytes(updateState.totalBytes)}）'
                      : '正在下载：${_formatBytes(updateState.downloadedBytes)}',
                  style: theme.textTheme.bodySmall,
                ),
              ],
              if (isInstalling) ...[
                const SizedBox(height: 16),
                const LinearProgressIndicator(),
                const SizedBox(height: 6),
                Text(
                  Platform.isWindows ? '正在启动安装程序并准备重启...' : '正在调起系统安装程序...',
                  style: theme.textTheme.bodySmall,
                ),
              ],
              if (updateState.errorMessage != null) ...[
                const SizedBox(height: 12),
                Text(
                  updateState.errorMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (!isDownloading && !isInstalling)
          TextButton(
            onPressed: () => notifier.openReleasePage(release.htmlUrl),
            child: const Text('发布页'),
          ),
        if (!isDownloading && !isInstalling && !isReady)
          TextButton(
            onPressed: () async {
              await notifier.skipRelease(release.version);
              if (context.mounted) {
                Navigator.of(context).pop();
              }
            },
            child: const Text('忽略此版本'),
          ),
        if (isDownloading)
          TextButton(
            onPressed: notifier.cancelDownload,
            child: const Text('取消下载'),
          )
        else if (!isInstalling)
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('稍后'),
          ),
        if (isReady)
          FilledButton.icon(
            onPressed: () async {
              await notifier.installDownloadedUpdate();
            },
            icon: const Icon(Icons.install_desktop_rounded, size: 18),
            label: Text(Platform.isWindows ? '立即安装并重启' : '立即安装'),
          )
        else if (!isDownloading && !isInstalling)
          FilledButton.icon(
            onPressed: () async {
              if (!hasAsset) {
                await notifier.openReleasePage(release.htmlUrl);
                return;
              }
              final path = await notifier.downloadUpdate();
              if (path != null && context.mounted && Platform.isAndroid) {
                await notifier.installDownloadedUpdate();
              }
            },
            icon: const Icon(Icons.download_rounded, size: 18),
            label: Text(hasAsset ? '立即下载更新' : '前往下载'),
          ),
      ],
    );
  }
}
