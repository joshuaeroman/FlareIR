import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';
import '../core/calibration_store.dart';
import '../core/color_palette.dart';
import '../core/orientation_mapper.dart';
import '../core/thermal_renderer.dart';

class SpotPin {
  final double nx;
  final double ny;
  const SpotPin(this.nx, this.ny);

  double sampleTempC(RenderOutput r) {
    final x = (nx * (r.thermalW - 1)).round().clamp(0, r.thermalW - 1);
    final y = (ny * (r.thermalH - 1)).round().clamp(0, r.thermalH - 1);
    return r.tempGridC[y * r.thermalW + x];
  }
}

class SceneOverlayOptions {
  final bool showColorbar;
  final bool showPip;
  final bool showCenterMarker;
  final bool showHotColdMarkers;
  final bool showSpots;
  final bool roundedCorners;

  const SceneOverlayOptions({
    required this.showColorbar,
    required this.showPip,
    required this.showCenterMarker,
    required this.showHotColdMarkers,
    required this.showSpots,
    required this.roundedCorners,
  });

  factory SceneOverlayOptions.fromLiveStore(CalibrationStore store) =>
      SceneOverlayOptions(
        showColorbar: true,
        showPip: store.showPip,
        showCenterMarker: store.showCenterMarker,
        showHotColdMarkers: store.showHotColdMarkers,
        showSpots: true,
        roundedCorners: true,
      );

  factory SceneOverlayOptions.fromCaptureStore(CalibrationStore store) =>
      SceneOverlayOptions(
        showColorbar: store.captureShowColorbar,
        showPip: store.captureShowPip,
        showCenterMarker: store.captureShowCenterMarker,
        showHotColdMarkers: store.captureShowHotColdMarkers,
        showSpots: store.captureShowSpots,
        roundedCorners: store.captureRoundedCorners,
      );

  @override
  bool operator ==(Object other) =>
      other is SceneOverlayOptions &&
      showColorbar == other.showColorbar &&
      showPip == other.showPip &&
      showCenterMarker == other.showCenterMarker &&
      showHotColdMarkers == other.showHotColdMarkers &&
      showSpots == other.showSpots &&
      roundedCorners == other.roundedCorners;

  @override
  int get hashCode => Object.hash(
        showColorbar,
        showPip,
        showCenterMarker,
        showHotColdMarkers,
        showSpots,
        roundedCorners,
      );
}

class ExportSpec {
  final int rotDeg;
  final bool mirror;
  final ThermalViewMode viewMode;
  final bool swapPip;
  final bool includeColorbar;
  final double frameW;
  final double frameH;
  final double colorbarStripW;
  final double logicalW;
  final double logicalH;
  final int outputW;
  final int outputH;
  final bool splitSideBySide;

  const ExportSpec({
    required this.rotDeg,
    required this.mirror,
    required this.viewMode,
    required this.swapPip,
    required this.includeColorbar,
    required this.frameW,
    required this.frameH,
    required this.colorbarStripW,
    required this.logicalW,
    required this.logicalH,
    required this.outputW,
    required this.outputH,
    required this.splitSideBySide,
  });
}

const double _exportColorbarStripW = 100.0;
const double _exportSplitGap = 4.0;

ExportSpec computeExportSpec({
  required int rotDeg,
  required bool mirror,
  required ThermalViewMode viewMode,
  required bool swapPip,
  required bool hasVisible,
  required bool showColorbar,
  required bool isPhoto,
}) {
  final portrait = OrientationMapper.isPortraitOutput(rotDeg);
  final isSplit = viewMode == ThermalViewMode.split && hasVisible;

  double frameW;
  double frameH;
  bool splitSideBySide = false;
  if (isSplit) {
    if (portrait) {
      // Two 3:4 panes side by side -> ~3:2 overall
      splitSideBySide = true;
      frameW = 360 * 2 + _exportSplitGap;
      frameH = 480;
    } else {
      // Two 4:3 panes stacked -> ~2:3 overall
      splitSideBySide = false;
      frameW = 480;
      frameH = 360 * 2 + _exportSplitGap;
    }
  } else {
    frameW = portrait ? 480 : 640;
    frameH = portrait ? 640 : 480;
  }

  final includeColorbar = showColorbar && viewMode != ThermalViewMode.visible;
  final barStripW = includeColorbar ? _exportColorbarStripW : 0.0;
  final logicalW = frameW + barStripW;
  final logicalH = frameH;
  final scale = isPhoto ? 2.0 : 1.5;

  // H.264 yuv420p requires even dimensions.
  final outW = ((logicalW * scale).round() ~/ 2) * 2;
  final outH = ((logicalH * scale).round() ~/ 2) * 2;

  return ExportSpec(
    rotDeg: rotDeg,
    mirror: mirror,
    viewMode: viewMode,
    swapPip: swapPip,
    includeColorbar: includeColorbar,
    frameW: frameW,
    frameH: frameH,
    colorbarStripW: barStripW,
    logicalW: logicalW,
    logicalH: logicalH,
    outputW: outW,
    outputH: outH,
    splitSideBySide: splitSideBySide,
  );
}

