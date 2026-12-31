import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:localsend_app/chat/chat_models.dart';
import 'package:localsend_app/chat/chat_provider.dart';
import 'package:localsend_app/remote/remote_client.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:localsend_app/remote/remote_provider.dart';
import 'package:localsend_app/remote/remote_viewport.dart';
import 'package:localsend_app/remote/widgets/remote_camera_voice_page.dart';
import 'package:localsend_app/remote/widgets/remote_file_manager_page.dart';
import 'package:localsend_app/remote/widgets/remote_terminal_page.dart';
import 'package:localsend_app/remote/widgets/remote_trackpad_layer.dart';
import 'package:localsend_app/ui/linksend_motion.dart';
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
  final RemoteViewportController _viewport = RemoteViewportController();
  Size _lastStageSize = Size.zero;
  Rect _lastContentRect = Rect.zero;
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
  final Map<int, Offset> _touchPointers = {};
  bool _multiTouchInGesture = false;
  bool _panningZoomedCanvas = false;
  Offset? _singleTouchStartLocal;
  Offset? _singleTouchLastLocal;
  double _lastPinchDist = 0.0;
  Offset _lastPinchMid = Offset.zero;
  Timer? _zoomBoostTimer;
  AsyncButtonState _clipboardSyncState = AsyncButtonState.idle;
  Timer? _clipboardStateTimer;

  void _scheduleZoomQualitySync(RemoteClientSession session) {
    _zoomBoostTimer?.cancel();
    _zoomBoostTimer = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      if (_viewport.scale >= 1.35 && !session.isZoomBoostActive) {
        session.setZoomBoost(true);
      } else if (_viewport.scale <= 1.15 && session.isZoomBoostActive) {
        session.setZoomBoost(false);
      }
    });
  }

  RemoteDisplayInfo? _resolveActiveDisplay(RemoteClientSession session) {
    if (session.displays.isEmpty) return null;
    for (final d in session.displays) {
      if (d.index == session.currentDisplayIndex) return d;
    }
    return session.displays.first;
  }

  void _stepZoom(RemoteClientSession session, double factor) {
    if (_lastStageSize.isEmpty) return;
    final focal = _lastStageSize.center(Offset.zero);
    setState(() {
      _viewport.zoomAtFocal(
        targetScale: _viewport.scale * factor,
        focalPoint: focal,
        viewportSize: _lastStageSize,
        contentRect: _lastContentRect,
      );
    });
    _scheduleZoomQualitySync(session);
  }

  void _resetOrToggleZoom(RemoteClientSession session) {
    if (_lastStageSize.isEmpty) return;
    setState(() {
      if (_viewport.isZoomed) {
        _viewport.reset();
      } else {
        _viewport.zoomAtFocal(
          targetScale: 2.0,
          focalPoint: _lastStageSize.center(Offset.zero),
          viewportSize: _lastStageSize,
          contentRect: _lastContentRect,
        );
      }
    });
    _scheduleZoomQualitySync(session);
  }

  @override
  void initState() {
    super.initState();
    ensureRef((ref) {
      ref.notifier(remoteProvider).selectActiveSession(widget.initialSessionId);
    });
  }

  @override
  void dispose() {
    _zoomBoostTimer?.cancel();
    _clipboardStateTimer?.cancel();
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

  Future<void> _handleQuickClipboardSync(RemoteClientSession session) async {
    if (_clipboardSyncState != AsyncButtonState.idle) return;
    setState(() => _clipboardSyncState = AsyncButtonState.loading);
    try {
      await _syncClipboardToRemote(session);
      if (!mounted) return;
      setState(() => _clipboardSyncState = AsyncButtonState.done);
      _clipboardStateTimer?.cancel();
      _clipboardStateTimer = Timer(const Duration(milliseconds: 1400), () {
        if (mounted) {
          setState(() => _clipboardSyncState = AsyncButtonState.idle);
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() => _clipboardSyncState = AsyncButtonState.idle);
      }
    }
  }

  ChatMessage? _findActiveTransfer(ChatState chatState) {
    ChatMessage? latest;
    for (final list in chatState.messagesByPeer.values) {
      for (final msg in list) {
        if (msg.status == ChatMessageStatus.sending) {
          if (latest == null || msg.createdAt.isAfter(latest.createdAt)) {
            latest = msg;
          }
        }
      }
    }
    return latest;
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
    final chatState = context.watch(chatProvider);
    final activeTransfer = _findActiveTransfer(chatState);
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
                          Positioned(
                            right: 12,
                            bottom: _trackpadMode ? 62 : 12,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                AnimatedSwitcher(
                                  duration: LinkSendMotion.effectiveDuration(context, LinkSendMotion.medium),
                                  switchInCurve: LinkSendMotion.snappy,
                                  switchOutCurve: Curves.easeOut,
                                  transitionBuilder: (child, animation) => FadeTransition(
                                    opacity: animation,
                                    child: ScaleTransition(
                                      scale: Tween<double>(begin: 0.94, end: 1.0).animate(animation),
                                      alignment: Alignment.bottomRight,
                                      child: child,
                                    ),
                                  ),
                                  child: activeTransfer == null
                                      ? const SizedBox.shrink(key: ValueKey('no_transfer'))
                                      : Padding(
                                          key: ValueKey('transfer_${activeTransfer.id}'),
                                          padding: EdgeInsets.only(bottom: (_toolbarCollapsed && _viewport.isZoomed) ? 8 : 0),
                                          child: _buildBackgroundTransferIsland(context, activeTransfer),
                                        ),
                                ),
                                if (_toolbarCollapsed && _viewport.isZoomed)
                                  _buildZoomResetCapsule(context, session),
                              ],
                            ),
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

    final activeDisplay = _resolveActiveDisplay(session);

    Widget imageCanvas = LayoutBuilder(
      builder: (context, box) {
        final contentRect = RemoteViewportController.computeContentRect(
          viewportSize: box.biggest,
          contentWidth: activeDisplay?.width.toDouble(),
          contentHeight: activeDisplay?.height.toDouble(),
          viewMode: session.viewMode,
        );
        _viewport.clampPan(box.biggest, contentRect);
        _lastStageSize = box.biggest;
        _lastContentRect = contentRect;

        final imageWidget = SizedBox(
          width: box.maxWidth,
          height: box.maxHeight,
          child: Image.memory(
            frameBytes,
            gaplessPlayback: true,
            fit: boxFit,
            filterQuality: _viewport.isZoomed ? FilterQuality.high : FilterQuality.medium,
          ),
        );

        if (_trackpadMode) {
          return RemoteTrackpadLayer(
            session: session,
            viewport: _viewport,
            contentRect: contentRect,
            onViewportChanged: () {
              setState(() {});
              _scheduleZoomQualitySync(session);
            },
            onFocusCanvas: _canvasFocusNode.requestFocus,
            child: imageWidget,
          );
        }

        void seedPinchFromTouchPointers() {
          if (_touchPointers.length < 2) return;
          final pts = _touchPointers.values.toList(growable: false);
          final d = pts[0] - pts[1];
          _lastPinchDist = math.sqrt(d.dx * d.dx + d.dy * d.dy);
          _lastPinchMid = Offset((pts[0].dx + pts[1].dx) / 2.0, (pts[0].dy + pts[1].dy) / 2.0);
        }

        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerSignal: (signal) {
            if (signal is PointerScrollEvent && session.canControl) {
              final norm = _viewport.screenToNormalized(signal.localPosition, contentRect);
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
              final norm = _viewport.screenToNormalized(hover.localPosition, contentRect);
              session.sendMouse(action: 'move', x: norm.dx, y: norm.dy);
            }
          },
          onPointerDown: (down) {
            _canvasFocusNode.requestFocus();
            if (down.kind == PointerDeviceKind.mouse) {
              if (!session.canControl) return;
              final norm = _viewport.screenToNormalized(down.localPosition, contentRect);
              _activeMouseButton = down.buttons == kSecondaryMouseButton
                  ? 'right'
                  : (down.buttons == kMiddleMouseButton ? 'middle' : 'left');
              session.sendMouse(action: 'down', x: norm.dx, y: norm.dy, button: _activeMouseButton);
              return;
            }
            _touchPointers[down.pointer] = down.localPosition;
            if (_touchPointers.length == 1) {
              _multiTouchInGesture = false;
              _panningZoomedCanvas = false;
              _singleTouchStartLocal = down.localPosition;
              _singleTouchLastLocal = down.localPosition;
              _gestureStartNorm = _viewport.screenToNormalized(down.localPosition, contentRect);
              _gestureStartTime = DateTime.now();
            } else {
              _multiTouchInGesture = true;
              _gestureStartNorm = null;
              _panningZoomedCanvas = false;
              seedPinchFromTouchPointers();
            }
          },
          onPointerMove: (move) {
            if (move.kind == PointerDeviceKind.mouse) {
              if (!session.canControl) return;
              final norm = _viewport.screenToNormalized(move.localPosition, contentRect);
              session.sendMouse(action: 'drag', x: norm.dx, y: norm.dy, button: _activeMouseButton);
              return;
            }
            _touchPointers[move.pointer] = move.localPosition;
            if (_touchPointers.length >= 2) {
              final pts = _touchPointers.values.toList(growable: false);
              final d = pts[0] - pts[1];
              final currDist = math.sqrt(d.dx * d.dx + d.dy * d.dy);
              final currMid = Offset((pts[0].dx + pts[1].dx) / 2.0, (pts[0].dy + pts[1].dy) / 2.0);
              if (_lastPinchDist > 1.0 && currDist > 1.0) {
                setState(() {
                  _viewport.zoomAtFocal(
                    targetScale: _viewport.scale * (currDist / _lastPinchDist),
                    focalPoint: currMid,
                    focalDelta: currMid - _lastPinchMid,
                    viewportSize: box.biggest,
                    contentRect: contentRect,
                  );
                });
                _scheduleZoomQualitySync(session);
              }
              _lastPinchDist = currDist;
              _lastPinchMid = currMid;
              return;
            }
            if (_touchPointers.length == 1 && !_multiTouchInGesture) {
              if (_viewport.isZoomed) {
                final startLocal = _singleTouchStartLocal;
                if (startLocal != null && (move.localPosition - startLocal).distance >= 10.0) {
                  _panningZoomedCanvas = true;
                }
                if (_panningZoomedCanvas) {
                  final delta = move.localPosition - (_singleTouchLastLocal ?? move.localPosition);
                  setState(() {
                    _viewport.panBy(delta, box.biggest, contentRect);
                  });
                }
                _singleTouchLastLocal = move.localPosition;
              } else if (!_touchDirectGestureMode && session.canControl) {
                final norm = _viewport.screenToNormalized(move.localPosition, contentRect);
                session.sendMouse(action: 'drag', x: norm.dx, y: norm.dy);
              }
            }
          },
          onPointerUp: (up) {
            if (up.kind == PointerDeviceKind.mouse) {
              if (!session.canControl) return;
              final norm = _viewport.screenToNormalized(up.localPosition, contentRect);
              session.sendMouse(action: 'up', x: norm.dx, y: norm.dy, button: _activeMouseButton);
              _activeMouseButton = 'left';
              return;
            }
            _touchPointers.remove(up.pointer);
            if (_touchPointers.isNotEmpty) {
              if (_touchPointers.length == 2) {
                seedPinchFromTouchPointers();
              }
              return;
            }
            if (_multiTouchInGesture || _panningZoomedCanvas) {
              _multiTouchInGesture = false;
              _panningZoomedCanvas = false;
              _singleTouchStartLocal = null;
              _singleTouchLastLocal = null;
              _gestureStartNorm = null;
              return;
            }
            if (session.canControl && _gestureStartNorm != null) {
              final norm = _viewport.screenToNormalized(up.localPosition, contentRect);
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
            }
            _gestureStartNorm = null;
            _singleTouchStartLocal = null;
            _singleTouchLastLocal = null;
          },
          onPointerCancel: (cancel) {
            if (cancel.kind == PointerDeviceKind.mouse) return;
            _touchPointers.remove(cancel.pointer);
            if (_touchPointers.isEmpty) {
              _multiTouchInGesture = false;
              _panningZoomedCanvas = false;
              _singleTouchStartLocal = null;
              _singleTouchLastLocal = null;
              _gestureStartNorm = null;
            }
          },
          child: ClipRect(
            child: Transform(
              transform: _viewport.matrix,
              alignment: Alignment.topLeft,
              child: imageWidget,
            ),
          ),
        );
      },
    );

    return Focus(
      focusNode: _canvasFocusNode,
      autofocus: true,
      onKeyEvent: (_, ev) => _handleKeyEvent(session, ev),
      child: imageCanvas,
    );
  }

  Widget _buildZoomResetCapsule(BuildContext context, RemoteClientSession session) {
    final theme = Theme.of(context);
    final glass = LinkSendGlassColors.of(context);
    final labelStyle = (theme.textTheme.labelMedium ?? const TextStyle(fontSize: 12)).copyWith(
      fontSize: 12,
      color: Colors.white,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return LinkSendGlassSurface(
      enableBlur: true,
      blurSigma: 22,
      prismRim: true,
      borderRadius: BorderRadius.circular(999),
      color: const Color(0xA60B1220),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.36),
          blurRadius: 14,
          offset: const Offset(0, 4),
        ),
        BoxShadow(
          color: glass.accent.withValues(alpha: 0.16),
          blurRadius: 14,
          spreadRadius: -2,
        ),
      ],
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: () {
            setState(() => _viewport.reset());
            _scheduleZoomQualitySync(session);
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.zoom_out_map_rounded, color: glass.accent, size: 15),
                const SizedBox(width: 5),
                NumberFlowText('${_viewport.scale.toStringAsFixed(1)}x', style: labelStyle),
                Text(' · 复位', style: labelStyle),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBackgroundTransferIsland(BuildContext context, ChatMessage transfer) {
    final theme = Theme.of(context);
    final glass = LinkSendGlassColors.of(context);
    final labelStyle = (theme.textTheme.labelMedium ?? const TextStyle(fontSize: 12)).copyWith(
      fontSize: 12,
      color: Colors.white,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final pct = (transfer.progress.clamp(0.0, 1.0) * 100).round();
    final name = transfer.fileName ?? '文件传输';

    return LinkSendGlassSurface(
      enableBlur: true,
      blurSigma: 22,
      prismRim: true,
      borderRadius: BorderRadius.circular(999),
      color: const Color(0xA60B1220),
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.36),
          blurRadius: 16,
          offset: const Offset(0, 4),
        ),
        BoxShadow(
          color: glass.accent.withValues(alpha: 0.16),
          blurRadius: 16,
          spreadRadius: -2,
        ),
      ],
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          LiquidProgressRing(
            value: transfer.progress,
            size: 32,
            strokeWidth: 3,
            center: const SizedBox.shrink(),
          ),
          const SizedBox(width: 8),
          NumberFlowText(
            '$pct%',
            style: labelStyle.copyWith(color: glass.accent, fontWeight: FontWeight.w700),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 180),
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: labelStyle.copyWith(color: Colors.white.withValues(alpha: 0.92), fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFloatingToolbar(
    BuildContext context,
    RemoteClientSession session,
    BoxConstraints constraints,
  ) {
    final theme = Theme.of(context);
    final glass = LinkSendGlassColors.of(context);
    final isNarrow = constraints.maxWidth < 540;
    final maxBarWidth = (constraints.maxWidth - 12).clamp(150.0, 980.0);
    const btnPad = EdgeInsets.all(6);
    const btnConstraints = BoxConstraints(minWidth: 34, minHeight: 34);
    final baseLabelStyle = (theme.textTheme.labelMedium ?? const TextStyle(fontSize: 12)).copyWith(
      fontSize: 12,
      color: Colors.white,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxBarWidth),
      child: LinkSendGlassSurface(
        enableBlur: true,
        blurSigma: 22,
        prismRim: true,
        borderRadius: BorderRadius.circular(999),
        color: const Color(0xA60B1220),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.38),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
          BoxShadow(
            color: glass.accent.withValues(alpha: 0.18),
            blurRadius: 18,
            spreadRadius: -2,
          ),
        ],
        child: Material(
          color: Colors.transparent,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: isNarrow ? 6 : 10, vertical: 3),
            child: AnimatedSize(
              duration: LinkSendMotion.effectiveDuration(context, LinkSendMotion.layout),
              curve: LinkSendMotion.fluidLayout,
              alignment: Alignment.centerLeft,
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
                      padding: EdgeInsets.symmetric(horizontal: isNarrow ? 3 : 5, vertical: 6),
                      child: const Icon(Icons.drag_indicator_rounded, color: Colors.white60, size: 17),
                    ),
                  ),
                  OnlineStatusDot(
                    online: session.connected,
                    size: 8,
                    borderColor: const Color(0xFF0F172A),
                  ),
                  const SizedBox(width: 6),
                  if (_toolbarCollapsed) ...[
                    NumberFlowText(
                      '${_viewport.scale.toStringAsFixed(1)}x',
                      style: baseLabelStyle.copyWith(
                        color: _viewport.isZoomed ? glass.accent : Colors.white,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      session.effectiveQuality.label,
                      style: baseLabelStyle.copyWith(color: Colors.white70, fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(width: 2),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      padding: btnPad,
                      constraints: btnConstraints,
                      icon: Icon(Icons.unfold_more_rounded, color: glass.accent, size: 18),
                      tooltip: '展开工具栏',
                      onPressed: () => setState(() => _toolbarCollapsed = false),
                    ),
                  ] else ...[
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: isNarrow
                          ? ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 96),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  NumberFlowText(
                                    '${_viewport.scale.toStringAsFixed(1)}x',
                                    style: baseLabelStyle.copyWith(
                                      color: _viewport.isZoomed ? glass.accent : Colors.white,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Flexible(
                                    child: Text(
                                      session.effectiveQuality.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: baseLabelStyle.copyWith(color: Colors.white70, fontWeight: FontWeight.w500),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          : ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 240),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      session.peerAlias,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: baseLabelStyle,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    '${session.effectiveQuality.label} · ${session.currentFps}fps · ${session.latencyMs}ms',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: baseLabelStyle.copyWith(color: Colors.white70, fontWeight: FontWeight.w500),
                                  ),
                                ],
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
                                color: _trackpadMode ? glass.accent : Colors.white,
                                size: 18,
                              ),
                              tooltip: _trackpadMode ? '当前：触控板模式（点击切回触控）' : '当前：触控模式（点击切至触控板）',
                              onPressed: () {
                                setState(() => _trackpadMode = !_trackpadMode);
                                context.showSnackBar(_trackpadMode ? '已切换至笔记本触控板模式' : '已切换至直接触控模式');
                              },
                            ),
                            AsyncStateButton(
                              state: _clipboardSyncState,
                              idleIcon: Icons.content_paste_go_rounded,
                              tooltip: '发送本机剪贴板',
                              loadingLabel: '正在同步剪贴板',
                              doneLabel: '已同步剪贴板',
                              color: Colors.white,
                              doneColor: glass.onlineEmerald,
                              minWidth: 34,
                              minHeight: 34,
                              onPressed: () => unawaited(_handleQuickClipboardSync(session)),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              padding: btnPad,
                              constraints: btnConstraints,
                              icon: Icon(
                                Icons.zoom_out_rounded,
                                color: _viewport.isZoomed ? Colors.white : Colors.white38,
                                size: 18,
                              ),
                              tooltip: '缩小画面',
                              onPressed: _viewport.isZoomed ? () => _stepZoom(session, 1 / 1.4) : null,
                            ),
                            InkWell(
                              borderRadius: BorderRadius.circular(10),
                              onTap: () => _resetOrToggleZoom(session),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 6),
                                child: NumberFlowText(
                                  '${_viewport.scale.toStringAsFixed(1)}x',
                                  style: baseLabelStyle.copyWith(
                                    color: _viewport.isZoomed ? glass.accent : Colors.white70,
                                  ),
                                ),
                              ),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              padding: btnPad,
                              constraints: btnConstraints,
                              icon: Icon(
                                Icons.zoom_in_rounded,
                                color: _viewport.scale < RemoteViewportController.maxScale - 0.01 ? Colors.white : Colors.white38,
                                size: 18,
                              ),
                              tooltip: '放大画面',
                              onPressed: _viewport.scale < RemoteViewportController.maxScale - 0.01 ? () => _stepZoom(session, 1.4) : null,
                            ),
                        if (session.displays.length > 1)
                          PopupMenuButton<int>(
                            tooltip: '切换显示器',
                            padding: btnPad,
                            constraints: btnConstraints,
                            icon: const Icon(Icons.monitor_rounded, color: Colors.white, size: 18),
                            onSelected: (index) {
                              setState(() => _viewport.reset());
                              _scheduleZoomQualitySync(session);
                              session.setDisplay(index);
                            },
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
                          icon: Icon(
                            Icons.hd_outlined,
                            color: session.effectiveQuality == RemoteQualityPreset.original ? const Color(0xFF38BDF8) : Colors.white,
                            size: 18,
                          ),
                          onSelected: session.setQuality,
                          itemBuilder: (_) => RemoteQualityPreset.values
                              .map(
                                (q) => CheckedPopupMenuItem<RemoteQualityPreset>(
                                  value: q,
                                  checked: q == session.quality,
                                  child: Text(
                                    q == RemoteQualityPreset.original
                                        ? '${q.label} (原生不降分辨率 · ${q.fps} FPS)'
                                        : '${q.label} (${q.maxWidth}px · ${q.fps} FPS)',
                                  ),
                                ),
                              )
                              .toList(),
                        ),
                        PopupMenuButton<RemoteViewMode>(
                          tooltip: '视图缩放模式',
                          padding: btnPad,
                          constraints: btnConstraints,
                          icon: const Icon(Icons.aspect_ratio_rounded, color: Colors.white, size: 18),
                          onSelected: (mode) {
                            setState(() => _viewport.reset());
                            _scheduleZoomQualitySync(session);
                            session.setViewMode(mode);
                          },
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
