import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/remote/remote_client.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:localsend_app/remote/remote_provider.dart';
import 'package:localsend_app/remote/widgets/remote_camera_voice_page.dart';
import 'package:localsend_app/remote/widgets/remote_file_manager_page.dart';
import 'package:localsend_app/remote/widgets/remote_terminal_page.dart';
import 'package:localsend_app/remote/widgets/remote_trackpad_layer.dart';
import 'package:localsend_app/util/native/platform_check.dart';
import 'package:localsend_app/util/ui/snackbar.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:refena_flutter/refena_flutter.dart';
import 'package:window_manager/window_manager.dart';

class RemoteSessionPage extends StatefulWidget {
  final String initialSessionId;

  const RemoteSessionPage({
    required this.initialSessionId,
    super.key,
  });

  @override
  State<RemoteSessionPage> createState() => _RemoteSessionPageState();
}

class _RemoteSessionPageState extends State<RemoteSessionPage> with Refena {
  final FocusNode _canvasFocusNode = FocusNode();
  Offset _toolbarOffset = const Offset(0, 12);
  bool _toolbarPositioned = false;
  bool _toolbarCollapsed = false;
  bool _isFullScreen = false;
  bool _touchDirectGestureMode = true;
  bool _trackpadMode = false;
  bool _showSoftKeyboardBar = false;
  String _activeMouseButton = 'left';
  final TextEditingController _softInputController = TextEditingController();

  Offset? _gestureStartNorm;
  DateTime? _gestureStartTime;

  @override
  void initState() {
    super.initState();
    ensureRef((ref) {
      ref.notifier(remoteProvider).selectActiveSession(widget.initialSessionId);
    });
  }

  @override
  void dispose() {
    _canvasFocusNode.dispose();
    _softInputController.dispose();
    if (_isFullScreen && checkPlatformIsDesktop()) {
      unawaited(windowManager.setFullScreen(false));
    }
    super.dispose();
  }

  Future<void> _toggleFullScreen() async {
    if (!checkPlatformIsDesktop()) {
      return;
    }
    final next = !_isFullScreen;
    await windowManager.setFullScreen(next);
    if (mounted) {
      setState(() => _isFullScreen = next);
    }
  }

  Future<void> _saveScreenshot(RemoteClientSession session) async {
    final bytes = session.latestFrame;
    if (bytes == null || bytes.isEmpty) {
      if (mounted) context.showSnackBar('当前暂无可保存的远端画面');
      return;
    }
    try {
      final dir = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
      final ts = DateTime.now().toIso8601String().replaceAll(RegExp(r'[:\.]'), '-');
      final file = File(p.join(dir.path, 'Remote_${session.peerAlias}_$ts.jpg'));
      await file.writeAsBytes(bytes, flush: true);
      if (mounted) {
        context.showSnackBar('截图已保存至：${file.path}');
      }
    } catch (e) {
      if (mounted) {
        context.showSnackBar('保存截图失败：$e');
      }
    }
  }

