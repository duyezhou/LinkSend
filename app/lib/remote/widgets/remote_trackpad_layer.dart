import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:localsend_app/remote/remote_client.dart';

enum TrackpadActionType {
  move,
  leftClick,
  rightClick,
  leftDown,
  leftUp,
  scroll,
}

class TrackpadAction {
  final TrackpadActionType type;
  final double x;
  final double y;
  final double deltaY;

  const TrackpadAction({
    required this.type,
    required this.x,
    required this.y,
    this.deltaY = 0.0,
  });

  @override
  String toString() => 'TrackpadAction($type, x=${x.toStringAsFixed(3)}, y=${y.toStringAsFixed(3)}, dy=${deltaY.toStringAsFixed(1)})';
}

class _ActivePointer {
  double startX;
  double startY;
  double lastX;
  double lastY;
  double maxDistanceSq;

  _ActivePointer(this.startX, this.startY)
      : lastX = startX,
        lastY = startY,
        maxDistanceSq = 0.0;
}

/// Pure-Dart state machine converting touch pointers into laptop-like trackpad actions:
/// - 1-finger move -> relative cursor movement clamped to [0.0, 1.0]
/// - 1-finger tap -> left click
/// - 2-finger tap -> right click
/// - 2-finger vertical drag (past deadzone) -> mouse wheel scroll
/// - Double-tap & hold drag -> left button down + relative move + left button up
class TrackpadGestureEngine {
  final double sensitivity;
  final double scrollThresholdPx;
  final double tapMoveThresholdPx;
  final Duration tapMaxDuration;
  final Duration doubleTapWindow;
  final double scrollStepScale;

  double cursorX;
  double cursorY;

  final Map<int, _ActivePointer> _pointers = {};
  DateTime? _gestureStartTime;
  int _maxPointersInGesture = 0;
  bool _twoFingerScrolling = false;
  double _accumulatedScrollDy = 0.0;
  bool _movedBeyondTap = false;

  DateTime? _lastSingleTapTime;
  bool _armedDoubleTapDrag = false;
  bool _isDraggingLeft = false;

  TrackpadGestureEngine({
    this.sensitivity = 1.6,
    this.scrollThresholdPx = 14.0,
    this.tapMoveThresholdPx = 10.0,
    this.tapMaxDuration = const Duration(milliseconds: 260),
    this.doubleTapWindow = const Duration(milliseconds: 320),
    this.scrollStepScale = 1.8,
    this.cursorX = 0.5,
    this.cursorY = 0.5,
  });

  bool get isDraggingLeft => _isDraggingLeft;
  bool get isTwoFingerScrolling => _twoFingerScrolling;

  void syncCursor(double normX, double normY) {
    cursorX = normX.clamp(0.0, 1.0);
    cursorY = normY.clamp(0.0, 1.0);
  }

  List<TrackpadAction> onPointerDown({
    required int pointerId,
    required double x,
    required double y,
    required DateTime now,
  }) {
    final actions = <TrackpadAction>[];
    if (_pointers.isEmpty) {
      _gestureStartTime = now;
      _maxPointersInGesture = 0;
      _twoFingerScrolling = false;
      _accumulatedScrollDy = 0.0;
      _movedBeyondTap = false;
      _armedDoubleTapDrag = _lastSingleTapTime != null && now.difference(_lastSingleTapTime!) <= doubleTapWindow;
    } else {
      // Multi-finger cancels double-tap-drag arming.
      _armedDoubleTapDrag = false;
    }

    _pointers[pointerId] = _ActivePointer(x, y);
    if (_pointers.length > _maxPointersInGesture) {
      _maxPointersInGesture = _pointers.length;
    }
    return actions;
  }