/// Live PiP placement: dock in the left gutter opposite the colorbar when there
/// is enough room so the preview stays off the thermal image; otherwise fall
/// back to the bottom-right corner inset inside [drawn].
Rect computeLivePipRect({
  required Size viewportSize,
  required Rect drawn,
  required double pad,
  required int rotDeg,
}) {
  final pSwap = OrientationMapper.isPortraitOutput(rotDeg);
  final leftGutter = drawn.left - pad;
  const gutterGap = 12.0;
  const minDockedW = 88.0;
  if (leftGutter >= minDockedW + gutterGap) {
    final maxW = math.min(200.0, leftGutter - gutterGap);
    final maxH = math.max(72.0, viewportSize.height - pad * 2 - 24.0);
    double pw = maxW;
    double ph = pSwap ? pw * 4 / 3 : pw * 3 / 4;
    if (ph > maxH) {
      ph = maxH;
      pw = pSwap ? ph * 3 / 4 : ph * 4 / 3;
    }
    final top = ((viewportSize.height - ph) * 0.5)
        .clamp(pad, math.max(pad, viewportSize.height - pad - ph))
        .toDouble();
    return Rect.fromLTWH(pad, top, pw, ph);
  }

  final shortEdge = math.min(drawn.width, drawn.height);
  final pipShort = math.max(72.0, shortEdge * 0.24);
  final pw = pSwap ? pipShort : pipShort * 4 / 3;
  final ph = pSwap ? pipShort * 4 / 3 : pipShort;
  return Rect.fromLTWH(drawn.right - pw - 10, drawn.bottom - ph - 10, pw, ph);
}

/// Pure-Dart pill placement constrained to [frameBounds], flipping away from
/// edges and nudging vertically if colliding with already-placed pills.
Rect placeMarkerPill({
  required Offset anchor,
  required Size textSize,
  required Rect frameBounds,
  required List<Rect> placedRects,
  bool preferAbove = true,
  Offset gapOffset = const Offset(9, 8),
  double padX = 4.0,
  double padY = 2.0,
  double margin = 4.0,
}) {
  final pillW = textSize.width + padX * 2;
  final pillH = textSize.height + padY * 2;
  final safe = frameBounds.deflate(margin);
  final maxLeft = math.max(safe.left, safe.right - pillW);
  final maxTop = math.max(safe.top, safe.bottom - pillH);

  double left = anchor.dx + gapOffset.dx;
  if (left + pillW > safe.right) {
    left = anchor.dx - gapOffset.dx - pillW;
  }
  left = left.clamp(safe.left, maxLeft).toDouble();

  final topAbove = anchor.dy - gapOffset.dy - pillH;
  final topBelow = anchor.dy + gapOffset.dy;
  double top;
  if (preferAbove) {
    top = topAbove >= safe.top ? topAbove : topBelow;
  } else {
    top = topBelow + pillH <= safe.bottom ? topBelow : topAbove;
  }
  top = top.clamp(safe.top, maxTop).toDouble();

  bool overlaps(Rect r) {
    for (final p in placedRects) {
      if (p.overlaps(r)) return true;
    }
    return false;
  }

  var rect = Rect.fromLTWH(left, top, pillW, pillH);
  if (!overlaps(rect)) return rect;

  // Try shifting down past colliding pills, then up if needed.
  const vGap = 3.0;
  var candTop = top;
  for (int i = 0; i < 4; i++) {
    Rect? hit;
    final probe = Rect.fromLTWH(left, candTop, pillW, pillH);
    for (final p in placedRects) {
      if (p.overlaps(probe)) {
        hit = p;
        break;
      }
    }
    if (hit == null) return probe;
    final nextTop = hit.bottom + vGap;
    if (nextTop + pillH > safe.bottom) break;
    candTop = nextTop;
  }

  candTop = top;
  for (int i = 0; i < 4; i++) {
    Rect? hit;
    final probe = Rect.fromLTWH(left, candTop, pillW, pillH);
    for (final p in placedRects) {
      if (p.overlaps(probe)) {
        hit = p;
        break;
      }
    }
    if (hit == null) return probe;
    final nextTop = hit.top - pillH - vGap;
    if (nextTop < safe.top) break;
    candTop = nextTop;
  }

  return rect;
}

