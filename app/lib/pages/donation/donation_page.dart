import 'dart:io';

import 'package:file_selector/file_selector.dart' show XTypeGroup, getSaveLocation;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:localsend_app/widget/responsive_list_view.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class DonationPage extends StatelessWidget {
  const DonationPage({super.key});

  static const _qrAssetPath = 'assets/img/donate_wechat_qr.jpg';

  Future<Uint8List> _loadQrBytes() async {
    final data = await rootBundle.load(_qrAssetPath);
    return data.buffer.asUint8List();
  }

  Future<void> _saveQrToGalleryOrPictures(BuildContext context) async {
    try {
      final bytes = await _loadQrBytes();
      Directory targetDir;
      if (Platform.isWindows) {
        final home = Platform.environment['USERPROFILE'] ?? '.';
        targetDir = Directory(p.join(home, 'Pictures', 'LinkSend'));
      } else if (Platform.isAndroid) {
        final pubPic = Directory('/storage/emulated/0/Pictures/LinkSend');
        try {
          if (!pubPic.existsSync()) {
            pubPic.createSync(recursive: true);
          }
          targetDir = pubPic;
        } catch (_) {
          final ext = await getExternalStorageDirectory();
          targetDir = Directory(p.join((ext ?? await getApplicationDocumentsDirectory()).path, 'LinkSend'));
        }
      } else {
        final dl = await getDownloadsDirectory();
        targetDir = Directory(p.join((dl ?? await getApplicationDocumentsDirectory()).path, 'LinkSend'));
      }
      if (!targetDir.existsSync()) {
        targetDir.createSync(recursive: true);
      }
      final outPath = p.join(targetDir.path, 'LinkSend-微信收款码.jpg');
      await File(outPath).writeAsBytes(bytes, flush: true);

      if (Platform.isAndroid) {
        try {
          await const MethodChannel('org.localsend.localsend_app/localsend').invokeMethod('scanFile', {'path': outPath});
        } catch (_) {}
      }
      if (context.mounted) {
        context.showSnackBar('收款码已保存至：$outPath');
      }
    } catch (e) {
      if (context.mounted) {
        context.showSnackBar('保存收款码失败：$e');
      }
    }
  }

  Future<void> _saveQrAs(BuildContext context) async {
    try {
      final loc = await getSaveLocation(
        suggestedName: 'LinkSend-微信收款码.jpg',
        acceptedTypeGroups: const [
          XTypeGroup(label: 'JPEG 图片', extensions: ['jpg', 'jpeg']),
        ],
      );
      if (loc == null || loc.path.isEmpty) return;
      var savePath = loc.path.trim();
      final curExt = p.extension(savePath);
      if (curExt.isEmpty || curExt == '.') {
        final base = savePath.endsWith('.') ? savePath.substring(0, savePath.length - 1) : savePath;
        savePath = '$base.jpg';
      }
      final bytes = await _loadQrBytes();
      await File(savePath).writeAsBytes(bytes, flush: true);
      if (context.mounted) {
        context.showSnackBar('收款码已另存为：$savePath');
      }
    } catch (e) {
      if (context.mounted) {
        context.showSnackBar('另存为失败：$e');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('支持 LinkSend'),
      ),
      body: ResponsiveListView(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        children: [
          const SizedBox(height: 10),
          Icon(
            Icons.favorite_rounded,
            size: 44,
            color: Colors.redAccent.shade200,
          ),
          const SizedBox(height: 12),
          Text(
            '感谢使用与支持 LinkSend',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 10),
          Text(
            'LinkSend 是一款完全免费、无广告、纯本地点对点直连的局域网互传与远程控制软件。\n如果它为您的日常办公与多设备协同带来了便利，欢迎通过微信扫码赞赏，支持作者持续打磨与维护本项目！',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              height: 1.5,
            ),
          ),
          const SizedBox(height: 24),
          Center(
            child: Container(
              constraints: const BoxConstraints(maxWidth: 300),
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(20),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.12),
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: Image.asset(
                      _qrAssetPath,
                      width: 250,
                      height: 250,
                      fit: BoxFit.contain,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.qr_code_scanner_rounded, size: 18, color: Color(0xFF07C160)),
                      const SizedBox(width: 6),
                      Text(
                        '微信扫一扫 · 赞赏支持开发者',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: Colors.black87,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 22),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.center,
            children: [
              FilledButton.icon(
                onPressed: () => _saveQrToGalleryOrPictures(context),
                icon: const Icon(Icons.download_rounded, size: 18),
                label: Text(Platform.isAndroid ? '保存收款码到相册' : '保存收款码图片'),
              ),
              if (checkPlatformIsDesktop())
                OutlinedButton.icon(
                  onPressed: () => _saveQrAs(context),
                  icon: const Icon(Icons.save_as_rounded, size: 18),
                  label: const Text('另存为...'),
                ),
            ],
          ),
          const SizedBox(height: 36),
        ],
      ),
    );
  }
}
