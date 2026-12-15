import 'package:flutter/material.dart';
import 'package:localsend_app/pages/debug/debug_page.dart';
import 'package:localsend_app/pages/donation/donation_page.dart';
import 'package:localsend_app/provider/update_provider.dart';
import 'package:localsend_app/provider/version_provider.dart';
import 'package:localsend_app/widget/dialogs/update_dialog.dart';
import 'package:localsend_app/widget/local_send_logo.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:routerino/routerino.dart';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final versionAsync = context.ref.watch(versionProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('关于 LinkSend'),
      ),
      body: ResponsiveListView(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        children: [
          const SizedBox(height: 12),
          const LocalSendLogo(withText: true),
          const SizedBox(height: 6),
          versionAsync.maybeWhen(
            data: (version) => Text(
              '版本 ${version.combinedString}',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
            ),
            orElse: () => const SizedBox.shrink(),
          ),
          const SizedBox(height: 4),
          Text(
            '© ${DateTime.now().year} LinkSend Project · Luke',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 20),
          _InfoCard(
            title: '项目简介',
            icon: Icons.hub_rounded,
            children: const [
              Text(
                'LinkSend 是一款面向局域网与私有组网（VPN / 跨网段直连）打造的一体化跨平台即时对话、高速文件互传与免中转远程控制工具，原生支持 Windows 桌面端与 Android 移动端。',
              ),
              SizedBox(height: 10),
              Text(
                '软件将局域网聊天、大文件/整目录原结构直传与低延迟远程桌面融合在极简的单屏会话界面中：只需在首次连接时同意一次，双端即可完成硬件级证书指纹绑定与双向密钥配对，后续文件互传与远程控制全程免密码、免重复弹窗确认。',
              ),
            ],
          ),
          const SizedBox(height: 14),
          _InfoCard(
            title: '核心功能与技术特性',
            icon: Icons.bolt_rounded,
            children: const [
              _FeatureRow(
                title: '局域网即时对话与高速互传（端口 53317）',
                desc: '支持文字、超链接、剪贴板截图一键粘贴发送，支持多文件与整文件夹并发高速传输；接收图片支持大图预览、复制图片、一键保存与另存为。',
              ),
              SizedBox(height: 10),
              _FeatureRow(
                title: '免中转低延迟远程桌面（端口 53318）',
                desc: '点对点直连实时桌面串流与键鼠/触控映射，支持多显示器切换、画质与流畅度调节、视图缩放及剪贴板同步，不经过任何第三方云服务器。',
              ),
              SizedBox(height: 10),
              _FeatureRow(
                title: '全栈远程设备工具箱',
                desc: '内置远程文件管理器、远程交互式命令行终端、远程摄像头预览与双向语音对讲、免安装 HTTPS 浏览器远控门户以及局域网 WOL 远程开机唤醒。',
              ),
              SizedBox(height: 10),
              _FeatureRow(
                title: '多网卡、热点与跨网段适配',
                desc: '自动识别有线、Wi-Fi、手机热点及虚拟组网网卡，支持手动输入 IP / 主机名跨网段直连。',
              ),
            ],
          ),
          const SizedBox(height: 14),
          _InfoCard(
            title: '维护信息与致谢',
            icon: Icons.verified_user_outlined,
            children: const [
              Text('开发者与项目维护：Luke'),
              SizedBox(height: 6),
              Text('核心技术栈：Flutter · Dart · Rust · Win32 / Android MediaProjection 原生引擎'),
              SizedBox(height: 6),
              Text('开源致谢：部分局域网基础传输协议组件致谢开源社区相关项目（Apache License 2.0 / MIT License）。'),
            ],
          ),
          const SizedBox(height: 18),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: () async {
                  final notifier = context.ref.notifier(appUpdateProvider);
                  final current = context.ref.read(appUpdateProvider);
                  if (current.status == AppUpdateStatus.available ||
                      current.status == AppUpdateStatus.downloading ||
                      current.status == AppUpdateStatus.readyToInstall) {
                    await UpdateDialog.open(context);
                    return;
                  }
                  final release = await notifier.checkForUpdates(manual: true);
                  if (!context.mounted) return;
                  if (release != null) {
                    await UpdateDialog.open(context);
                  } else {
                    final latestState = context.ref.read(appUpdateProvider);
                    final msg = latestState.status == AppUpdateStatus.error
                        ? (latestState.errorMessage ?? '检查更新失败')
                        : '当前已是最新版本';
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text(msg)),
                    );
                  }
                },
                icon: const Icon(Icons.system_update_alt_rounded, size: 18),
                label: const Text('检查更新'),
              ),
              FilledButton.tonalIcon(
                onPressed: () async {
                  await context.push(() => const DonationPage());
                },
                icon: const Icon(Icons.favorite_rounded, size: 18),
                label: const Text('支持与赞赏'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  await context.push(() => const PrivacyPolicyPage());
                },
                icon: const Icon(Icons.privacy_tip_outlined, size: 18),
                label: const Text('隐私与安全说明'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  await context.push(() => const LicensePage(applicationName: 'LinkSend'));
                },
                icon: const Icon(Icons.description_outlined, size: 18),
                label: const Text('开源组件许可'),
              ),
              OutlinedButton.icon(
                onPressed: () async {
                  await context.push(() => const DebugPage());
                },
                icon: const Icon(Icons.bug_report_outlined, size: 18),
                label: const Text('调试诊断'),
              ),
            ],
          ),
          const SizedBox(height: 40),
        ],
      ),
    );
  }
}