class ThermalViewport extends StatefulWidget {
  final ui.Image? mainImage;
  final ui.Image? visibleImage;
  final RenderOutput? renderOutput;
  final CalibrationStore store;
  final int displayRotationDeg;
  final bool rangeLocked;
  final List<SpotPin> spots;
  final bool swapPip;
  final bool alignMode;
  final double alignScale;
  final bool showTargetRoi;
  final double targetRoiProgress;
  final String targetRoiLabel;
  final List<int>? highlightBadPixels;
  final int renderVersion;

  final VoidCallback onToggleUnit;
  final VoidCallback onToggleHud;
  final VoidCallback onToggleSwapPip;
  final ValueChanged<SpotPin> onToggleSpot;
  final VoidCallback onClearSpots;
  final void Function(double scale, double dx, double dy) onAlignDelta;

  const ThermalViewport({
    super.key,
    required this.mainImage,
    required this.visibleImage,
    required this.renderOutput,
    required this.store,
    required this.displayRotationDeg,
    required this.rangeLocked,
    required this.spots,
    required this.swapPip,
    required this.alignMode,
    required this.alignScale,
    required this.showTargetRoi,
    required this.targetRoiProgress,
    required this.targetRoiLabel,
    required this.highlightBadPixels,
    this.renderVersion = 0,
    required this.onToggleUnit,
    required this.onToggleHud,
    required this.onToggleSwapPip,
    required this.onToggleSpot,
    required this.onClearSpots,
    required this.onAlignDelta,
  });

  @override
  State<ThermalViewport> createState() => _ThermalViewportState();
}

class _ThermalViewportState extends State<ThermalViewport> {
  Rect _drawnRect = Rect.zero;
  Rect _pipRect = Rect.zero;
  Rect _colorbarRect = Rect.zero;
  int _lastRotDeg = 0;
  double _baseScale = 1.48;
  Offset? _lastFocal;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final overlays = SceneOverlayOptions.fromLiveStore(widget.store);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapUp: widget.alignMode
          ? null
          : (d) {
              final p = d.localPosition;
              if (_colorbarRect.contains(p)) {
                widget.onToggleUnit();
                return;
              }
              if (_pipRect.contains(p)) {
                widget.onToggleSwapPip();
                return;
              }
              if (_drawnRect.contains(p)) {
                final rx = (p.dx - _drawnRect.left) / math.max(1, _drawnRect.width);
                final ry = (p.dy - _drawnRect.top) / math.max(1, _drawnRect.height);
                final sn = OrientationMapper.mapRotNormToSensorNorm(
                  rx, ry, _lastRotDeg, widget.store.selfieMirror,
                );
                if (sn[0] >= 0 && sn[0] <= 1 && sn[1] >= 0 && sn[1] <= 1) {
                  widget.onToggleSpot(SpotPin(sn[0], sn[1]));
                }
              }
            },
      onDoubleTap: widget.alignMode ? null : widget.onToggleHud,
      onLongPress: widget.alignMode ? null : widget.onClearSpots,
      onScaleStart: widget.alignMode
          ? (d) {
              _baseScale = widget.alignScale;
              _lastFocal = d.localFocalPoint;
            }
          : null,
      onScaleUpdate: widget.alignMode
          ? (d) {
              final prev = _lastFocal ?? d.localFocalPoint;
              _lastFocal = d.localFocalPoint;
              final delta = d.localFocalPoint - prev;
              final dn = OrientationMapper.mapViewDeltaToSensorDelta(
                delta.dx,
                delta.dy,
                _drawnRect.width,
                _drawnRect.height,
                _lastRotDeg,
                widget.store.selfieMirror,
              );
              final newScale = (_baseScale * d.scale).clamp(1.05, 2.20);
              widget.onAlignDelta(newScale, -dn[0] / newScale, -dn[1] / newScale);
            }
          : null,
      child: CustomPaint(
        painter: _ViewportPainter(
          mainImage: widget.mainImage,
          visibleImage: widget.visibleImage,
          rr: widget.renderOutput,
          store: widget.store,
          overlays: overlays,
          displayRotationDeg: widget.displayRotationDeg,
          rangeLocked: widget.rangeLocked,
          spots: widget.spots,
          swapPip: widget.swapPip,
          alignMode: widget.alignMode,
          showTargetRoi: widget.showTargetRoi,
          targetRoiProgress: widget.targetRoiProgress,
          targetRoiLabel: widget.targetRoiLabel,
          highlightBadPixels: widget.highlightBadPixels,
          renderVersion: widget.renderVersion,
          primaryColor: cs.primary,
          onLayoutComputed: (drawn, pip, bar, rot) {
            _drawnRect = drawn;
            _pipRect = pip;
            _colorbarRect = bar;
            _lastRotDeg = rot;
          },
        ),
        child: const SizedBox.expand(),
      ),
    );
  }
}