  Future<void> _syncClipboardToRemote(RemoteClientSession session) async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (text.isEmpty) {
      if (mounted) context.showSnackBar('本机剪贴板为空');
      return;
    }
    session.pushClipboardToRemote(text);
    if (mounted) context.showSnackBar('已将本机剪贴板文本同步到对方设备');
  }

  void _pullClipboardFromRemote(RemoteClientSession session) {
    session.onRemoteClipboard = (text) async {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) {
        context.showSnackBar(text.isEmpty ? '对方剪贴板为空' : '已获取对方剪贴板内容');
      }
    };
    session.requestRemoteClipboard();
  }

  KeyEventResult _handleKeyEvent(RemoteClientSession session, KeyEvent event) {
    if (!session.canControl) {
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyUpEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final isDown = event is KeyDownEvent || event is KeyRepeatEvent;
    final mods = <String>[];
    if (HardwareKeyboard.instance.isControlPressed) mods.add('ctrl');
    if (HardwareKeyboard.instance.isAltPressed) mods.add('alt');
    if (HardwareKeyboard.instance.isShiftPressed) mods.add('shift');
    if (HardwareKeyboard.instance.isMetaPressed) mods.add('meta');

    final label = event.logicalKey.keyLabel.isNotEmpty ? event.logicalKey.keyLabel : (event.logicalKey.debugName ?? '');
    if (label.isNotEmpty) {
      session.sendKey(key: label, down: isDown, modifiers: mods);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final remoteState = context.watch(remoteProvider);
    final sessions = remoteState.sessions;
    final activeId = remoteState.activeSessionId ?? widget.initialSessionId;
    final session = sessions[activeId];

    if (session == null) {
      return Scaffold(
        backgroundColor: const Color(0xFF0B1120),
        appBar: AppBar(
          backgroundColor: const Color(0xFF1E293B),
          foregroundColor: Colors.white,
          title: const Text('远程会话已结束'),
        ),
        body: Center(
          child: FilledButton.icon(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.arrow_back),
            label: const Text('返回对话'),
          ),
        ),
      );
    }

    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: const Color(0xFF020617),
          body: SafeArea(
            child: Column(
              children: [
                if (sessions.length > 1) _buildMultiSessionTabBar(context, sessions, activeId),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final isNarrow = constraints.maxWidth < 540;
                      if (!_toolbarPositioned && constraints.maxWidth > 0) {
                        _toolbarPositioned = true;
                        _toolbarOffset = Offset(
                          isNarrow ? 6.0 : ((constraints.maxWidth - 460) / 2).clamp(6.0, constraints.maxWidth),
                          10,
                        );
                      }
                      final effectiveLeft = (isNarrow && !_toolbarCollapsed)
                          ? 6.0
                          : _toolbarOffset.dx.clamp(6.0, (constraints.maxWidth - 90).clamp(6.0, 9999.0));
                      return Stack(
                        children: [
                          Positioned.fill(
                            child: _buildRemoteStage(context, session),
                          ),
                          Positioned(
                            left: effectiveLeft,
                            top: _toolbarOffset.dy.clamp(6.0, (constraints.maxHeight - 52).clamp(6.0, 9999.0)),
                            child: _buildFloatingToolbar(context, session, constraints),
                          ),
                          if (_showSoftKeyboardBar)
                            Positioned(
                              left: 12,
                              right: 12,
                              bottom: _trackpadMode ? 64 : 12,
                              child: _buildSoftKeyboardBar(context, session),
                            ),
                        ],
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildMultiSessionTabBar(
    BuildContext context,
    Map<String, RemoteClientSession> sessions,
    String activeId,
  ) {
    return Container(
      height: 40,
      color: const Color(0xFF0F172A),
      child: Row(
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: const Icon(Icons.arrow_back, color: Colors.white70, size: 18),
            tooltip: '返回主界面（保持后台会话）',
            onPressed: () => Navigator.of(context).pop(),
          ),
          Expanded(
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: sessions.values.map((s) {
                final selected = s.sessionId == activeId;
                return InkWell(
                  onTap: () => ref.notifier(remoteProvider).selectActiveSession(s.sessionId),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: selected ? const Color(0xFF1E293B) : Colors.transparent,
                      border: Border(
                        bottom: BorderSide(
                          color: selected ? Colors.lightBlueAccent : Colors.transparent,
                          width: 2,
                        ),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          s.peerPlatform == 'android' ? Icons.smartphone : Icons.desktop_windows,
                          size: 15,
                          color: s.connected ? Colors.greenAccent : Colors.grey,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          s.peerAlias,
                          style: TextStyle(
                            color: selected ? Colors.white : Colors.white70,
                            fontSize: 13,
                            fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                          ),
                        ),
                        const SizedBox(width: 6),
                        GestureDetector(
                          onTap: () async {
                            await ref.notifier(remoteProvider).closeSession(s.sessionId);
                            if (context.mounted && ref.read(remoteProvider).sessions.isEmpty) {
                              Navigator.of(context).pop();
                            }
                          },
                          child: const Icon(Icons.close, size: 15, color: Colors.white54),
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRemoteStage(BuildContext context, RemoteClientSession session) {
    if (session.connecting) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(color: Colors.lightBlueAccent),
            const SizedBox(height: 16),
            Text(
              '正在通过加密通道连接「${session.peerAlias}」...',
              style: const TextStyle(color: Colors.white70, fontSize: 15),
            ),
          ],
        ),
      );
    }

    if (session.errorMessage != null && session.latestFrame == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline_rounded, color: Colors.redAccent, size: 52),
              const SizedBox(height: 12),
              Text(
                session.errorMessage!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white, fontSize: 15),
              ),
              const SizedBox(height: 18),
              Wrap(
                spacing: 12,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.arrow_back),
                    label: const Text('返回'),
                  ),
                  FilledButton.icon(
                    onPressed: () => session.connect(autoStartDesktop: true),
                    icon: const Icon(Icons.refresh),
                    label: const Text('重新连接'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final frameBytes = session.latestFrame;
    if (frameBytes == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(color: Colors.lightBlueAccent),
            const SizedBox(height: 14),
            Text(
              session.statusBanner ?? '已建立连接，正在等待远端桌面画面...',
              style: const TextStyle(color: Colors.white70),
            ),
          ],
        ),
      );
    }

    final boxFit = switch (session.viewMode) {
      RemoteViewMode.fit => BoxFit.contain,
      RemoteViewMode.original => BoxFit.scaleDown,
      RemoteViewMode.stretch => BoxFit.fill,
    };

    Widget imageCanvas = LayoutBuilder(
      builder: (context, box) {
        final imageWidget = SizedBox(
          width: box.maxWidth,
          height: box.maxHeight,
          child: Image.memory(
            frameBytes,
            gaplessPlayback: true,
            fit: boxFit,
            filterQuality: FilterQuality.medium,
          ),
        );

        if (_trackpadMode) {
          return Center(
            child: RemoteTrackpadLayer(
              session: session,
              onFocusCanvas: _canvasFocusNode.requestFocus,
              child: imageWidget,
            ),
          );
        }

        return Center(
          child: Listener(
            onPointerSignal: (signal) {
              if (signal is PointerScrollEvent && session.canControl) {
                final norm = _toNormalized(signal.localPosition, box.biggest);
                session.sendMouse(
                  action: 'scroll',
                  x: norm.dx,
                  y: norm.dy,
                  deltaX: signal.scrollDelta.dx,
                  deltaY: -signal.scrollDelta.dy,
                );
              }
            },
            onPointerHover: (hover) {
              if ((checkPlatformIsDesktop() || hover.kind == PointerDeviceKind.mouse) && session.canControl) {
                final norm = _toNormalized(hover.localPosition, box.biggest);
                session.sendMouse(action: 'move', x: norm.dx, y: norm.dy);
              }
            },
            onPointerDown: (down) {
              _canvasFocusNode.requestFocus();
              if (!session.canControl) return;
              final norm = _toNormalized(down.localPosition, box.biggest);
              if (down.kind == PointerDeviceKind.mouse) {
                _activeMouseButton = down.buttons == kSecondaryMouseButton
                    ? 'right'
                    : (down.buttons == kMiddleMouseButton ? 'middle' : 'left');
                session.sendMouse(action: 'down', x: norm.dx, y: norm.dy, button: _activeMouseButton);
              } else {
                _gestureStartNorm = norm;
                _gestureStartTime = DateTime.now();
              }
            },
            onPointerMove: (move) {
              if (!session.canControl) return;
              final norm = _toNormalized(move.localPosition, box.biggest);
              if (move.kind == PointerDeviceKind.mouse) {
                session.sendMouse(action: 'drag', x: norm.dx, y: norm.dy, button: _activeMouseButton);
              } else if (!_touchDirectGestureMode) {
                session.sendMouse(action: 'drag', x: norm.dx, y: norm.dy);
              }
            },
            onPointerUp: (up) {
              if (!session.canControl) return;
              final norm = _toNormalized(up.localPosition, box.biggest);
              if (up.kind == PointerDeviceKind.mouse) {
                session.sendMouse(action: 'up', x: norm.dx, y: norm.dy, button: _activeMouseButton);
                _activeMouseButton = 'left';
              } else if (_gestureStartNorm != null) {
                final start = _gestureStartNorm!;
                final elapsedMs = DateTime.now().difference(_gestureStartTime ?? DateTime.now()).inMilliseconds;
                final dist = (norm - start).distance;
                if (session.peerPlatform == 'android' && _touchDirectGestureMode) {
                  if (dist < 0.02) {
                    session.sendGesture(
                      gesture: elapsedMs > 500 ? 'longPress' : 'tap',
                      x1: norm.dx,
                      y1: norm.dy,
                      durationMs: elapsedMs > 500 ? 600 : 60,
                    );
                  } else {
                    session.sendGesture(
                      gesture: 'swipe',
                      x1: start.dx,
                      y1: start.dy,
                      x2: norm.dx,
                      y2: norm.dy,
                      durationMs: elapsedMs.clamp(120, 800),
                    );
                  }
                } else {
                  if (dist < 0.02 && elapsedMs > 550) {
                    session.sendMouse(action: 'click', x: norm.dx, y: norm.dy, button: 'right');
                  } else {
                    session.sendMouse(action: 'click', x: norm.dx, y: norm.dy, button: 'left');
                  }
                }
                _gestureStartNorm = null;
              }
            },
            child: imageWidget,
          ),
        );
      },
    );

    if (session.viewMode == RemoteViewMode.original) {
      imageCanvas = InteractiveViewer(
        minScale: 0.5,
        maxScale: 4.0,
        child: imageCanvas,
      );
    }

    return Focus(
      focusNode: _canvasFocusNode,
      autofocus: true,
      onKeyEvent: (_, ev) => _handleKeyEvent(session, ev),
      child: imageCanvas,
    );
  }

  Offset _toNormalized(Offset local, Size boxSize) {
    return Offset(
      (local.dx / (boxSize.width <= 0 ? 1 : boxSize.width)).clamp(0.0, 1.0),
      (local.dy / (boxSize.height <= 0 ? 1 : boxSize.height)).clamp(0.0, 1.0),
    );
  }

  Widget _buildFloatingToolbar(
    BuildContext context,
    RemoteClientSession session,
    BoxConstraints constraints,
  ) {
    final isNarrow = constraints.maxWidth < 540;
    final maxBarWidth = (constraints.maxWidth - 12).clamp(150.0, 980.0);
    const btnPad = EdgeInsets.all(6);
    const btnConstraints = BoxConstraints(minWidth: 34, minHeight: 34);

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxBarWidth),
      child: Material(
        color: const Color(0xE61E293B),
        elevation: 8,
        borderRadius: BorderRadius.circular(24),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: isNarrow ? 5 : 8, vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              GestureDetector(
                onPanUpdate: (details) {
                  setState(() {
                    _toolbarOffset += details.delta;
                  });
                },
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: isNarrow ? 3 : 6, vertical: 6),
                  child: const Icon(Icons.drag_indicator_rounded, color: Colors.white60, size: 17),
                ),
              ),
              if (_toolbarCollapsed) ...[
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxBarWidth - 80),
                  child: Text(
                    '${session.peerAlias} · ${session.currentFps}fps',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  padding: btnPad,
                  constraints: btnConstraints,
                  icon: const Icon(Icons.unfold_more_rounded, color: Colors.lightBlueAccent, size: 18),
                  tooltip: '展开工具栏',
                  onPressed: () => setState(() => _toolbarCollapsed = false),
                ),
              ] else ...[
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: isNarrow
                      ? ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 76),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                session.peerAlias,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600, height: 1.15),
                              ),
                              Text(
                                '${session.currentFps}fps·${session.latencyMs}ms',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white70, fontSize: 9.5, height: 1.1),
                              ),
                            ],
                          ),
                        )
                      : ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 190),
                          child: Text(
                            '${session.peerAlias} (${session.currentFps}fps · ${session.latencyMs}ms)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                ),
                Flexible(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: btnPad,
                          constraints: btnConstraints,
                          icon: Icon(
                            _trackpadMode ? Icons.mouse_rounded : Icons.touch_app_rounded,
                            color: _trackpadMode ? Colors.lightBlueAccent : Colors.white,
                            size: 18,
                          ),
                          tooltip: _trackpadMode ? '当前：触控板模式（点击切回触控）' : '当前：触控模式（点击切至触控板）',
                          onPressed: () {
                            setState(() => _trackpadMode = !_trackpadMode);
                            context.showSnackBar(_trackpadMode ? '已切换至笔记本触控板模式' : '已切换至直接触控模式');
                          },
                        ),
                        if (session.displays.length > 1)
                          PopupMenuButton<int>(
                            tooltip: '切换显示器',
                            padding: btnPad,
                            constraints: btnConstraints,
                            icon: const Icon(Icons.monitor_rounded, color: Colors.white, size: 18),
                            onSelected: session.setDisplay,
                            itemBuilder: (_) => session.displays
                                .map(
                                  (d) => CheckedPopupMenuItem<int>(
                                    value: d.index,
                                    checked: d.index == session.currentDisplayIndex,
                                    child: Text('${d.name} (${d.width}×${d.height})'),
                                  ),
                                )
                                .toList(),
                          ),
                        PopupMenuButton<RemoteQualityPreset>(
                          tooltip: '画质与流畅度',
                          padding: btnPad,
                          constraints: btnConstraints,
                          icon: const Icon(Icons.hd_outlined, color: Colors.white, size: 18),
                          onSelected: session.setQuality,
                          itemBuilder: (_) => RemoteQualityPreset.values
                              .map(
                                (q) => CheckedPopupMenuItem<RemoteQualityPreset>(
                                  value: q,
                                  checked: q == session.quality,
                                  child: Text('${q.label} (${q.fps} FPS)'),
                                ),
                              )
                              .toList(),
                        ),
                        PopupMenuButton<RemoteViewMode>(
                          tooltip: '视图缩放模式',
                          padding: btnPad,
                          constraints: btnConstraints,
                          icon: const Icon(Icons.aspect_ratio_rounded, color: Colors.white, size: 18),
                          onSelected: session.setViewMode,
                          itemBuilder: (_) => RemoteViewMode.values
                              .map(
                                (m) => CheckedPopupMenuItem<RemoteViewMode>(
                                  value: m,
                                  checked: m == session.viewMode,
                                  child: Text(m.label),
                                ),
                              )
                              .toList(),
                        ),
                        PopupMenuButton<String>(
                          tooltip: '快捷指令与组合键',
                          padding: btnPad,
                          constraints: btnConstraints,
                          icon: const Icon(Icons.keyboard_command_key_rounded, color: Colors.white, size: 18),
                          onSelected: (cmd) {
                            switch (cmd) {
                              case 'toggle_kb':
                                setState(() => _showSoftKeyboardBar = !_showSoftKeyboardBar);
                              case 'toggle_touch_mode':
                                setState(() => _touchDirectGestureMode = !_touchDirectGestureMode);
                              case 'clip_pull':
                                _pullClipboardFromRemote(session);
                              case 'clip_push':
                                unawaited(_syncClipboardToRemote(session));
                              case 'screenshot':
                                unawaited(_saveScreenshot(session));
                              default:
                                session.sendSystemAction(cmd);
                            }
                          },
                          itemBuilder: (_) => [
                            const PopupMenuItem(value: 'toggle_kb', child: Text('弹出/隐藏文字输入栏')),
                            if (!checkPlatformIsDesktop())
                              CheckedPopupMenuItem(
                                value: 'toggle_touch_mode',
                                checked: _touchDirectGestureMode,
                                child: const Text('触屏手势直映射模式'),
                              ),
                            const PopupMenuDivider(),
                            if (session.peerPlatform == 'android') ...[
                              const PopupMenuItem(value: 'back', child: Text('安卓：返回键 (Back)')),
                              const PopupMenuItem(value: 'home', child: Text('安卓：回到桌面 (Home)')),
                              const PopupMenuItem(value: 'recents', child: Text('安卓：最近任务 (Recents)')),
                              const PopupMenuItem(value: 'notifications', child: Text('安卓：下拉通知栏')),
                              const PopupMenuItem(value: 'lockScreen', child: Text('安卓：锁定屏幕')),
                            ] else ...[
                              const PopupMenuItem(value: 'winKey', child: Text('发送 Win 键')),
                              const PopupMenuItem(value: 'altTab', child: Text('切换窗口 (Alt+Tab)')),
                              const PopupMenuItem(value: 'showDesktop', child: Text('显示桌面 (Win+D)')),
                              const PopupMenuItem(value: 'taskManager', child: Text('任务管理器 (Ctrl+Shift+Esc)')),
                              const PopupMenuItem(value: 'lockScreen', child: Text('锁定电脑屏幕 (Win+L)')),
                            ],
                            const PopupMenuDivider(),
                            const PopupMenuItem(value: 'clip_pull', child: Text('读取对方剪贴板')),
                            const PopupMenuItem(value: 'clip_push', child: Text('发送本机剪贴板')),
                            const PopupMenuItem(value: 'screenshot', child: Text('保存当前远控截图')),
                          ],
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: btnPad,
                          constraints: btnConstraints,
                          icon: const Icon(Icons.folder_open_rounded, color: Colors.white, size: 18),
                          tooltip: '打开远程文件管理',
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: (_) => RemoteFileManagerPage(session: session)),
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: btnPad,
                          constraints: btnConstraints,
                          icon: const Icon(Icons.terminal_rounded, color: Colors.white, size: 18),
                          tooltip: '打开远程终端',
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: (_) => RemoteTerminalPage(session: session)),
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          padding: btnPad,
                          constraints: btnConstraints,
                          icon: Icon(
                            session.voiceActive ? Icons.mic_rounded : Icons.videocam_outlined,
                            color: session.voiceActive ? Colors.greenAccent : Colors.white,
                            size: 18,
                          ),
                          tooltip: '摄像头与语音对讲',
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(builder: (_) => RemoteCameraVoicePage(session: session)),
                          ),
                        ),
                        if (checkPlatformIsDesktop())
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: btnPad,
                            constraints: btnConstraints,
                            icon: Icon(
                              _isFullScreen ? Icons.fullscreen_exit_rounded : Icons.fullscreen_rounded,
                              color: Colors.white,
                              size: 19,
                            ),
                            tooltip: _isFullScreen ? '退出全屏' : '全屏显示',
                            onPressed: _toggleFullScreen,
                          ),
                      ],
                    ),
                  ),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  padding: btnPad,
                  constraints: btnConstraints,
                  icon: const Icon(Icons.unfold_less_rounded, color: Colors.white70, size: 18),
                  tooltip: '收起工具栏',
                  onPressed: () => setState(() => _toolbarCollapsed = true),
                ),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  padding: btnPad,
                  constraints: btnConstraints,
                  icon: const Icon(Icons.call_end_rounded, color: Colors.redAccent, size: 18),
                  tooltip: '断开远程会话',
                  onPressed: () async {
                    await ref.notifier(remoteProvider).closeSession(session.sessionId);
                    if (context.mounted) {
                      Navigator.of(context).pop();
                    }
                  },
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSoftKeyboardBar(BuildContext context, RemoteClientSession session) {
    return Material(
      color: const Color(0xF01E293B),
      borderRadius: BorderRadius.circular(14),
      elevation: 6,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _softInputController,
                autofocus: true,
                style: const TextStyle(color: Colors.white, fontSize: 14),
                decoration: const InputDecoration(
                  hintText: '输入要发送到远端光标处的文字...',
                  hintStyle: TextStyle(color: Colors.white54),
                  border: InputBorder.none,
                  isDense: true,
                ),
                onSubmitted: (text) {
                  if (text.isNotEmpty) {
                    session.sendTextInput(text);
                    _softInputController.clear();
                  }
                },
              ),
            ),
            TextButton(
              onPressed: () => session.sendKey(key: 'Backspace', down: true),
              child: const Text('退格'),
            ),
            TextButton(
              onPressed: () => session.sendKey(key: 'Enter', down: true),
              child: const Text('回车'),
            ),
            FilledButton(
              onPressed: () {
                final text = _softInputController.text;
                if (text.isNotEmpty) {
                  session.sendTextInput(text);
                  _softInputController.clear();
                }
              },
              child: const Text('发送'),
            ),
          ],
        ),
      ),
    );
  }
}