  List<TrackpadAction> onPointerMove({
    required int pointerId,
    required double x,
    required double y,
    required double viewportWidth,
    required double viewportHeight,
    required DateTime now,
  }) {
    final ptr = _pointers[pointerId];
    if (ptr == null) return const [];

    final dx = x - ptr.lastX;
    final dy = y - ptr.lastY;
    ptr.lastX = x;
    ptr.lastY = y;

    final distFromStartSq = (x - ptr.startX) * (x - ptr.startX) + (y - ptr.startY) * (y - ptr.startY);
    if (distFromStartSq > ptr.maxDistanceSq) {
      ptr.maxDistanceSq = distFromStartSq;
    }
    if (distFromStartSq > tapMoveThresholdPx * tapMoveThresholdPx) {
      _movedBeyondTap = true;
    }

    final actions = <TrackpadAction>[];

    if (_pointers.length == 2) {
      // Average incremental Y motion across two active pointers.
      final avgDy = dy / 2.0;
      _accumulatedScrollDy += avgDy;
      if (!_twoFingerScrolling) {
        if (_accumulatedScrollDy.abs() >= scrollThresholdPx) {
          _twoFingerScrolling = true;
          final scrollDelta = _accumulatedScrollDy * scrollStepScale;
          _accumulatedScrollDy = 0.0;
          actions.add(
            TrackpadAction(
              type: TrackpadActionType.scroll,
              x: cursorX,
              y: cursorY,
              deltaY: scrollDelta,
            ),
          );
        }
      } else if (avgDy.abs() > 0.01) {
        actions.add(
          TrackpadAction(
            type: TrackpadActionType.scroll,
            x: cursorX,
            y: cursorY,
            deltaY: avgDy * scrollStepScale,
          ),
        );
      }
      return actions;
    }

    if (_pointers.length == 1 && _maxPointersInGesture == 1) {
      if (_armedDoubleTapDrag && !_isDraggingLeft) {
        final heldLongEnough = _gestureStartTime != null && now.difference(_gestureStartTime!).inMilliseconds >= 120;
        if (distFromStartSq >= 16.0 || heldLongEnough) {
          _isDraggingLeft = true;
          _armedDoubleTapDrag = false;
          _movedBeyondTap = true;
          actions.add(
            TrackpadAction(
              type: TrackpadActionType.leftDown,
              x: cursorX,
              y: cursorY,
            ),
          );
        }
      }

      if (viewportWidth > 0 && viewportHeight > 0 && (dx != 0.0 || dy != 0.0)) {
        final nextX = (cursorX + (dx / viewportWidth) * sensitivity).clamp(0.0, 1.0);
        final nextY = (cursorY + (dy / viewportHeight) * sensitivity).clamp(0.0, 1.0);
        if (nextX != cursorX || nextY != cursorY) {
          cursorX = nextX;
          cursorY = nextY;
          actions.add(
            TrackpadAction(
              type: TrackpadActionType.move,
              x: cursorX,
              y: cursorY,
            ),
          );
        }
      }
    }

    return actions;
  }

  List<TrackpadAction> onPointerUp({
    required int pointerId,
    required DateTime now,
  }) {
    _pointers.remove(pointerId);
    if (_pointers.isNotEmpty) {
      return const [];
    }

    final actions = <TrackpadAction>[];
    final start = _gestureStartTime;
    final elapsed = start != null ? now.difference(start) : Duration.zero;

    if (_isDraggingLeft) {
      _isDraggingLeft = false;
      _armedDoubleTapDrag = false;
      _lastSingleTapTime = null;
      actions.add(
        TrackpadAction(
          type: TrackpadActionType.leftUp,
          x: cursorX,
          y: cursorY,
        ),
      );
    } else if (_maxPointersInGesture == 1 && !_movedBeyondTap && elapsed <= tapMaxDuration) {
      _lastSingleTapTime = now;
      actions.add(
        TrackpadAction(
          type: TrackpadActionType.leftClick,
          x: cursorX,
          y: cursorY,
        ),
      );
    } else if (_maxPointersInGesture == 2 &&
        !_twoFingerScrolling &&
        !_movedBeyondTap &&
        elapsed <= tapMaxDuration + const Duration(milliseconds: 80)) {
      _lastSingleTapTime = null;
      actions.add(
        TrackpadAction(
          type: TrackpadActionType.rightClick,
          x: cursorX,
          y: cursorY,
        ),
      );
    }

    _resetGestureState();
    return actions;
  }

  List<TrackpadAction> onPointerCancel({required int pointerId}) {
    _pointers.remove(pointerId);
    final actions = <TrackpadAction>[];
    if (_pointers.isEmpty) {
      if (_isDraggingLeft) {
        _isDraggingLeft = false;
        actions.add(
          TrackpadAction(
            type: TrackpadActionType.leftUp,
            x: cursorX,
            y: cursorY,
          ),
        );
      }
      _resetGestureState();
    }
    return actions;
  }