class _ViewportPainter extends CustomPainter {
  final ui.Image? mainImage;
  final ui.Image? visibleImage;
  final RenderOutput? rr;
  final CalibrationStore store;
  final SceneOverlayOptions overlays;
  final int displayRotationDeg;
  final bool rangeLocked;
  final List<SpotPin> spots;
  final bool swapPip;
  final bool alignMode;
  final bool showTargetRoi;
  final double targetRoiProgress;
  final String targetRoiLabel;
  final List<int>? highlightBadPixels;
  final int renderVersion;
  final Color primaryColor;
  final void Function(Rect drawn, Rect pip, Rect bar, int rot) onLayoutComputed;

  _ViewportPainter({
    required this.mainImage,
    required this.visibleImage,
    required this.rr,
    required this.store,
    required this.overlays,
    required this.displayRotationDeg,
    required this.rangeLocked,
    required this.spots,
    required this.swapPip,
    required this.alignMode,
    required this.showTargetRoi,
    required this.targetRoiProgress,
    required this.targetRoiLabel,
    required this.highlightBadPixels,
    required this.renderVersion,
    required this.primaryColor,
    required this.onLayoutComputed,
  });

  @override
  void paint(Canvas canvas, Size size) {
    paintThermalScene(
      canvas: canvas,
      size: size,
      mainImage: mainImage,
      visibleImage: visibleImage,
      rr: rr,
      store: store,
      overlays: overlays,
      displayRotationDeg: displayRotationDeg,
      rangeLocked: rangeLocked,
      spots: spots,
      swapPip: swapPip,
      alignMode: alignMode,
      showTargetRoi: showTargetRoi,
      targetRoiProgress: targetRoiProgress,
      targetRoiLabel: targetRoiLabel,
      highlightBadPixels: highlightBadPixels,
      primaryColor: primaryColor,
      onLayoutComputed: onLayoutComputed,
    );
  }

  @override
  bool shouldRepaint(covariant _ViewportPainter old) =>
      renderVersion != old.renderVersion ||
      mainImage != old.mainImage ||
      visibleImage != old.visibleImage ||
      overlays != old.overlays ||
      displayRotationDeg != old.displayRotationDeg ||
      rangeLocked != old.rangeLocked ||
      swapPip != old.swapPip ||
      alignMode != old.alignMode ||
      showTargetRoi != old.showTargetRoi ||
      targetRoiProgress != old.targetRoiProgress ||
      targetRoiLabel != old.targetRoiLabel ||
      highlightBadPixels != old.highlightBadPixels ||
      spots.length != old.spots.length;
}

class _PendingPill {
  final Offset anchor;
  final String text;
  final Color color;
  final bool preferAbove;
  final Offset gapOffset;

  const _PendingPill({
    required this.anchor,
    required this.text,
    required this.color,
    this.preferAbove = true,
    this.gapOffset = const Offset(9, 8),
  });
}

