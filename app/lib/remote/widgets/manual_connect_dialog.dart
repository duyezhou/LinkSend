import 'package:flutter/material.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/remote/remote_client.dart';
import 'package:localsend_app/remote/remote_provider.dart';
import 'package:localsend_app/remote/remote_wol.dart';
import 'package:localsend_app/remote/widgets/remote_session_page.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:refena_flutter/refena_flutter.dart';

class ManualConnectDialog extends StatefulWidget {
  const ManualConnectDialog({super.key});

  @override
  State<ManualConnectDialog> createState() => _ManualConnectDialogState();
}

class _ManualConnectDialogState extends State<ManualConnectDialog> with Refena {
  final _addrController = TextEditingController();
  final _pwdController = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _addrController.dispose();
    _pwdController.dispose();
    super.dispose();
  }

  Future<void> _probeAndConnect({required bool launchDesktopImmediately}) async {
    final raw = _addrController.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = '请输入目标设备的 IP 地址或主机名');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final endpoint = parseRemoteEndpoint(raw);
      final probed = await RemoteProtocolClient.probePeer(
        host: endpoint.host,
        port: endpoint.port,
      );
      await ref.notifier(chatProvider).registerProbedPeer(probed);
      if (!launchDesktopImmediately) {
        if (mounted) {
          Navigator.of(context).pop(probed.fingerprint);
        }
        return;
      }
      final pwd = _pwdController.text.trim();
      final session = await ref.notifier(remoteProvider).ensurePairedAndOpenSession(
            peerFingerprint: probed.fingerprint,
            overrideHost: probed.host,
            overrideRemotePort: probed.remotePort,
            fallbackPassword: pwd.isEmpty ? null : pwd,
            autoStartDesktop: true,
          );
      if (mounted) {
        Navigator.of(context).pop(probed.fingerprint);
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => RemoteSessionPage(initialSessionId: session.sessionId),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '连接失败：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('手动连接设备（局域网 / 跨网段 / VPN）'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _addrController,
              autofocus: true,
              enabled: !_busy,
              decoration: const InputDecoration(
                labelText: '目标地址（IPv4 / IPv6 / 主机名）',
                hintText: '如 192.168.1.20 或 [fd00::20]:53318',
                border: OutlineInputBorder(),
              ),
              onSubmitted: (_) => _probeAndConnect(launchDesktopImmediately: true),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _pwdController,
              enabled: !_busy,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: '访问密码（可选，留空则走首次同意配对）',
                hintText: '若对方设置了无人值守密码可直接填写',
                border: OutlineInputBorder(),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 13)),
            ],
            if (_busy) ...[
              const SizedBox(height: 14),
              const Row(
                children: [
                  SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                  SizedBox(width: 10),
                  Expanded(child: Text('正在探测并等待对方确认配对（若首次连接）...')),
                ],
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        OutlinedButton(
          onPressed: _busy ? null : () => _probeAndConnect(launchDesktopImmediately: false),
          child: const Text('仅添加至列表'),
        ),
        FilledButton.icon(
          onPressed: _busy ? null : () => _probeAndConnect(launchDesktopImmediately: true),
          icon: const Icon(Icons.desktop_windows_rounded),
          label: const Text('连接并远控'),
        ),
      ],
    );
  }
}

class PeerOrganizationDialog extends StatefulWidget {
  final String fingerprint;
  final String currentAlias;
  final ChatPeer? existingPeer;

  const PeerOrganizationDialog({
    required this.fingerprint,
    required this.currentAlias,
    this.existingPeer,
    super.key,
  });

  @override
  State<PeerOrganizationDialog> createState() => _PeerOrganizationDialogState();
}

class _PeerOrganizationDialogState extends State<PeerOrganizationDialog> with Refena {
  late bool _favorite;
  late TextEditingController _groupController;
  late TextEditingController _macController;
  String? _macError;

  @override
  void initState() {
    super.initState();
    _favorite = widget.existingPeer?.favorite ?? false;
    _groupController = TextEditingController(text: widget.existingPeer?.groupName ?? '');
    _macController = TextEditingController(text: widget.existingPeer?.macAddress ?? '');
  }

  @override
  void dispose() {
    _groupController.dispose();
    _macController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final rawMac = _macController.text.trim();
    String? normalizedMac;
    if (rawMac.isNotEmpty) {
      normalizedMac = WakeOnLanService.normalizeMac(rawMac);
      if (normalizedMac == null) {
        setState(() => _macError = 'MAC 地址格式应为 AA:BB:CC:DD:EE:FF');
        return;
      }
    }
    final group = _groupController.text.trim();
    await ref.notifier(chatProvider).updatePeerOrganization(
          fingerprint: widget.fingerprint,
          alias: widget.currentAlias,
          favorite: _favorite,
          groupName: group.isEmpty ? null : group,
          clearGroupName: group.isEmpty,
          macAddress: normalizedMac,
        );
    if (mounted) {
      Navigator.of(context).pop();
      context.showSnackBar('已保存设备收藏、分组与唤醒配置');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('设备管理 · ${widget.currentAlias}'),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('加入常用收藏'),
              value: _favorite,
              onChanged: (v) => setState(() => _favorite = v),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _groupController,
              decoration: const InputDecoration(
                labelText: '设备分组（如：办公室、家庭实验室）',
                hintText: '留空表示不分组',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _macController,
              decoration: InputDecoration(
                labelText: '网卡 MAC 地址（用于网络唤醒 WoL）',
                hintText: 'AA:BB:CC:DD:EE:FF',
                errorText: _macError,
                border: const OutlineInputBorder(),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}
