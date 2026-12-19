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
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF0A0C10));
    final out = rr;
    final imgMain = mainImage;
    if (out == null || imgMain == null) {
      _drawCenteredText(canvas, size, 'Connect thermal camera');
      onLayoutComputed(Rect.zero, Rect.zero, Rect.zero, 0);
      return;
    }

    final compact = size.width < 520;
    final pad = compact ? 8.0 : 14.0;
    final barW = compact ? 10.0 : 13.0;
    final labelReserve = compact ? 54.0 : 64.0;
    final content = Rect.fromLTRB(
      pad,
      pad,
      math.max(pad + 40, size.width - pad - barW - labelReserve),
      math.max(pad + 40, size.height - pad),
    );

    final rot = OrientationMapper.computeRotationCw(
      store.baseMountDeg,
      displayRotationDeg,
      store.selfieMirror,
    );
    final mirror = store.selfieMirror;
    final imgVis = visibleImage;
    final hasVis = imgVis != null;

    Rect drawn = Rect.zero;
    Rect pipRect = Rect.zero;

    if (!alignMode && store.viewMode == ThermalViewMode.split && hasVis) {
      final horiz = content.width >= content.height;
      final rA = horiz
          ? Rect.fromLTRB(content.left, content.top, content.center.dx - 4, content.bottom)
          : Rect.fromLTRB(content.left, content.top, content.right, content.center.dy - 4);
      final rB = horiz
          ? Rect.fromLTRB(content.center.dx + 4, content.top, content.right, content.bottom)
          : Rect.fromLTRB(content.left, content.center.dy + 4, content.right, content.bottom);
      drawn = _drawOriented(canvas, imgMain, rA, rot, mirror, radius: 14);
      _drawOriented(canvas, imgVis, rB, rot, mirror, radius: 14);
    } else {
      final showVisPrimary = !alignMode &&
          ((store.viewMode == ThermalViewMode.visible && hasVis) ||
              (swapPip && hasVis && store.viewMode != ThermalViewMode.visible));
      final primary = showVisPrimary ? imgVis : imgMain;
      final secondary = showVisPrimary ? imgMain : imgVis;
      drawn = _drawOriented(canvas, primary, content, rot, mirror, radius: 18);

      if (!alignMode &&
          store.showPip &&
          secondary != null &&
          store.viewMode != ThermalViewMode.visible) {
        final shortEdge = math.min(drawn.width, drawn.height);
        final pipShort = math.max(72.0, shortEdge * 0.24);
        final pSwap = OrientationMapper.isPortraitOutput(rot);
        final pw = pSwap ? pipShort : pipShort * 4 / 3;
        final ph = pSwap ? pipShort * 4 / 3 : pipShort;
        pipRect = Rect.fromLTWH(drawn.right - pw - 10, drawn.bottom - ph - 10, pw, ph);
        final rrect = RRect.fromRectAndRadius(pipRect, const Radius.circular(12));
        canvas.drawRRect(rrect, Paint()..color = const Color(0xCC11161E));
        _drawOriented(canvas, secondary, pipRect.deflate(2), rot, mirror, radius: 10);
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

    // Bad pixel preview highlight
    if (highlightBadPixels != null && highlightBadPixels!.isNotEmpty) {
      final p = Paint()
        ..color = const Color(0xFFFF4444)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2;
      for (final idx in highlightBadPixels!) {
        final y = idx ~/ out.thermalW;
        final x = idx - y * out.thermalW;
        canvas.drawCircle(
          mapNorm((x + 0.5) / out.thermalW, (y + 0.5) / out.thermalH),
          5,
          p,
        );
      }
    }

    // Temp calibration 6x6 target ROI
    if (showTargetRoi) {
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
        arcRect, -math.pi / 2, 2 * math.pi, false,
        Paint()
          ..color = Colors.white24
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4,
      );
      canvas.drawArc(
        arcRect, -math.pi / 2, 2 * math.pi * targetRoiProgress.clamp(0.0, 1.0), false,
        Paint()
          ..color = const Color(0xFF44EE88)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round,
      );
      if (targetRoiLabel.isNotEmpty) {
        _drawPill(canvas, Offset(box.center.dx - 70, box.bottom + 14), targetRoiLabel, const Color(0xFFFFEE88), size);
      }
    } else if (!alignMode) {
      if (store.showCenterMarker) {
        final c = mapNorm(0.5, 0.5);
        _drawCrosshair(canvas, c, 10, Colors.white);
        _drawPill(canvas, c + const Offset(12, -18), store.formatTemp(out.centerTempC), Colors.white, size);
      }
      if (store.showHotColdMarkers) {
        final ph = mapNorm((out.maxX + 0.5) / out.thermalW, (out.maxY + 0.5) / out.thermalH);
        canvas.drawCircle(ph, 6, Paint()..color = const Color(0xFFFF5A3D)..style = PaintingStyle.stroke..strokeWidth = 2);
        _drawPill(canvas, ph + const Offset(9, -18), '▲ ${store.formatTemp(out.maxTempC)}', const Color(0xFFFF8E78), size);

        final pc = mapNorm((out.minX + 0.5) / out.thermalW, (out.minY + 0.5) / out.thermalH);
        canvas.drawCircle(pc, 6, Paint()..color = const Color(0xFF44CCFF)..style = PaintingStyle.stroke..strokeWidth = 2);
        _drawPill(canvas, pc + const Offset(9, 4), '▼ ${store.formatTemp(out.minTempC)}', const Color(0xFF88DDFF), size);
      }
      for (int i = 0; i < spots.length; i++) {
        final sp = spots[i];
        final p = mapNorm(sp.nx, sp.ny);
        _drawCrosshair(canvas, p, 8, const Color(0xFFFFEE55));
        _drawPill(canvas, p + const Offset(10, -10), 'S${i + 1} ${store.formatTemp(sp.sampleTempC(out))}', const Color(0xFFFFEE55), size);
      }
    }

    // Colorbar
    final barTop = pad + 20;
    final barBot = size.height - pad - 14;
    final barLeft = size.width - pad - labelReserve - barW;
    final barRect = Rect.fromLTRB(barLeft, barTop, barLeft + barW, barBot);
    if (barRect.height > 60) {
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
          ..shader = ui.Gradient.linear(barRect.topCenter, barRect.bottomCenter, colors,
              List.generate(16, (i) => i / 15.0)),
      );
      canvas.drawRRect(
        brr,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.45)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1,
      );
      final lx = barRect.right + 6;
      _drawText(canvas, Offset(lx, barTop - 4), store.formatTemp(out.spanMaxC), Colors.white, 11);
      _drawText(canvas, Offset(lx, (barTop + barBot) * 0.5 - 7), store.formatTemp(0.5 * (out.spanMinC + out.spanMaxC)), Colors.white70, 10.5);
      _drawText(canvas, Offset(lx, barBot - 11), store.formatTemp(out.spanMinC), Colors.white, 11);
      if (rangeLocked) {
        _drawText(canvas, Offset(barLeft - 10, barTop - 18), 'LOCK', primaryColor, 10);
      }
    }

    onLayoutComputed(
      drawn,
      pipRect,
      Rect.fromLTRB(barLeft - 14, barTop - 20, size.width, barBot + 16),
      rot,
    );
  }

  Rect _drawOriented(Canvas canvas, ui.Image image, Rect bounds, int rotDeg, bool mirror, {double radius = 12}) {
    final swap = OrientationMapper.isPortraitOutput(rotDeg);
    final rotW = swap ? image.height.toDouble() : image.width.toDouble();
    final rotH = swap ? image.width.toDouble() : image.height.toDouble();
    final scale = math.min(bounds.width / rotW, bounds.height / rotH);
    final outW = rotW * scale;
    final outH = rotH * scale;
    final dst = Rect.fromCenter(center: bounds.center, width: outW, height: outH);

    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(dst, Radius.circular(radius)));
    canvas.translate(dst.center.dx, dst.center.dy);
    if (mirror) canvas.scale(-1, 1);
    canvas.rotate(rotDeg * math.pi / 180.0);
    canvas.scale(scale, scale);
    canvas.drawImage(
      image,
      Offset(-image.width * 0.5, -image.height * 0.5),
      Paint()..filterQuality = FilterQuality.low,
    );
    canvas.restore();
    return dst;
  }

  void _drawCrosshair(Canvas canvas, Offset c, double r, Color color) {
    final bg = Paint()..color = Colors.black87..strokeWidth = 3.2..strokeCap = StrokeCap.round;
    final fg = Paint()..color = color..strokeWidth = 1.6..strokeCap = StrokeCap.round;
    for (final p in [bg, fg]) {
      canvas.drawLine(c + Offset(-r, 0), c + Offset(-r * 0.35, 0), p);
      canvas.drawLine(c + Offset(r * 0.35, 0), c + Offset(r, 0), p);
      canvas.drawLine(c + Offset(0, -r), c + Offset(0, -r * 0.35), p);
      canvas.drawLine(c + Offset(0, r * 0.35), c + Offset(0, r), p);
    }
  }

  void _drawPill(Canvas canvas, Offset pos, String text, Color color, Size bounds) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(color: color, fontSize: 11.5, fontFamily: 'monospace', fontWeight: FontWeight.w600),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final x = pos.dx.clamp(4.0, math.max(4.0, bounds.width - tp.width - 10)).toDouble();
    final y = pos.dy.clamp(4.0, math.max(4.0, bounds.height - tp.height - 8)).toDouble();
    final rr = RRect.fromRectAndRadius(
      Rect.fromLTWH(x - 4, y - 2, tp.width + 8, tp.height + 4),
      const Radius.circular(6),
    );
    canvas.drawRRect(rr, Paint()..color = const Color(0xCC0D1117));
    tp.paint(canvas, Offset(x, y));
  }

  void _drawText(Canvas canvas, Offset pos, String text, Color color, double size) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color, fontSize: size, fontFamily: 'monospace')),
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

  @override
  bool shouldRepaint(covariant _ViewportPainter old) =>
      renderVersion != old.renderVersion ||
      mainImage != old.mainImage ||
      visibleImage != old.visibleImage ||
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
