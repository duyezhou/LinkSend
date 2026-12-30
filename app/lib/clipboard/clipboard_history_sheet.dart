import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/clipboard/clipboard_history_store.dart';
import 'package:localsend_app/clipboard/clipboard_sync_provider.dart';
import 'package:localsend_app/ui/linksend_motion.dart';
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
    showDragHandle: false,
    backgroundColor: Colors.transparent,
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
    final glass = LinkSendGlassColors.of(context);
    final clipState = context.ref.watch(clipboardSyncProvider);
    final clipNotifier = context.ref.notifier(clipboardSyncProvider);
    final entries = clipState.history;

    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.68,
      child: LinkSendGlassSurface(
        enableBlur: true,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(color: glass.specularHighlight.withValues(alpha: 0.25), width: 1),
          left: BorderSide(color: glass.borderColor, width: 1),
          right: BorderSide(color: glass.borderColor, width: 1),
        ),
        child: Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 6),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: glass.accent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: glass.accent.withValues(alpha: 0.3)),
                    ),
                    child: Icon(Icons.lock_outline_rounded, size: 17, color: glass.accent),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    '加密剪贴板历史',
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                  if (entries.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: glass.accent.withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: NumberFlowText(
                        '${entries.length}',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: glass.accent),
                      ),
                    ),
                  ],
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
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '本地加密保存最近 ${ClipboardHistoryStore.maxEntries} 条记录，一次性验证码与密码绝不进入历史。',
                  style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                ),
              ),
            ),
            Divider(height: 1, color: glass.borderColor),
            Expanded(
              child: entries.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 56,
                              height: 56,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: glass.accent.withValues(alpha: 0.12),
                                border: Border.all(color: glass.accent.withValues(alpha: 0.25)),
                              ),
                              child: Icon(Icons.history_rounded, size: 28, color: glass.accent),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              clipState.historyEnabled ? '暂无加密剪贴板记录' : '尚未开启加密剪贴板历史',
                              style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600),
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
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      itemCount: entries.length,
                      itemBuilder: (context, index) {
                        final ClipboardHistoryEntry entry = entries[index];
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: TactilePress(
                            scale: 0.985,
                            child: LinkSendGlassSurface(
                              enableBlur: false,
                              borderRadius: BorderRadius.circular(14),
                              showSpecularSheen: false,
                              child: Material(
                                color: Colors.transparent,
                                child: InkWell(
                                  borderRadius: BorderRadius.circular(14),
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
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                                    child: Row(
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment: CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                entry.text,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: theme.textTheme.bodyMedium,
                                              ),
                                              const SizedBox(height: 6),
                                              Wrap(
                                                spacing: 6,
                                                crossAxisAlignment: WrapCrossAlignment.center,
                                                children: [
                                                  Container(
                                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                                    decoration: BoxDecoration(
                                                      color: (entry.isRemote ? glass.accentSecondary : glass.accent)
                                                          .withValues(alpha: 0.14),
                                                      borderRadius: BorderRadius.circular(6),
                                                    ),
                                                    child: Text(
                                                      entry.isRemote ? '来自 ${entry.sourceAlias}' : '本机复制',
                                                      style: theme.textTheme.labelSmall?.copyWith(
                                                        color: entry.isRemote ? glass.accentSecondary : glass.accent,
                                                        fontWeight: FontWeight.w600,
                                                      ),
                                                    ),
                                                  ),
                                                  Text(
                                                    _formatTime(entry.createdAt),
                                                    style: theme.textTheme.bodySmall?.copyWith(
                                                      color: theme.colorScheme.onSurfaceVariant,
                                                      fontSize: 11.5,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        MorphCopyButton(
                                          tooltip: '复制',
                                          size: 18,
                                          padding: const EdgeInsets.all(6),
                                          onCopy: () async {
                                            await Clipboard.setData(ClipboardData(text: entry.text));
                                            if (context.mounted) {
                                              context.showSnackBar('已复制到剪贴板');
                                            }
                                          },
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