  void _resetGestureState() {
    _gestureStartTime = null;
    _maxPointersInGesture = 0;
    _twoFingerScrolling = false;
    _accumulatedScrollDy = 0.0;
    _movedBeyondTap = false;
    _armedDoubleTapDrag = false;
  }
}

class RemoteTrackpadLayer extends StatefulWidget {
  final RemoteClientSession session;
  final Widget child;
  final VoidCallback onFocusCanvas;

  const RemoteTrackpadLayer({
    required this.session,
    required this.child,
    required this.onFocusCanvas,
    super.key,
  });

  @override
  State<RemoteTrackpadLayer> createState() => _RemoteTrackpadLayerState();
}

class _RemoteTrackpadLayerState extends State<RemoteTrackpadLayer> {
  final TrackpadGestureEngine _engine = TrackpadGestureEngine();
  bool _shortcutBarExpanded = true;
  String _activeMouseButton = 'left';

  void _dispatchActions(List<TrackpadAction> actions) {
    if (!widget.session.canControl || actions.isEmpty) return;
    for (final act in actions) {
      switch (act.type) {
        case TrackpadActionType.move:
          widget.session.sendMouse(action: 'move', x: act.x, y: act.y);
        case TrackpadActionType.leftClick:
          widget.session.sendMouse(action: 'click', x: act.x, y: act.y, button: 'left');
        case TrackpadActionType.rightClick:
          widget.session.sendMouse(action: 'click', x: act.x, y: act.y, button: 'right');
        case TrackpadActionType.leftDown:
          widget.session.sendMouse(action: 'down', x: act.x, y: act.y, button: 'left');
        case TrackpadActionType.leftUp:
          widget.session.sendMouse(action: 'up', x: act.x, y: act.y, button: 'left');
        case TrackpadActionType.scroll:
          widget.session.sendMouse(action: 'scroll', x: act.x, y: act.y, deltaY: act.deltaY);
      }
    }
    setState(() {});
  }

  void _sendSingleKey(String key) {
    if (!widget.session.canControl) return;
    widget.session.sendKey(key: key, down: true);
    widget.session.sendKey(key: key, down: false);
  }

  void _sendCtrlCombo(String key) {
    if (!widget.session.canControl) return;
    widget.session.sendKey(key: 'Control', down: true);
    widget.session.sendKey(key: key, down: true, modifiers: const ['ctrl']);
    widget.session.sendKey(key: key, down: false, modifiers: const ['ctrl']);
    widget.session.sendKey(key: 'Control', down: false);
  }

