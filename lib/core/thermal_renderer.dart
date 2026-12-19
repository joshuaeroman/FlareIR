import 'dart:math' as math;
import 'dart:typed_data';
import 'calibration_store.dart';
import 'color_palette.dart';
import 'thermal_frame.dart';
import 'msx_blender.dart';
import 'radiometry_engine.dart';
import 'thermal_filter.dart';

class RenderOutput {
  final Uint8List mainRgba; // outW * outH * 4
  final int outW;
  final int outH;
  final Uint8List? visRgba;
  final int visW;
  final int visH;
  final Float32List tempGridC;
  final int thermalW;
  final int thermalH;
  final double spanMinC;
  final double spanMaxC;
  final double minTempC;
  final double maxTempC;
  final int minX, minY, maxX, maxY;
  final double centerTempC;
  final double housingTempK;
  final double? secondsSinceFfc;
  final String ffcState;
  final int frameSeq;

  const RenderOutput({
    required this.mainRgba,
    required this.outW,
    required this.outH,
    this.visRgba,
    required this.visW,
    required this.visH,
    required this.tempGridC,
    required this.thermalW,
    required this.thermalH,
    required this.spanMinC,
    required this.spanMaxC,
    required this.minTempC,
    required this.maxTempC,
    required this.minX,
    required this.minY,
    required this.maxX,
    required this.maxY,
    required this.centerTempC,
    required this.housingTempK,
    this.secondsSinceFfc,
    required this.ffcState,
    required this.frameSeq,
  });
}

class ThermalRenderer {
  static const int outScale = 4;

  final RadiometryEngine _radiometry = RadiometryEngine();
  final ThermalFilter _filter = ThermalFilter();
  final MsxBlender msx = MsxBlender();

  Float32List? _rawTempC;
  Float32List? _upscaledTemp;
  Uint32List? _outRgba32;
  int _cachedW = 0, _cachedH = 0;

  bool _spanInit = false;
  double _smoothMin = 20, _smoothMax = 30;

  bool rangeLocked = false;
  double lockMinC = 20, lockMaxC = 35;

  bool alignPreview = false;
  double alignScale = 1.48, alignDx = 0, alignDy = 0;

  void resetTemporal() {
    _filter.reset();
    _spanInit = false;
  }

  RenderOutput render(ThermalFrame frame, CalibrationStore store, {bool frozen = false}) {
    final w = frame.width;
    final h = frame.height;
    final n = w * h;
    final outW = w * outScale;
    final outH = h * outScale;

    if (w != _cachedW || h != _cachedH || _rawTempC == null) {
      _cachedW = w;
      _cachedH = h;
      _rawTempC = Float32List(n);
      _upscaledTemp = Float32List(outW * outH);
      _outRgba32 = Uint32List(outW * outH);
      _spanInit = false;
    }

    final telem = frame.telemetry;
    final activeRbfo = telem.selectActiveInternalRbfo(frame.rawPixels, w, h);
    final housingK = frame.effectiveHousingTempK;

    _radiometry.convertToCelsius(
      frame.rawPixels,
      _rawTempC!,
      activeRbfo,
      store.emissivity,
      store.reflectedTempC,
      store.tauEff,
      store.deltaW0,
      housingK,
    );

    final alpha = frozen ? 1.0 : store.denoiseLevel.emaAlpha;
    final tempC = _filter.apply(
      _rawTempC!,
      w,
      h,
      frame.ffcState,
      store.badPixelIndices,
      store.destripeEnabled,
      alpha,
      store.denoiseLevel.bilateralStrength,
    );

    double minT = double.infinity, maxT = double.negativeInfinity;
    int minX = 0, minY = 0, maxX = 0, maxY = 0;
    for (int y = 0; y < h; y++) {
      final row = y * w;
      for (int x = 0; x < w; x++) {
        final v = tempC[row + x];
        if (v < minT) {
          minT = v;
          minX = x;
          minY = y;
        }
        if (v > maxT) {
          maxT = v;
          maxX = x;
          maxY = y;
        }
      }
    }
    final r0 = math.max(0, h ~/ 2 - 1);
    final c0 = math.max(0, w ~/ 2 - 1);
    final centerT = 0.25 *
        (tempC[r0 * w + c0] +
            tempC[r0 * w + c0 + 1] +
            tempC[(r0 + 1) * w + c0] +
            tempC[(r0 + 1) * w + c0 + 1]);

    double spanMin, spanMax;
    if (rangeLocked) {
      spanMin = lockMinC;
      spanMax = math.max(lockMinC + 0.5, lockMaxC);
    } else {
      final sorted = List<double>.from(tempC)..sort();
      double pLo = sorted[(n * 0.01).floor().clamp(0, n - 1)];
      double pHi = sorted[(n * 0.99).floor().clamp(0, n - 1)];
      final minSpan = math.max(0.5, store.minAutoSpanC);
      if (pHi - pLo < minSpan) {
        final mid = 0.5 * (pLo + pHi);
        pLo = mid - 0.5 * minSpan;
        pHi = mid + 0.5 * minSpan;
      }
      if (!_spanInit || frozen) {
        _smoothMin = pLo;
        _smoothMax = pHi;
        _spanInit = true;
      } else {
        _smoothMin += 0.25 * (pLo - _smoothMin);
        _smoothMax += 0.25 * (pHi - _smoothMax);
      }
      spanMin = _smoothMin;
      spanMax = math.max(spanMin + 0.5, _smoothMax);
    }

    _bicubicUpscale(tempC, w, h, _upscaledTemp!, outW, outH);

    final rgba = _outRgba32!;
    final invSpan = 1.0 / (spanMax - spanMin);
    final pal = store.palette;
    final isoC = store.isothermThresholdC;
    for (int i = 0; i < rgba.length; i++) {
      final tv = _upscaledTemp![i];
      final norm = ((tv - spanMin) * invSpan).clamp(0.0, 1.0);
      rgba[i] = ColorPalette.mapRgba(pal, norm, tv, isoC);
    }

    final mode = store.viewMode;
    final needVis = alignPreview ||
        mode == ThermalViewMode.msx ||
        mode == ThermalViewMode.blend ||
        mode == ThermalViewMode.visible ||
        mode == ThermalViewMode.split ||
        store.showPip;
    final needEdges = alignPreview ||
        mode == ThermalViewMode.msx ||
        mode == ThermalViewMode.blend;

    final needVisBitmap = store.showPip ||
        mode == ThermalViewMode.visible ||
        mode == ThermalViewMode.split;
    Uint8List? visBytes;
    if (needVis && msx.ensureDecoded(frame.visibleJpeg, frame.frameSeq, needEdges)) {
      if (alignPreview) {
        msx.blendAlignEdges(rgba, outW, outH, alignScale, alignDx, alignDy);
      } else if (mode == ThermalViewMode.msx) {
        msx.blendMsx(
          rgba, outW, outH, store.msxFovScale, store.activeMsxDx, store.activeMsxDy, store.msxStrength,
        );
      } else if (mode == ThermalViewMode.blend) {
        msx.blendAlphaOverVisible(
          rgba, outW, outH, store.msxFovScale, store.activeMsxDx, store.activeMsxDy, store.blendOpacity,
        );
      }
      if (needVisBitmap && msx.visRgba != null) {
        visBytes = Uint8List.fromList(msx.visRgba!.buffer.asUint8List());
      }
    }

    final secFfc = telem.valid ? telem.secondsSinceFfc : double.nan;
    return RenderOutput(
      mainRgba: Uint8List.fromList(rgba.buffer.asUint8List()),
      outW: outW,
      outH: outH,
      visRgba: visBytes,
      visW: msx.visWidth,
      visH: msx.visHeight,
      tempGridC: Float32List.fromList(tempC),
      thermalW: w,
      thermalH: h,
      spanMinC: spanMin,
      spanMaxC: spanMax,
      minTempC: minT,
      maxTempC: maxT,
      minX: minX,
      minY: minY,
      maxX: maxX,
      maxY: maxY,
      centerTempC: centerT,
      housingTempK: housingK,
      secondsSinceFfc: secFfc.isFinite ? secFfc : null,
      ffcState: frame.ffcState,
      frameSeq: frame.frameSeq,
    );
  }