Future<ui.Image> renderThermalExportImage({
  required ui.Image mainImage,
  required ui.Image? visibleImage,
  required RenderOutput renderOutput,
  required CalibrationStore store,
  required ExportSpec spec,
  required SceneOverlayOptions overlays,
  required bool rangeLocked,
  required List<SpotPin> spots,
  required Color primaryColor,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.scale(spec.outputW / spec.logicalW, spec.outputH / spec.logicalH);
  paintThermalScene(
    canvas: canvas,
    size: Size(spec.logicalW, spec.logicalH),
    mainImage: mainImage,
    visibleImage: visibleImage,
    rr: renderOutput,
    store: store,
    overlays: overlays,
    displayRotationDeg: 0,
    rangeLocked: rangeLocked,
    spots: spots,
    swapPip: spec.swapPip,
    alignMode: false,
    showTargetRoi: false,
    targetRoiProgress: 0,
    targetRoiLabel: '',
    highlightBadPixels: null,
    primaryColor: primaryColor,
    exportSpec: spec,
  );
  final picture = recorder.endRecording();
  final img = await picture.toImage(spec.outputW, spec.outputH);
  picture.dispose();
  return img;
}

void paintThermalScene({
  required Canvas canvas,
  required Size size,
  required ui.Image? mainImage,
  required ui.Image? visibleImage,
  required RenderOutput? rr,
  required CalibrationStore store,
  required SceneOverlayOptions overlays,
  required int displayRotationDeg,
  required bool rangeLocked,
  required List<SpotPin> spots,
  required bool swapPip,
  required bool alignMode,
  required bool showTargetRoi,
  required double targetRoiProgress,
  required String targetRoiLabel,
  required List<int>? highlightBadPixels,
  required Color primaryColor,
  ExportSpec? exportSpec,
  void Function(Rect drawn, Rect pip, Rect bar, int rot)? onLayoutComputed,
}) {
  canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF0A0C10));
  final out = rr;
  final imgMain = mainImage;
  if (out == null || imgMain == null) {
    _drawCenteredText(canvas, size, 'Connect thermal camera');
    onLayoutComputed?.call(Rect.zero, Rect.zero, Rect.zero, 0);
    return;
  }

  final isExport = exportSpec != null;
  final compact = !isExport && size.width < 520;
  final pad = compact ? 8.0 : 14.0;
  final barW = isExport ? 14.0 : (compact ? 10.0 : 13.0);
  final labelReserve = compact ? 54.0 : 64.0;
  final filterQuality = isExport ? FilterQuality.medium : FilterQuality.low;

  final content = isExport
      ? Rect.fromLTWH(0, 0, exportSpec.frameW, exportSpec.frameH)
      : Rect.fromLTRB(
          pad,
          pad,
          math.max(pad + 40, size.width - pad - barW - labelReserve),
          math.max(pad + 40, size.height - pad),
        );

  final rot = isExport
      ? exportSpec.rotDeg
      : OrientationMapper.computeRotationCw(
          store.baseMountDeg,
          displayRotationDeg,
          store.selfieMirror,
        );
  final mirror = isExport ? exportSpec.mirror : store.selfieMirror;
  final viewMode = isExport ? exportSpec.viewMode : store.viewMode;
  final imgVis = visibleImage;
  final hasVis = imgVis != null;
  final effectiveAlign = !isExport && alignMode;

  final mainRadius = overlays.roundedCorners ? 18.0 : 0.0;
  final splitRadius = overlays.roundedCorners ? 14.0 : 0.0;

  Rect drawn = Rect.zero;
  Rect pipRect = Rect.zero;

  if (!effectiveAlign && viewMode == ThermalViewMode.split && hasVis) {
    final horiz = isExport ? exportSpec.splitSideBySide : (content.width >= content.height);
    final gap = isExport ? _exportSplitGap * 0.5 : 4.0;
    final rA = horiz
        ? Rect.fromLTRB(content.left, content.top, content.center.dx - gap, content.bottom)
        : Rect.fromLTRB(content.left, content.top, content.right, content.center.dy - gap);
    final rB = horiz
        ? Rect.fromLTRB(content.center.dx + gap, content.top, content.right, content.bottom)
        : Rect.fromLTRB(content.left, content.center.dy + gap, content.right, content.bottom);
    drawn = _drawOriented(canvas, imgMain, rA, rot, mirror, radius: splitRadius, quality: filterQuality);
    _drawOriented(canvas, imgVis, rB, rot, mirror, radius: splitRadius, quality: filterQuality);
  } else {
    final showVisPrimary = !effectiveAlign &&
        ((viewMode == ThermalViewMode.visible && hasVis) ||
            (swapPip && hasVis && viewMode != ThermalViewMode.visible));
    final primary = showVisPrimary ? imgVis : imgMain;
    final secondary = showVisPrimary ? imgMain : imgVis;
    drawn = _drawOriented(canvas, primary, content, rot, mirror, radius: mainRadius, quality: filterQuality);

    if (!effectiveAlign &&
        overlays.showPip &&
        secondary != null &&
        viewMode != ThermalViewMode.visible) {
      if (isExport) {
        final shortEdge = math.min(drawn.width, drawn.height);
        final pipShort = math.max(72.0, shortEdge * 0.24);
        final pSwap = OrientationMapper.isPortraitOutput(rot);
        final pw = pSwap ? pipShort : pipShort * 4 / 3;
        final ph = pSwap ? pipShort * 4 / 3 : pipShort;
        pipRect = Rect.fromLTWH(drawn.right - pw - 10, drawn.bottom - ph - 10, pw, ph);
      } else {
        pipRect = computeLivePipRect(
          viewportSize: size,
          drawn: drawn,
          pad: pad,
          rotDeg: rot,
        );
      }
      final rrect = RRect.fromRectAndRadius(pipRect, const Radius.circular(12));
      canvas.drawRRect(rrect, Paint()..color = const Color(0xCC11161E));
      _drawOriented(canvas, secondary, pipRect.deflate(2), rot, mirror, radius: 10, quality: filterQuality);
      canvas.drawRRect(
        rrect,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.7)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
  }

  Offset mapNorm(double nx, double ny) {
    final rn = OrientationMapper.mapSensorNormToRotNorm(nx, ny, rot, mirror);
    return Offset(
      drawn.left + rn[0] * drawn.width,
      drawn.top + rn[1] * drawn.height,
    );
  }

  // Bad pixel preview highlight (live calibration only)
  if (!isExport && highlightBadPixels != null && highlightBadPixels.isNotEmpty) {
    final p = Paint()
      ..color = const Color(0xFFFF4444)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final idx in highlightBadPixels) {
      final y = idx ~/ out.thermalW;
      final x = idx - y * out.thermalW;
      canvas.drawCircle(
        mapNorm((x + 0.5) / out.thermalW, (y + 0.5) / out.thermalH),
        5,
        p,
      );
    }
  }

  // Temp calibration 6x6 target ROI (live calibration only)
  if (!isExport && showTargetRoi) {
    final a = mapNorm(
      (out.thermalW * 0.5 - 3) / out.thermalW,
      (out.thermalH * 0.5 - 3) / out.thermalH,
    );
    final b = mapNorm(
      (out.thermalW * 0.5 + 3) / out.thermalW,
      (out.thermalH * 0.5 + 3) / out.thermalH,
    );
    final box = Rect.fromPoints(a, b);
    canvas.drawRect(
      box,
      Paint()
        ..color = const Color(0xFFFFCC33)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5,
    );
    final arcR = math.max(box.width, box.height) * 0.75;
    final arcRect = Rect.fromCircle(center: box.center, radius: arcR);
    canvas.drawArc(
      arcRect,
      -math.pi / 2,
      2 * math.pi,
      false,
      Paint()
        ..color = Colors.white24
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4,
    );
    canvas.drawArc(
      arcRect,
      -math.pi / 2,
      2 * math.pi * targetRoiProgress.clamp(0.0, 1.0),
      false,
      Paint()
        ..color = const Color(0xFF44EE88)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round,
    );
    if (targetRoiLabel.isNotEmpty) {
      _drawPillAt(
        canvas,
        placeMarkerPill(
          anchor: Offset(box.center.dx - 70, box.bottom + 6),
          textSize: _measurePillText(targetRoiLabel),
          frameBounds: Offset.zero & size,
          placedRects: const [],
          preferAbove: false,
          gapOffset: const Offset(0, 8),
        ),
        targetRoiLabel,
        const Color(0xFFFFEE88),
      );
    }
  } else if (!effectiveAlign) {
    // Draw all marker shapes FIRST, then all pills LAST so circles never
    // paint on top of temperature labels.
    final pendingPills = <_PendingPill>[];

    if (overlays.showCenterMarker) {
      final c = mapNorm(0.5, 0.5);
      _drawCrosshair(canvas, c, 10, Colors.white);
      pendingPills.add(_PendingPill(
        anchor: c,
        text: store.formatTemp(out.centerTempC),
        color: Colors.white,
        preferAbove: true,
        gapOffset: const Offset(11, 9),
      ));
    }
    if (overlays.showHotColdMarkers) {
      final ph = mapNorm((out.maxX + 0.5) / out.thermalW, (out.maxY + 0.5) / out.thermalH);
      final pc = mapNorm((out.minX + 0.5) / out.thermalW, (out.minY + 0.5) / out.thermalH);
      _drawMarkerCircle(canvas, ph, 6, const Color(0xFFFF5A3D));
      _drawMarkerCircle(canvas, pc, 6, const Color(0xFF44CCFF));
      pendingPills.add(_PendingPill(
        anchor: ph,
        text: '▲ ${store.formatTemp(out.maxTempC)}',
        color: const Color(0xFFFF8E78),
        preferAbove: true,
        gapOffset: const Offset(9, 8),
      ));
      pendingPills.add(_PendingPill(
        anchor: pc,
        text: '▼ ${store.formatTemp(out.minTempC)}',
        color: const Color(0xFF88DDFF),
        preferAbove: false,
        gapOffset: const Offset(9, 8),
      ));
    }
    if (overlays.showSpots) {
      for (int i = 0; i < spots.length; i++) {
        final sp = spots[i];
        final p = mapNorm(sp.nx, sp.ny);
        _drawCrosshair(canvas, p, 8, const Color(0xFFFFEE55));
        pendingPills.add(_PendingPill(
          anchor: p,
          text: 'S${i + 1} ${store.formatTemp(sp.sampleTempC(out))}',
          color: const Color(0xFFFFEE55),
          preferAbove: true,
          gapOffset: const Offset(10, 6),
        ));
      }
    }

    final placed = <Rect>[];
    for (final pp in pendingPills) {
      final tp = _buildPillTextPainter(pp.text, pp.color);
      final rect = placeMarkerPill(
        anchor: pp.anchor,
        textSize: tp.size,
        frameBounds: drawn,
        placedRects: placed,
        preferAbove: pp.preferAbove,
        gapOffset: pp.gapOffset,
      );
      placed.add(rect);
      _paintPill(canvas, rect, tp);
    }
  }

  // Colorbar
  final showBar = isExport ? exportSpec.includeColorbar : overlays.showColorbar;
  final barTop = isExport ? 26.0 : pad + 20;
  final barBot = isExport ? exportSpec.frameH - 18.0 : size.height - pad - 14;
  final barLeft = isExport
      ? exportSpec.frameW + 12.0
      : size.width - pad - labelReserve - barW;
  final barRect = Rect.fromLTRB(barLeft, barTop, barLeft + barW, barBot);
  Rect barHitRect = Rect.zero;
  if (showBar && barRect.height > 60) {
    final pal = store.palette;
    final colors = List<Color>.generate(16, (i) {
      final norm = 1.0 - i / 15.0;
      final tv = out.spanMinC + norm * (out.spanMaxC - out.spanMinC);
      return Color(ColorPalette.rgbaToArgbColor(
        ColorPalette.mapRgba(pal, norm, tv, store.isothermThresholdC),
      ));
    });
    final brr = RRect.fromRectAndRadius(barRect, const Radius.circular(6));
    canvas.drawRRect(
      brr,
      Paint()
        ..shader = ui.Gradient.linear(
          barRect.topCenter,
          barRect.bottomCenter,
          colors,
          List.generate(16, (i) => i / 15.0),
        ),
    );
    canvas.drawRRect(
      brr,
      Paint()
        ..color = Colors.white.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
    final lx = barRect.right + (isExport ? 8.0 : 6.0);
    _drawText(canvas, Offset(lx, barTop - 4), store.formatTemp(out.spanMaxC), Colors.white, 11);
    _drawText(
      canvas,
      Offset(lx, (barTop + barBot) * 0.5 - 7),
      store.formatTemp(0.5 * (out.spanMinC + out.spanMaxC)),
      Colors.white70,
      10.5,
    );
    _drawText(canvas, Offset(lx, barBot - 11), store.formatTemp(out.spanMinC), Colors.white, 11);
    if (rangeLocked) {
      _drawText(
        canvas,
        Offset(isExport ? barLeft - 2 : barLeft - 10, isExport ? 7 : barTop - 18),
        'LOCK',
        primaryColor,
        10,
      );
    }
    barHitRect = Rect.fromLTRB(barLeft - 14, barTop - 20, size.width, barBot + 16);
  }

  onLayoutComputed?.call(drawn, pipRect, barHitRect, rot);
}

