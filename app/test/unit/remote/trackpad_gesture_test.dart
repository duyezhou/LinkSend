import 'package:localsend_app/remote/widgets/remote_trackpad_layer.dart';
import 'package:test/test.dart';

void main() {
  group('TrackpadGestureEngine', () {
    test('relative single-finger delta scales with sensitivity and clamps to [0.0, 1.0]', () {
      final engine = TrackpadGestureEngine(sensitivity: 2.0, cursorX: 0.5, cursorY: 0.5);
      final t0 = DateTime(2026, 12, 9, 10, 0, 0);

      engine.onPointerDown(pointerId: 1, x: 100, y: 100, now: t0);
      final move1 = engine.onPointerMove(
        pointerId: 1,
        x: 150, // +50 / 200 * 2.0 = +0.5 -> 1.0
        y: 50, // -50 / 200 * 2.0 = -0.5 -> 0.0
        viewportWidth: 200,
        viewportHeight: 200,
        now: t0.add(const Duration(milliseconds: 20)),
      );

      expect(move1, hasLength(1));
      expect(move1.first.type, TrackpadActionType.move);
      expect(engine.cursorX, closeTo(1.0, 1e-6));
      expect(engine.cursorY, closeTo(0.0, 1e-6));

      // Moving further beyond boundary stays clamped at [0.0, 1.0].
      final moveClamped = engine.onPointerMove(
        pointerId: 1,
        x: 250,
        y: -50,
        viewportWidth: 200,
        viewportHeight: 200,
        now: t0.add(const Duration(milliseconds: 40)),
      );
      expect(moveClamped, isEmpty);
      expect(engine.cursorX, 1.0);
      expect(engine.cursorY, 0.0);

      // Move back inward and down past bottom bound.
      final moveBottom = engine.onPointerMove(
        pointerId: 1,
        x: 100, // -150 / 200 * 2.0 = -1.5 -> clamped to 0.0
        y: 350, // +400 / 200 * 2.0 = +4.0 -> clamped to 1.0
        viewportWidth: 200,
        viewportHeight: 200,
        now: t0.add(const Duration(milliseconds: 60)),
      );
      expect(moveBottom, hasLength(1));
      expect(engine.cursorX, 0.0);
      expect(engine.cursorY, 1.0);
    });

    test('single-finger quick tap emits leftClick while long drag does not', () {
      final engine = TrackpadGestureEngine();
      final t0 = DateTime(2026, 12, 9, 10, 0, 0);

      engine.onPointerDown(pointerId: 1, x: 50, y: 50, now: t0);
      final up = engine.onPointerUp(pointerId: 1, now: t0.add(const Duration(milliseconds: 80)));
      expect(up, hasLength(1));
      expect(up.first.type, TrackpadActionType.leftClick);

      // Now move past tap threshold -> no click on up.
      final t1 = t0.add(const Duration(seconds: 2));
      engine.onPointerDown(pointerId: 2, x: 50, y: 50, now: t1);
      engine.onPointerMove(
        pointerId: 2,
        x: 90,
        y: 50,
        viewportWidth: 400,
        viewportHeight: 400,
        now: t1.add(const Duration(milliseconds: 30)),
      );
      final upAfterMove = engine.onPointerUp(pointerId: 2, now: t1.add(const Duration(milliseconds: 90)));
      expect(upAfterMove, isEmpty);
    });

    test('two-finger tap emits rightClick without misfiring scroll', () {
      final engine = TrackpadGestureEngine(scrollThresholdPx: 14.0);
      final t0 = DateTime(2026, 12, 9, 10, 0, 0);

      engine.onPointerDown(pointerId: 1, x: 100, y: 100, now: t0);
      engine.onPointerDown(pointerId: 2, x: 140, y: 100, now: t0.add(const Duration(milliseconds: 15)));

      // Small hand jitter below threshold should NOT trigger scroll.
      final jitter = engine.onPointerMove(
        pointerId: 1,
        x: 100,
        y: 104,
        viewportWidth: 400,
        viewportHeight: 400,
        now: t0.add(const Duration(milliseconds: 40)),
      );
      expect(jitter, isEmpty);
      expect(engine.isTwoFingerScrolling, isFalse);

      expect(engine.onPointerUp(pointerId: 1, now: t0.add(const Duration(milliseconds: 90))), isEmpty);
      final finalUp = engine.onPointerUp(pointerId: 2, now: t0.add(const Duration(milliseconds: 100)));
      expect(finalUp, hasLength(1));
      expect(finalUp.first.type, TrackpadActionType.rightClick);
    });

    test('two-finger vertical scroll respects anti-misfire threshold and suppresses rightClick', () {
      final engine = TrackpadGestureEngine(scrollThresholdPx: 14.0, scrollStepScale: 2.0);
      final t0 = DateTime(2026, 12, 9, 10, 0, 0);

      engine.onPointerDown(pointerId: 1, x: 100, y: 100, now: t0);
      engine.onPointerDown(pointerId: 2, x: 140, y: 100, now: t0.add(const Duration(milliseconds: 10)));

      // Average dy = +5 < 14 -> no scroll yet.
      expect(
        engine.onPointerMove(
          pointerId: 1,
          x: 100,
          y: 110,
          viewportWidth: 400,
          viewportHeight: 400,
          now: t0.add(const Duration(milliseconds: 30)),
        ),
        isEmpty,
      );
      expect(engine.isTwoFingerScrolling, isFalse);

      // Second pointer catches up (+20 => avg +10, cumulative +15 >= 14) -> scroll fires!
      final scrollActions = engine.onPointerMove(
        pointerId: 2,
        x: 140,
        y: 120,
        viewportWidth: 400,
        viewportHeight: 400,
        now: t0.add(const Duration(milliseconds: 45)),
      );
      expect(scrollActions, hasLength(1));
      expect(scrollActions.first.type, TrackpadActionType.scroll);
      expect(scrollActions.first.deltaY, closeTo(30.0, 1e-6));
      expect(engine.isTwoFingerScrolling, isTrue);

      // Releasing after scroll must NOT emit rightClick.
      engine.onPointerUp(pointerId: 1, now: t0.add(const Duration(milliseconds: 80)));
      final up = engine.onPointerUp(pointerId: 2, now: t0.add(const Duration(milliseconds: 90)));
      expect(up, isEmpty);
    });

    test('double-tap-and-hold drag emits leftDown, relative moves, and leftUp', () {
      final engine = TrackpadGestureEngine();
      final t0 = DateTime(2026, 12, 9, 10, 0, 0);

      // First tap
      engine.onPointerDown(pointerId: 1, x: 100, y: 100, now: t0);
      final tap1 = engine.onPointerUp(pointerId: 1, now: t0.add(const Duration(milliseconds: 60)));
      expect(tap1.single.type, TrackpadActionType.leftClick);

      // Second tap within window, then move -> leftDown + move
      final t2 = t0.add(const Duration(milliseconds: 180));
      engine.onPointerDown(pointerId: 2, x: 100, y: 100, now: t2);
      final dragStart = engine.onPointerMove(
        pointerId: 2,
        x: 120,
        y: 110,
        viewportWidth: 400,
        viewportHeight: 400,
        now: t2.add(const Duration(milliseconds: 30)),
      );
      expect(dragStart.map((a) => a.type).toList(), [
        TrackpadActionType.leftDown,
        TrackpadActionType.move,
      ]);
      expect(engine.isDraggingLeft, isTrue);

      // Release -> leftUp
      final dragEnd = engine.onPointerUp(pointerId: 2, now: t2.add(const Duration(milliseconds: 200)));
      expect(dragEnd, hasLength(1));
      expect(dragEnd.first.type, TrackpadActionType.leftUp);
      expect(engine.isDraggingLeft, isFalse);
    });

    test('two-finger pinch emits pinchZoom and suppresses rightClick and scroll', () {
      final engine = TrackpadGestureEngine(pinchThresholdPx: 20.0);
      final t0 = DateTime(2026, 12, 30, 12, 0, 0);

      engine.onPointerDown(pointerId: 1, x: 100, y: 200, now: t0);
      engine.onPointerDown(pointerId: 2, x: 200, y: 200, now: t0.add(const Duration(milliseconds: 10)));

      // Spread fingers apart from distance 100 -> 150 (delta +50 >= 20)
      final pinchActions = engine.onPointerMove(
        pointerId: 2,
        x: 250,
        y: 200,
        viewportWidth: 400,
        viewportHeight: 800,
        now: t0.add(const Duration(milliseconds: 30)),
      );
      expect(pinchActions, hasLength(1));
      expect(pinchActions.first.type, TrackpadActionType.pinchZoom);
      expect(pinchActions.first.scaleDelta, closeTo(1.5, 1e-4));
      expect(pinchActions.first.focalX, closeTo(175.0, 1e-4));
      expect(pinchActions.first.focalY, closeTo(200.0, 1e-4));
      expect(engine.isTwoFingerPinching, isTrue);

      // Vertical move while pinching continues pinching instead of scrolling
      final morePinch = engine.onPointerMove(
        pointerId: 1,
        x: 80,
        y: 240,
        viewportWidth: 400,
        viewportHeight: 800,
        now: t0.add(const Duration(milliseconds: 60)),
      );
      expect(morePinch.every((a) => a.type == TrackpadActionType.pinchZoom), isTrue);

      // Lifting both fingers must not trigger rightClick
      engine.onPointerUp(pointerId: 1, now: t0.add(const Duration(milliseconds: 90)));
      final up = engine.onPointerUp(pointerId: 2, now: t0.add(const Duration(milliseconds: 100)));
      expect(up, isEmpty);
    });

    test('single-finger cursor sensitivity scales down smoothly when zoomed in', () {
      final engine1x = TrackpadGestureEngine(sensitivity: 1.6, cursorX: 0.5, cursorY: 0.5);
      final engine4x = TrackpadGestureEngine(sensitivity: 1.6, cursorX: 0.5, cursorY: 0.5);
      final t0 = DateTime(2026, 12, 30, 12, 0, 0);

      engine1x.onPointerDown(pointerId: 1, x: 100, y: 100, now: t0);
      engine1x.onPointerMove(
        pointerId: 1,
        x: 150,
        y: 100,
        viewportWidth: 400,
        viewportHeight: 800,
        now: t0.add(const Duration(milliseconds: 20)),
        zoomScale: 1.0,
      );

      engine4x.onPointerDown(pointerId: 1, x: 100, y: 100, now: t0);
      engine4x.onPointerMove(
        pointerId: 1,
        x: 150,
        y: 100,
        viewportWidth: 400,
        viewportHeight: 800,
        now: t0.add(const Duration(milliseconds: 20)),
        zoomScale: 4.0,
      );

      final delta1x = engine1x.cursorX - 0.5;
      final delta4x = engine4x.cursorX - 0.5;
      expect(delta4x, closeTo(delta1x / 2.0, 1e-6));
    });
  });
}