class PrivacyPolicyPage extends StatelessWidget {
  const PrivacyPolicyPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('隐私政策与安全说明'),
      ),
      body: ResponsiveListView(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        children: const [
          SizedBox(height: 8),
          _InfoCard(
            title: '1. 纯本地点对点直连，零云端中转',
            icon: Icons.lan_rounded,
            children: [
              Text(
                'LinkSend 的所有即时消息、文件与文件夹传输、远程桌面画面、远程文件浏览、命令行终端及音视频数据，均仅在您的局域网或自建私有网络（VPN）设备之间点对点直接传输。软件不设任何中心化云端服务器，绝不会上传、存储或窥探您的任何个人数据。',
              ),
            ],
          ),
          SizedBox(height: 14),
          _InfoCard(
            title: '2. 零账号注册、零追踪、零广告',
            icon: Icons.visibility_off_outlined,
            children: [
              Text(
                '使用 LinkSend 无需注册或登录任何账号。应用内不包含任何广告组件、第三方数据统计 SDK 或后台行为遥测。聊天记录、已配对设备信息与偏好配置仅保存在您当前设备的本地目录中，您可随时通过长按或右键联系人彻底清除记录。',
              ),
            ],
          ),
          SizedBox(height: 14),
          _InfoCard(
            title: '3. 端到端加密与双向身份校验',
            icon: Icons.enhanced_encryption_outlined,
            children: [
              Text(
                '所有传输与远控连接均运行在 TLS 1.3 加密通道之上。双端首次同意配对时，会互相锁死对方的 X.509 证书 SHA-256 指纹并保存独立的 256 位随机配对密钥；每次发起远程控制均需通过 HMAC-SHA256 防重放签名验证，防止未授权设备接入或中间人攻击。',
              ),
            ],
          ),
          SizedBox(height: 14),
          _InfoCard(
            title: '4. 系统权限按需调用',
            icon: Icons.security_rounded,
            children: [
              Text(
                '屏幕录制共享、键鼠控制注入、摄像头、麦克风与本地目录读写等系统权限仅在您主动开启对应互传或远程控制功能时使用，断开远程会话后立即停止采集并释放资源。',
              ),
            ],
          ),
          SizedBox(height: 36),
        ],
      ),
    );
  }
}

class _InfoCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final List<Widget> children;

  const _InfoCard({
    required this.title,
    required this.icon,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 20, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _FeatureRow extends StatelessWidget {
  final String title;
  final String desc;

  const _FeatureRow({
    required this.title,
    required this.desc,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 3),
        Text(
          desc,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            height: 1.4,
          ),
        ),
      ],
    );
  }
}