Rect _drawOriented(
  Canvas canvas,
  ui.Image image,
  Rect bounds,
  int rotDeg,
  bool mirror, {
  double radius = 12,
  FilterQuality quality = FilterQuality.low,
}) {
  final swap = OrientationMapper.isPortraitOutput(rotDeg);
  final rotW = swap ? image.height.toDouble() : image.width.toDouble();
  final rotH = swap ? image.width.toDouble() : image.height.toDouble();
  final scale = math.min(bounds.width / rotW, bounds.height / rotH);
  final outW = rotW * scale;
  final outH = rotH * scale;
  final dst = Rect.fromCenter(center: bounds.center, width: outW, height: outH);

  canvas.save();
  if (radius > 0) {
    canvas.clipRRect(RRect.fromRectAndRadius(dst, Radius.circular(radius)));
  }
  canvas.translate(dst.center.dx, dst.center.dy);
  if (mirror) canvas.scale(-1, 1);
  canvas.rotate(rotDeg * math.pi / 180.0);
  canvas.scale(scale, scale);
  canvas.drawImage(
    image,
    Offset(-image.width * 0.5, -image.height * 0.5),
    Paint()..filterQuality = quality,
  );
  canvas.restore();
  return dst;
}

void _drawMarkerCircle(Canvas canvas, Offset c, double r, Color color) {
  canvas.drawCircle(
    c,
    r,
    Paint()
      ..color = Colors.black
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.0,
  );
  canvas.drawCircle(
    c,
    r,
    Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.0,
  );
}

