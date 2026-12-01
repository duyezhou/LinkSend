import 'package:flutter/material.dart';
import 'package:localsend_app/chat/chat_models.dart';

/// Unified one-time confirmation dialog for bidirectional pairing (Chat/File Transfer + Remote Control).
class ChatTrustDialog extends StatelessWidget {
  final PendingChatTrustRequest request;

  const ChatTrustDialog({
    required this.request,
    super.key,
  });

  static Future<bool?> show(BuildContext context, PendingChatTrustRequest request) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => ChatTrustDialog(request: request),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shortFp = request.senderFingerprint.length > 16
        ? '${request.senderFingerprint.substring(0, 8)}…${request.senderFingerprint.substring(request.senderFingerprint.length - 8)}'
        : request.senderFingerprint;

    return AlertDialog(
      icon: Icon(Icons.phonelink_setup_rounded, size: 36, color: theme.colorScheme.primary),
      title: const Text('首次配对确认（传送与远程）'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '设备「${request.senderAlias}」请求与本机建立配对：',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (request.senderDeviceModel != null && request.senderDeviceModel!.isNotEmpty)
                    Text('设备型号：${request.senderDeviceModel}', style: theme.textTheme.bodySmall),
                  Text('来源地址：${request.senderIp}', style: theme.textTheme.bodySmall),
                  Text('安全指纹：$shortFp', style: theme.textTheme.bodySmall),
                  const SizedBox(height: 6),
                  Text(
                    request.previewSummary,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '点击「同意并配对」后，两台设备将完成双向绑定：后续互发消息、文件传输以及发起远程控制/远程工具均直接连通，无需再次确认（可在聊天栏随时取消配对）。',
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () {
            Navigator.of(context).pop(false);
            request.onDecline();
          },
          child: const Text('拒绝'),
        ),
        FilledButton.icon(
          onPressed: () async {
            Navigator.of(context).pop(true);
            await request.onAcceptAndTrust();
          },
          icon: const Icon(Icons.verified_user_rounded),
          label: const Text('同意并配对'),
        ),
      ],
    );
  }
}
