import 'package:flutter/painting.dart';
import 'package:localsend_app/remote/remote_models.dart';
import 'package:localsend_app/remote/remote_viewport.dart';
import 'package:test/test.dart';

void main() {
  group('RemoteViewportController', () {
    test('computeContentRect handles fit letterboxing, stretch, and original', () {
      // Portrait phone (400x800) viewing 16:9 desktop (1920x1080) -> height 225 centered vertically
      final fitRect = RemoteViewportController.computeContentRect(
        viewportSize: const Size(400, 800),
        contentWidth: 1920,
        contentHeight: 1080,
        viewMode: RemoteViewMode.fit,
      );
      expect(fitRect.left, closeTo(0.0, 1e-4));
      expect(fitRect.width, closeTo(400.0, 1e-4));
      expect(fitRect.height, closeTo(225.0, 1e-4));
      expect(fitRect.top, closeTo(287.5, 1e-4));

      // Stretch ignores aspect ratio
      final stretchRect = RemoteViewportController.computeContentRect(
        viewportSize: const Size(400, 800),
        contentWidth: 1920,
        contentHeight: 1080,
        viewMode: RemoteViewMode.stretch,
      );
      expect(stretchRect, const Rect.fromLTWH(0, 0, 400, 800));

      // Original (scaleDown) does not upscale small content
      final originalRect = RemoteViewportController.computeContentRect(
        viewportSize: const Size(1000, 800),
        contentWidth: 640,
        contentHeight: 480,
        viewMode: RemoteViewMode.original,
      );
      expect(originalRect, const Rect.fromLTWH(180, 160, 640, 480));
    });

    test('screenToNormalized and normalizedToScreen round-trip accurately with letterboxing and zoom', () {
      const viewportSize = Size(400, 800);
      final contentRect = RemoteViewportController.computeContentRect(
        viewportSize: viewportSize,
        contentWidth: 1920,
        contentHeight: 1080,
        viewMode: RemoteViewMode.fit,
      );
      final controller = RemoteViewportController();

      // Clicking inside top letterbox clamps to y=0.0
      final topClamp = controller.screenToNormalized(const Offset(200, 100), contentRect);
      expect(topClamp.dx, closeTo(0.5, 1e-4));
      expect(topClamp.dy, closeTo(0.0, 1e-4));

      // Zoom in 3x around center-right point
      controller.zoomAtFocal(
        targetScale: 3.0,
        focalPoint: const Offset(300, 400),
        viewportSize: viewportSize,
        contentRect: contentRect,
      );

      const originalNorm = Offset(0.75, 0.25);
      final screen = controller.normalizedToScreen(originalNorm.dx, originalNorm.dy, contentRect);
      final roundTrip = controller.screenToNormalized(screen, contentRect);
      expect(roundTrip.dx, closeTo(originalNorm.dx, 1e-4));
      expect(roundTrip.dy, closeTo(originalNorm.dy, 1e-4));
    });

    test('zoomAtFocal preserves focal point and clamps scale and pan boundaries', () {
      const viewportSize = Size(400, 800);
      final contentRect = RemoteViewportController.computeContentRect(
        viewportSize: viewportSize,
        contentWidth: 1920,
        contentHeight: 1080,
        viewMode: RemoteViewMode.fit,
      );
      final controller = RemoteViewportController();

      const focal = Offset(200, 400);
      final normBefore = controller.screenToNormalized(focal, contentRect);

      controller.zoomAtFocal(
        targetScale: 3.0,
        focalPoint: focal,
        viewportSize: viewportSize,
        contentRect: contentRect,
      );
      expect(controller.scale, closeTo(3.0, 1e-4));
      final normAfter = controller.screenToNormalized(focal, contentRect);
      expect(normAfter.dx, closeTo(normBefore.dx, 1e-4));
      expect(normAfter.dy, closeTo(normBefore.dy, 1e-4));

      // Over-panning clamps scaled left edge <= 0 and right edge >= viewport width
      controller.panBy(const Offset(5000, 5000), viewportSize, contentRect);
      final topLeft = controller.normalizedToScreen(0.0, 0.0, contentRect);
      expect(topLeft.dx, closeTo(0.0, 1e-4));
      // Scaled height is 225 * 3 = 675 < 800, so vertically centered
      expect(topLeft.dy, closeTo((800 - 675) / 2.0, 1e-4));

      // Zoom out below minScale resets to 1.0 and zero pan
      controller.zoomAtFocal(
        targetScale: 0.5,
        focalPoint: focal,
        viewportSize: viewportSize,
        contentRect: contentRect,
      );
      expect(controller.scale, 1.0);
      expect(controller.pan, Offset.zero);
    });

    test('ensureNormalizedPointVisible pans zoomed viewport to keep cursor inside margin', () {
      const viewportSize = Size(400, 800);
      final contentRect = RemoteViewportController.computeContentRect(
        viewportSize: viewportSize,
        contentWidth: 1920,
        contentHeight: 1080,
        viewMode: RemoteViewMode.fit,
      );
      final controller = RemoteViewportController();
      controller.zoomAtFocal(
        targetScale: 4.0,
        focalPoint: const Offset(200, 400),
        viewportSize: viewportSize,
        contentRect: contentRect,
      );

      // Far-right cursor is off-screen before auto-follow
      final before = controller.normalizedToScreen(0.95, 0.5, contentRect);
      expect(before.dx, greaterThan(viewportSize.width));

      controller.ensureNormalizedPointVisible(
        normX: 0.95,
        normY: 0.5,
        viewportSize: viewportSize,
        contentRect: contentRect,
        marginPx: 48.0,
      );

      final after = controller.normalizedToScreen(0.95, 0.5, contentRect);
      expect(after.dx, closeTo(viewportSize.width - 48.0, 1e-4));
    });
  });
}
