import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/clipboard/clipboard_history_store.dart';
import 'package:localsend_app/clipboard/clipboard_sync_provider.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:refena_flutter/refena_flutter.dart';

Future<String?> showClipboardHistorySheet({
  required BuildContext context,
  bool insertMode = false,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _ClipboardHistorySheet(insertMode: insertMode),
  );
}

class _ClipboardHistorySheet extends StatelessWidget {
  final bool insertMode;

  const _ClipboardHistorySheet({
    required this.insertMode,
  });

  String _formatTime(DateTime time) {
    final diff = DateTime.now().difference(time.toLocal());
    if (diff.inSeconds < 60) return '刚刚';
    if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
    if (diff.inHours < 24) return '${diff.inHours} 小时前';
    final local = time.toLocal();
    return '${local.month.toString().padLeft(2, '0')}-${local.day.toString().padLeft(2, '0')} '
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final clipState = context.ref.watch(clipboardSyncProvider);
    final clipNotifier = context.ref.notifier(clipboardSyncProvider);
    final entries = clipState.history;

    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.65,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 12, 8),
            child: Row(
              children: [
                Text(
                  '加密剪贴板历史',
                  style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                if (entries.isNotEmpty)
                  TextButton.icon(
                    onPressed: () async {
                      await clipNotifier.clearHistory();
                      if (context.mounted) {
                        context.showSnackBar('已清空加密剪贴板历史');
                      }
                    },
                    icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                    label: const Text('清空'),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '本地加密保存最近 ${ClipboardHistoryStore.maxEntries} 条记录，一次性验证码与密码绝不进入历史。',
                style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
              ),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: entries.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.history_rounded, size: 48, color: theme.colorScheme.outline),
                          const SizedBox(height: 10),
                          Text(
                            clipState.historyEnabled ? '暂无加密剪贴板记录' : '尚未开启加密剪贴板历史',
                            style: theme.textTheme.titleSmall,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            clipState.historyEnabled
                                ? '复制普通文本或链接后将自动加密保存于此。'
                                : '可在「设置 → 剪贴板同步与历史」中开启。',
                            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: entries.length,
                    separatorBuilder: (_, _) => const Divider(height: 1, indent: 16, endIndent: 16),
                    itemBuilder: (context, index) {
                      final ClipboardHistoryEntry entry = entries[index];
                      return ListTile(
                        title: Text(
                          entry.text,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${entry.isRemote ? '来自 ${entry.sourceAlias}' : '本机复制'} · ${_formatTime(entry.createdAt)}',
                          style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                        ),
                        trailing: IconButton(
                          tooltip: '复制',
                          icon: const Icon(Icons.copy_rounded, size: 18),
                          onPressed: () async {
                            await Clipboard.setData(ClipboardData(text: entry.text));
                            if (context.mounted) {
                              context.showSnackBar('已复制到剪贴板');
                              if (!insertMode) {
                                Navigator.of(context).pop();
                              }
                            }
                          },
                        ),
                        onTap: () async {
                          if (insertMode) {
                            Navigator.of(context).pop(entry.text);
                          } else {
                            await Clipboard.setData(ClipboardData(text: entry.text));
                            if (context.mounted) {
                              context.showSnackBar('已复制到剪贴板');
                              Navigator.of(context).pop();
                            }
                          }
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
