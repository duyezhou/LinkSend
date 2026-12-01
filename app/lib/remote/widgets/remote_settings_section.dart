import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/config/theme.dart';
import 'package:localsend_app/remote/remote_cidr.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:localsend_app/remote/remote_native_bridge.dart';
import 'package:localsend_app/remote/remote_provider.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:refena_flutter/refena_flutter.dart';

class RemoteSettingsSection extends StatefulWidget {
  const RemoteSettingsSection({super.key});

  @override
  State<RemoteSettingsSection> createState() => _RemoteSettingsSectionState();
}

class _RemoteSettingsSectionState extends State<RemoteSettingsSection> with Refena, WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ensureRef((ref) => ref.notifier(remoteProvider).refreshCapabilities());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.notifier(remoteProvider).refreshCapabilities());
    }
  }

  Future<void> _editPort(RemoteHostSettings current) async {
    final ctrl = TextEditingController(text: current.remotePort.toString());
    final nextPort = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('远程服务监听端口'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'TCP 端口（默认 53318）',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () {
              final p = int.tryParse(ctrl.text.trim());
              if (p != null && p >= 1024 && p <= 65535) {
                Navigator.pop(ctx, p);
              }
            },
            child: const Text('保存并重启监听'),
          ),
        ],
      ),
    );
    if (nextPort != null && nextPort != current.remotePort) {
      await ref.notifier(remoteProvider).updateHostSettings(
            current.copyWith(remotePort: nextPort),
            restartServer: true,
          );
    }
  }

  Future<void> _editCidrs(RemoteHostSettings current) async {
    final ctrl = TextEditingController(text: current.allowedCidrs);
    String? err;
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: const Text('CIDR 来源网络白名单'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: ctrl,
                  maxLines: 4,
                  decoration: InputDecoration(
                    labelText: '允许接入的网段（逗号或换行分隔）',
                    hintText: '留空使用默认私网与 VPN 范围（192.168.0.0/16, 10.0.0.0/8, 100.64.0.0/10 等）',
                    errorText: err,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => ctrl.clear(),
                  child: const Text('清空以恢复局域网/Tailscale/VPN 默认安全范围'),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(
              onPressed: () async {
                final v = RemoteCidrAllowlist.validateConfig(ctrl.text);
                if (v != null) {
                  setModalState(() => err = v);
                  return;
                }
                await ref.notifier(remoteProvider).updateHostSettings(
                      current.copyWith(allowedCidrs: ctrl.text.trim()),
                    );
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('保存'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editPassword(RemoteHostSettings current) async {
    final ctrl = TextEditingController();
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('备用访问密码（Web 接入与免配对直连）'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '聊天框首次同意配对的设备无需此密码；此密码用于开启 HTTPS 浏览器远控接入或手动输入密码直连。',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '设置新访问密码（至少 6 位）',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          if (current.hasPassword)
            TextButton(
              onPressed: () => Navigator.pop(ctx, '__CLEAR__'),
              child: Text('清除密码', style: TextStyle(color: Theme.of(ctx).colorScheme.error)),
            ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(
            onPressed: () {
              if (ctrl.text.trim().length >= 6) {
                Navigator.pop(ctx, ctrl.text.trim());
              }
            },
            child: const Text('保存密码'),
          ),
        ],
      ),
    );
    if (action == '__CLEAR__') {
      await ref.notifier(remoteProvider).updateHostSettings(
            current.copyWith(clearPassword: true, webAccessEnabled: false),
          );
      if (mounted) context.showSnackBar('已清除备用访问密码');
    } else if (action != null && action.length >= 6) {
      final hashed = RemoteHostSettings.hashPassword(action);
      await ref.notifier(remoteProvider).updateHostSettings(
            current.copyWith(passwordHash: hashed.hash, passwordSalt: hashed.salt),
          );
      if (mounted) context.showSnackBar('访问密码已加密保存');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final remoteState = context.watch(remoteProvider);
    final settings = remoteState.settings;
    final caps = remoteState.capabilities;
    final port = remoteState.listeningPort ?? settings.remotePort;
    final primaryIp = remoteState.localIps.isNotEmpty ? remoteState.localIps.first : '127.0.0.1';
    final connectAddr = '$primaryIp:$port';
    final webUrl = 'https://$primaryIp:$port/web';

    return Padding(
      padding: const EdgeInsets.only(bottom: 15),
      child: Card(
        color: theme.cardColorWithElevation,
        child: Padding(
          padding: const EdgeInsets.only(left: 15, right: 15, top: 15, bottom: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('远程控制与本机接入', style: theme.textTheme.titleMedium),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: remoteState.serverRunning
                          ? Colors.green.withValues(alpha: 0.16)
                          : theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      remoteState.serverRunning ? 'TLS 监听就绪 ($port)' : '未监听',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: remoteState.serverRunning ? Colors.green.shade700 : theme.colorScheme.onErrorContainer,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('本机直连地址'),
                subtitle: Text(connectAddr),
                trailing: IconButton(
                  tooltip: '复制直连地址',
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  onPressed: () {
                    unawaited(Clipboard.setData(ClipboardData(text: connectAddr)));
                    context.showSnackBar('已复制本机直连地址：$connectAddr');
                  },
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('允许被附近设备发现'),
                subtitle: const Text('允许其他设备通过地址探测识别本机信息'),
                value: settings.discoverable,
                onChanged: (v) => ref.notifier(remoteProvider).updateHostSettings(settings.copyWith(discoverable: v)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('允许本机被远程控制'),
                subtitle: const Text('开启后，已配对设备可从聊天窗口一键发起远程桌面、文件管理与终端'),
                value: settings.remoteEnabled,
                onChanged: (v) => ref.notifier(remoteProvider).updateHostSettings(settings.copyWith(remoteEnabled: v)),
              ),
              const Divider(),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Text('系统权限就绪状态', style: theme.textTheme.labelLarge),
              ),
              if (Platform.isAndroid) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: Icon(
                    caps.screenCaptureGranted ? Icons.check_circle : Icons.warning_amber_rounded,
                    color: caps.screenCaptureGranted ? Colors.green : Colors.orange,
                  ),
                  title: const Text('安卓屏幕录制共享权限'),
                  subtitle: Text(caps.screenCaptureGranted ? '已就绪，可随时共享屏幕' : '被控共享屏幕前需点击授权一次'),
                  trailing: FilledButton.tonal(
                    onPressed: () async {
                      final ok = await RemoteNativeBridge.requestScreenCapturePermission();
                      await ref.notifier(remoteProvider).refreshCapabilities();
                      if (context.mounted) {
                        context.showSnackBar(ok ? '屏幕共享服务已就绪' : '未授予屏幕录制权限');
                      }
                    },
                    child: Text(caps.screenCaptureGranted ? '重新授权' : '立即授权'),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: Icon(
                    caps.inputControlGranted ? Icons.check_circle : Icons.touch_app_outlined,
                    color: caps.inputControlGranted ? Colors.green : Colors.orange,
                  ),
                  title: const Text('无障碍触控输入权限'),
                  subtitle: Text(caps.inputControlGranted ? '已开启，支持远端点击/滑动/返回键控制' : '需在系统无障碍设置中开启以允许被点击控制'),
                  trailing: OutlinedButton(
                    onPressed: () => RemoteNativeBridge.openAccessibilitySettings(),
                    child: const Text('前往开启'),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: Icon(
                    (caps.cameraGranted && caps.audioGranted) ? Icons.check_circle : Icons.mic_none_rounded,
                    color: (caps.cameraGranted && caps.audioGranted) ? Colors.green : theme.colorScheme.outline,
                  ),
                  title: const Text('摄像头与语音麦克风权限'),
                  trailing: TextButton(
                    onPressed: () async {
                      await RemoteNativeBridge.requestMediaPermissions(camera: true, audio: true);
                      await ref.notifier(remoteProvider).refreshCapabilities();
                    },
                    child: const Text('请求授权'),
                  ),
                ),
              ] else if (Platform.isWindows) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: const Icon(Icons.check_circle, color: Colors.green),
                  title: const Text('Windows 多显示器桌面采集与键鼠控制'),
                  subtitle: Text('已就绪 · 检测到 ${caps.displays.isEmpty ? 1 : caps.displays.length} 台显示器'),
                ),
              ],
              const Divider(),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('监听端口'),
                subtitle: Text('TCP $port'),
                trailing: OutlinedButton(
                  onPressed: () => _editPort(settings),
                  child: const Text('修改'),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('CIDR 来源网络白名单'),
                subtitle: Text(settings.allowedCidrs.isEmpty ? '默认局域网与 VPN 范围' : settings.allowedCidrs),
                trailing: OutlinedButton(
                  onPressed: () => _editCidrs(settings),
                  child: const Text('配置'),
                ),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: const Text('备用访问密码'),
                subtitle: Text(settings.hasPassword ? '已设置（SHA-256 加盐存储）' : '未设置（仅允许配对设备访问）'),
                trailing: OutlinedButton(
                  onPressed: () => _editPassword(settings),
                  child: Text(settings.hasPassword ? '修改/清除' : '设置密码'),
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('开启 HTTPS 浏览器远程接入 (Web Client)'),
                subtitle: Text(
                  settings.webAccessEnabled ? '浏览器访问：$webUrl（${settings.webPermissionProfile.label}）' : '允许通过浏览器输入访问密码远控本机',
                ),
                value: settings.webAccessEnabled,
                onChanged: (v) async {
                  if (v && !settings.hasPassword) {
                    context.showSnackBar('开启浏览器接入前请先设置备用访问密码');
                    await _editPassword(settings);
                    final refreshed = ref.read(remoteProvider).settings;
                    if (!refreshed.hasPassword) return;
                    await ref.notifier(remoteProvider).updateHostSettings(refreshed.copyWith(webAccessEnabled: true));
                    return;
                  }
                  await ref.notifier(remoteProvider).updateHostSettings(settings.copyWith(webAccessEnabled: v));
                },
              ),
              if (settings.webAccessEnabled)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: [
                      const Text('浏览器权限档位：'),
                      const SizedBox(width: 8),
                      DropdownButton<WebPermissionProfile>(
                        value: settings.webPermissionProfile,
                        items: WebPermissionProfile.values
                            .map((p) => DropdownMenuItem(value: p, child: Text(p.label)))
                            .toList(),
                        onChanged: (p) {
                          if (p != null) {
                            unawaited(ref.notifier(remoteProvider).updateHostSettings(settings.copyWith(webPermissionProfile: p)));
                          }
                        },
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: () {
                          unawaited(Clipboard.setData(ClipboardData(text: webUrl)));
                          context.showSnackBar('已复制浏览器远控地址：$webUrl');
                        },
                        icon: const Icon(Icons.link_rounded, size: 18),
                        label: const Text('复制链接'),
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