  Offset _normFromLocal(Offset local, Size size) {
    return Offset(
      (local.dx / (size.width <= 0 ? 1 : size.width)).clamp(0.0, 1.0),
      (local.dy / (size.height <= 0 ? 1 : size.height)).clamp(0.0, 1.0),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        return Stack(
          children: [
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerSignal: (signal) {
                  if (signal is PointerScrollEvent && widget.session.canControl) {
                    final norm = _normFromLocal(signal.localPosition, size);
                    _engine.syncCursor(norm.dx, norm.dy);
                    widget.session.sendMouse(
                      action: 'scroll',
                      x: norm.dx,
                      y: norm.dy,
                      deltaX: signal.scrollDelta.dx,
                      deltaY: -signal.scrollDelta.dy,
                    );
                  }
                },
                onPointerHover: (hover) {
                  if (hover.kind == PointerDeviceKind.mouse && widget.session.canControl) {
                    final norm = _normFromLocal(hover.localPosition, size);
                    _engine.syncCursor(norm.dx, norm.dy);
                    widget.session.sendMouse(action: 'move', x: norm.dx, y: norm.dy);
                    setState(() {});
                  }
                },
                onPointerDown: (down) {
                  widget.onFocusCanvas();
                  if (!widget.session.canControl) return;
                  if (down.kind == PointerDeviceKind.mouse) {
                    final norm = _normFromLocal(down.localPosition, size);
                    _engine.syncCursor(norm.dx, norm.dy);
                    _activeMouseButton = down.buttons == kSecondaryMouseButton
                        ? 'right'
                        : (down.buttons == kMiddleMouseButton ? 'middle' : 'left');
                    widget.session.sendMouse(action: 'down', x: norm.dx, y: norm.dy, button: _activeMouseButton);
                    setState(() {});
                    return;
                  }
                  _dispatchActions(
                    _engine.onPointerDown(
                      pointerId: down.pointer,
                      x: down.localPosition.dx,
                      y: down.localPosition.dy,
                      now: DateTime.now(),
                    ),
                  );
                },
                onPointerMove: (move) {
                  if (!widget.session.canControl) return;
                  if (move.kind == PointerDeviceKind.mouse) {
                    final norm = _normFromLocal(move.localPosition, size);
                    _engine.syncCursor(norm.dx, norm.dy);
                    widget.session.sendMouse(action: 'drag', x: norm.dx, y: norm.dy, button: _activeMouseButton);
                    setState(() {});
                    return;
                  }
                  _dispatchActions(
                    _engine.onPointerMove(
                      pointerId: move.pointer,
                      x: move.localPosition.dx,
                      y: move.localPosition.dy,
                      viewportWidth: size.width,
                      viewportHeight: size.height,
                      now: DateTime.now(),
                    ),
                  );
                },
                onPointerUp: (up) {
                  if (!widget.session.canControl) return;
                  if (up.kind == PointerDeviceKind.mouse) {
                    final norm = _normFromLocal(up.localPosition, size);
                    _engine.syncCursor(norm.dx, norm.dy);
                    widget.session.sendMouse(action: 'up', x: norm.dx, y: norm.dy, button: _activeMouseButton);
                    _activeMouseButton = 'left';
                    setState(() {});
                    return;
                  }
                  _dispatchActions(
                    _engine.onPointerUp(
                      pointerId: up.pointer,
                      now: DateTime.now(),
                    ),
                  );
                },
                onPointerCancel: (cancel) {
                  if (cancel.kind == PointerDeviceKind.mouse) return;
                  _dispatchActions(_engine.onPointerCancel(pointerId: cancel.pointer));
                },
                child: widget.child,
              ),
            ),
            // Virtual cursor indicator
            Positioned(
              left: (_engine.cursorX * size.width - 10).clamp(0.0, (size.width - 20).clamp(0.0, double.infinity)),
              top: (_engine.cursorY * size.height - 10).clamp(0.0, (size.height - 20).clamp(0.0, double.infinity)),
              child: IgnorePointer(
                child: Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _engine.isDraggingLeft
                        ? Colors.lightBlueAccent.withValues(alpha: 0.45)
                        : Colors.white.withValues(alpha: 0.25),
                    border: Border.all(
                      color: _engine.isDraggingLeft ? Colors.lightBlueAccent : Colors.white,
                      width: 2,
                    ),
                    boxShadow: const [
                      BoxShadow(color: Colors.black54, blurRadius: 4),
                    ],
                  ),
                ),
              ),
            ),
            // Collapsible bottom shortcut key strip
            Positioned(
              left: 10,
              right: 10,
              bottom: 10,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: _shortcutBarExpanded ? _buildShortcutBar() : _buildCollapsedShortcutPill(),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildCollapsedShortcutPill() {
    return Material(
      color: const Color(0xCC1E293B),
      borderRadius: BorderRadius.circular(18),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: () => setState(() => _shortcutBarExpanded = true),
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.keyboard_arrow_up_rounded, color: Colors.lightBlueAccent, size: 16),
              SizedBox(width: 4),
              Text('快捷键栏', style: TextStyle(color: Colors.white70, fontSize: 12)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildShortcutBar() {
    return Material(
      color: const Color(0xE00F172A),
      borderRadius: BorderRadius.circular(14),
      elevation: 6,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _shortcutChip('Esc', () => _sendSingleKey('Escape')),
              _shortcutChip('Tab', () => _sendSingleKey('Tab')),
              _shortcutChip('Ctrl+C', () => _sendCtrlCombo('c')),
              _shortcutChip('Ctrl+V', () => _sendCtrlCombo('v')),
              _shortcutChip('Win+D', () => widget.session.sendSystemAction('showDesktop')),
              _shortcutChip('Alt+Tab', () => widget.session.sendSystemAction('altTab')),
              const SizedBox(width: 4),
              IconButton(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.all(4),
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                tooltip: '收起快捷键栏',
                icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white70, size: 18),
                onPressed: () => setState(() => _shortcutBarExpanded = false),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _shortcutChip(String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: ActionChip(
        visualDensity: VisualDensity.compact,
        backgroundColor: const Color(0xFF1E293B),
        side: const BorderSide(color: Color(0xFF334155)),
        label: Text(
          label,
          style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w500),
        ),
        onPressed: onTap,
      ),
    );
  }
}