  static void _bicubicUpscale(
    Float32List src,
    int sw,
    int sh,
    Float32List dst,
    int dw,
    int dh,
  ) {
    final xScale = sw / dw;
    final yScale = sh / dh;
    final rv = Float64List(4);
    for (int dy = 0; dy < dh; dy++) {
      final fy = (dy + 0.5) * yScale - 0.5;
      final iy = fy.floor();
      final ty = fy - iy;
      final y0 = (iy - 1).clamp(0, sh - 1);
      final y1 = iy.clamp(0, sh - 1);
      final y2 = (iy + 1).clamp(0, sh - 1);
      final y3 = (iy + 2).clamp(0, sh - 1);
      final dRow = dy * dw;
      for (int dx = 0; dx < dw; dx++) {
        final fx = (dx + 0.5) * xScale - 0.5;
        final ix = fx.floor();
        final tx = fx - ix;
        final x0 = (ix - 1).clamp(0, sw - 1);
        final x1 = ix.clamp(0, sw - 1);
        final x2 = (ix + 1).clamp(0, sw - 1);
        final x3 = (ix + 2).clamp(0, sw - 1);

        rv[0] = _cubic(src[y0 * sw + x0], src[y0 * sw + x1], src[y0 * sw + x2], src[y0 * sw + x3], tx);
        rv[1] = _cubic(src[y1 * sw + x0], src[y1 * sw + x1], src[y1 * sw + x2], src[y1 * sw + x3], tx);
        rv[2] = _cubic(src[y2 * sw + x0], src[y2 * sw + x1], src[y2 * sw + x2], src[y2 * sw + x3], tx);
        rv[3] = _cubic(src[y3 * sw + x0], src[y3 * sw + x1], src[y3 * sw + x2], src[y3 * sw + x3], tx);
        dst[dRow + dx] = _cubic(rv[0], rv[1], rv[2], rv[3], ty);
      }
    }
  }

  static double _cubic(double p0, double p1, double p2, double p3, double t) {
    final a = -0.5 * p0 + 1.5 * p1 - 1.5 * p2 + 0.5 * p3;
    final b = p0 - 2.5 * p1 + 2.0 * p2 - 0.5 * p3;
    final c = -0.5 * p0 + 0.5 * p2;
    return ((a * t + b) * t + c) * t + p1;
  }
}