void _drawCrosshair(Canvas canvas, Offset c, double r, Color color) {
  final bg = Paint()
    ..color = Colors.black87
    ..strokeWidth = 3.2
    ..strokeCap = StrokeCap.round;
  final fg = Paint()
    ..color = color
    ..strokeWidth = 1.6
    ..strokeCap = StrokeCap.round;
  for (final p in [bg, fg]) {
    canvas.drawLine(c + Offset(-r, 0), c + Offset(-r * 0.35, 0), p);
    canvas.drawLine(c + Offset(r * 0.35, 0), c + Offset(r, 0), p);
    canvas.drawLine(c + Offset(0, -r), c + Offset(0, -r * 0.35), p);
    canvas.drawLine(c + Offset(0, r * 0.35), c + Offset(0, r), p);
  }
}

TextPainter _buildPillTextPainter(String text, Color color) => TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          color: color,
          fontSize: 11.5,
          fontFamily: 'monospace',
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();

Size _measurePillText(String text) =>
    _buildPillTextPainter(text, Colors.white).size;

void _paintPill(Canvas canvas, Rect rect, TextPainter tp, {double padX = 4.0, double padY = 2.0}) {
  final rr = RRect.fromRectAndRadius(rect, const Radius.circular(6));
  canvas.drawRRect(rr, Paint()..color = const Color(0xCC0D1117));
  tp.paint(canvas, Offset(rect.left + padX, rect.top + padY));
}

void _drawPillAt(Canvas canvas, Rect rect, String text, Color color) {
  _paintPill(canvas, rect, _buildPillTextPainter(text, color));
}

void _drawText(Canvas canvas, Offset pos, String text, Color color, double size) {
  final tp = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(color: color, fontSize: size, fontFamily: 'monospace'),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(canvas, pos);
}

void _drawCenteredText(Canvas canvas, Size size, String text) {
  final tp = TextPainter(
    text: TextSpan(text: text, style: const TextStyle(color: Colors.white70, fontSize: 15)),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(canvas, Offset((size.width - tp.width) / 2, (size.height - tp.height) / 2));
}
