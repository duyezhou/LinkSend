import 'dart:io';

import 'package:flutter/material.dart';
import 'package:localsend_app/remote/remote_client.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class RemoteCameraVoicePage extends StatefulWidget {
  final RemoteClientSession session;

  const RemoteCameraVoicePage({
    required this.session,
    super.key,
  });

  @override
  State<RemoteCameraVoicePage> createState() => _RemoteCameraVoicePageState();
}

class _RemoteCameraVoicePageState extends State<RemoteCameraVoicePage> {
  bool _cameraEnabled = true;
  bool _frontCamera = false;

  @override
  void initState() {
    super.initState();
    widget.session.startCamera(front: _frontCamera);
  }

  @override
  void dispose() {
    if (_cameraEnabled) {
      widget.session.stopCamera();
    }
    super.dispose();
  }

  Future<void> _saveSnapshot() async {
    final frame = widget.session.latestCameraFrame;
    if (frame == null || frame.isEmpty) {
      context.showSnackBar('暂无可保存的摄像头画面');
      return;
    }
    final dir = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
    final ts = DateTime.now().toIso8601String().replaceAll(RegExp(r'[:\.]'), '-');
    final file = File(p.join(dir.path, 'Cam_${widget.session.peerAlias}_$ts.jpg'));
    await file.writeAsBytes(frame, flush: true);
    if (mounted) {
      context.showSnackBar('照片已保存至：${file.path}');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.session,
      builder: (context, _) {
        final camBytes = widget.session.latestCameraFrame;
        final voiceOn = widget.session.voiceActive;
        return Scaffold(
          backgroundColor: const Color(0xFF090D16),
          appBar: AppBar(
            backgroundColor: const Color(0xFF1E293B),
            foregroundColor: Colors.white,
            title: Text('${widget.session.peerAlias} · 摄像头与语音'),
            actions: [
              IconButton(
                tooltip: '拍照保存',
                icon: const Icon(Icons.camera_alt_outlined),
                onPressed: _saveSnapshot,
              ),
            ],
          ),
          body: SafeArea(
            child: Column(
              children: [
                Expanded(
                  child: Center(
                    child: !_cameraEnabled
                        ? const Text('远程摄像头已暂停', style: TextStyle(color: Colors.white60))
                        : camBytes == null
                            ? const Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  CircularProgressIndicator(color: Colors.lightBlueAccent),
                                  SizedBox(height: 14),
                                  Text(
                                    '正在请求远程摄像头画面（若对方未配备或未授权摄像头将保持等待）...',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: Colors.white70),
                                  ),
                                ],
                              )
                            : Image.memory(
                                camBytes,
                                gaplessPlayback: true,
                                fit: BoxFit.contain,
                              ),
                  ),
                ),
                Container(
                  color: const Color(0xFF1E293B),
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 10,
                    alignment: WrapAlignment.center,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: () {
                          setState(() => _cameraEnabled = !_cameraEnabled);
                          if (_cameraEnabled) {
                            widget.session.startCamera(front: _frontCamera);
                          } else {
                            widget.session.stopCamera();
                          }
                        },
                        icon: Icon(_cameraEnabled ? Icons.videocam_rounded : Icons.videocam_off_rounded),
                        label: Text(_cameraEnabled ? '关闭摄像头' : '开启摄像头'),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(foregroundColor: Colors.white),
                        onPressed: !_cameraEnabled
                            ? null
                            : () {
                                setState(() => _frontCamera = !_frontCamera);
                                widget.session.switchCamera(_frontCamera);
                              },
                        icon: const Icon(Icons.cameraswitch_rounded),
                        label: Text(_frontCamera ? '切换后置镜头' : '切换前置镜头'),
                      ),
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: voiceOn ? Colors.green.shade600 : Colors.blueGrey.shade700,
                        ),
                        onPressed: () => widget.session.toggleVoiceCall(!voiceOn),
                        icon: Icon(voiceOn ? Icons.mic_rounded : Icons.mic_off_rounded),
                        label: Text(voiceOn ? '语音对讲中（点击挂断）' : '开启双向语音对讲'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
