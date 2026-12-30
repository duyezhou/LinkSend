import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:localsend_app/remote/remote_models.dart';

/// Pure-Dart viewport transform controller for remote desktop zoom, pan,
/// letterbox-aware coordinate mapping, and cursor auto-follow.
class RemoteViewportController {
  static const double minScale = 1.0;
  static const double maxScale = 5.0;

  double scale;
  Offset pan;

  RemoteViewportController({
    this.scale = 1.0,
    this.pan = Offset.zero,
  });

  bool get isZoomed => scale > 1.01;

  Matrix4 get matrix {
    final m = Matrix4.identity();
    m.setEntry(0, 0, scale);
    m.setEntry(1, 1, scale);
    m.setEntry(0, 3, pan.dx);
    m.setEntry(1, 3, pan.dy);
    return m;
  }

  /// Computes the unscaled rendered image rectangle inside [viewportSize],
  /// accounting for aspect-ratio letterboxing in fit/original modes.
  static Rect computeContentRect({
    required Size viewportSize,
    required double? contentWidth,
    required double? contentHeight,
    required RemoteViewMode viewMode,
  }) {
    if (viewportSize.isEmpty) {
      return Rect.zero;
    }
    if (viewMode == RemoteViewMode.stretch ||
        contentWidth == null ||
        contentHeight == null ||
        contentWidth <= 0 ||
        contentHeight <= 0) {
      return Offset.zero & viewportSize;
    }

    final fit = viewMode == RemoteViewMode.fit ? BoxFit.contain : BoxFit.scaleDown;
    final fitted = applyBoxFit(fit, Size(contentWidth, contentHeight), viewportSize);
    final dst = fitted.destination;
    final dx = (viewportSize.width - dst.width) / 2.0;
    final dy = (viewportSize.height - dst.height) / 2.0;
    return Rect.fromLTWH(dx, dy, dst.width, dst.height);
  }

  /// Converts a local viewport screen coordinate to normalized [0.0, 1.0]
  /// remote display coordinates.
  Offset screenToNormalized(Offset screenPoint, Rect contentRect) {
    final safeScale = scale <= 0 ? 1.0 : scale;
    final unscaled = (screenPoint - pan) / safeScale;
    final nx = contentRect.width <= 0
        ? 0.5
        : ((unscaled.dx - contentRect.left) / contentRect.width).clamp(0.0, 1.0);
    final ny = contentRect.height <= 0
        ? 0.5
        : ((unscaled.dy - contentRect.top) / contentRect.height).clamp(0.0, 1.0);
    return Offset(nx, ny);
  }

  /// Converts normalized [0.0, 1.0] remote display coordinates to a local
  /// viewport screen coordinate.
  Offset normalizedToScreen(double normX, double normY, Rect contentRect) {
    final unscaled = Offset(
      contentRect.left + normX.clamp(0.0, 1.0) * contentRect.width,
      contentRect.top + normY.clamp(0.0, 1.0) * contentRect.height,
    );
    return Offset(
      unscaled.dx * scale + pan.dx,
      unscaled.dy * scale + pan.dy,
    );
  }

  /// Clamps [pan] so the scaled [contentRect] stays centered when smaller than
  /// [viewportSize] and never leaves empty gaps beyond its edges when larger.
  void clampPan(Size viewportSize, Rect contentRect) {
    if (scale <= 1.0001) {
      scale = 1.0;
      pan = Offset.zero;
      return;
    }

    final scaledWidth = contentRect.width * scale;
    final double panX;
    if (scaledWidth <= viewportSize.width) {
      panX = (viewportSize.width - scaledWidth) / 2.0 - contentRect.left * scale;
    } else {
      final minLeft = viewportSize.width - scaledWidth;
      final scaledLeft = (contentRect.left * scale + pan.dx).clamp(minLeft, 0.0);
      panX = scaledLeft - contentRect.left * scale;
    }

    final scaledHeight = contentRect.height * scale;
    final double panY;
    if (scaledHeight <= viewportSize.height) {
      panY = (viewportSize.height - scaledHeight) / 2.0 - contentRect.top * scale;
    } else {
      final minTop = viewportSize.height - scaledHeight;
      final scaledTop = (contentRect.top * scale + pan.dy).clamp(minTop, 0.0);
      panY = scaledTop - contentRect.top * scale;
    }

    pan = Offset(panX, panY);
  }

  /// Zooms to [targetScale] while keeping [focalPoint] anchored under the
  /// fingers (plus optional [focalDelta] pan movement).
  void zoomAtFocal({
    required double targetScale,
    required Offset focalPoint,
    Offset focalDelta = Offset.zero,
    required Size viewportSize,
    required Rect contentRect,
  }) {
    final safeScale = scale <= 0 ? 1.0 : scale;
    final nextScale = targetScale.clamp(minScale, maxScale);
    final unscaledFocal = (focalPoint - pan) / safeScale;
    scale = nextScale;
    pan = focalPoint + focalDelta - unscaledFocal * nextScale;
    clampPan(viewportSize, contentRect);
  }

  void panBy(Offset delta, Size viewportSize, Rect contentRect) {
    pan += delta;
    clampPan(viewportSize, contentRect);
  }

  void reset() {
    scale = 1.0;
    pan = Offset.zero;
  }

  /// Pans the zoomed viewport just enough to keep the normalized remote point
  /// visible within [marginPx] of the viewport edges.
  void ensureNormalizedPointVisible({
    required double normX,
    required double normY,
    required Size viewportSize,
    required Rect contentRect,
    double marginPx = 48.0,
  }) {
    if (!isZoomed || viewportSize.isEmpty) {
      return;
    }
    final pt = normalizedToScreen(normX, normY, contentRect);
    final marginX = math.min(marginPx, viewportSize.width / 3.0);
    final marginY = math.min(marginPx, viewportSize.height / 3.0);

    double dx = 0.0;
    if (pt.dx < marginX) {
      dx = marginX - pt.dx;
    } else if (pt.dx > viewportSize.width - marginX) {
      dx = (viewportSize.width - marginX) - pt.dx;
    }

    double dy = 0.0;
    if (pt.dy < marginY) {
      dy = marginY - pt.dy;
    } else if (pt.dy > viewportSize.height - marginY) {
      dy = (viewportSize.height - marginY) - pt.dy;
    }

    if (dx != 0.0 || dy != 0.0) {
      panBy(Offset(dx, dy), viewportSize, contentRect);
    }
  }
}
