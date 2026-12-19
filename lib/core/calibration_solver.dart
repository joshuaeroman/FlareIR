import 'dart:math' as math;
import 'dart:typed_data';
import 'lepton_telemetry.dart';
import 'radiometry_engine.dart';

class SampleStats {
  final double meanRaw;
  final double meanHousingTempK;
  final double spatialStdRaw;
  final double temporalDriftRaw;
  final int frameCount;
  final Rbfo rbfo;

  const SampleStats({
    required this.meanRaw,
    required this.meanHousingTempK,
    required this.spatialStdRaw,
    required this.temporalDriftRaw,
    required this.frameCount,
    required this.rbfo,
  });
}

class TargetSampleBuffer {
  final int targetFrames;
  final List<double> _means = [];
  final List<double> _housingK = [];
  final List<double> _stds = [];
  Rbfo? _lastRbfo;
  String holdReason = 'Aim at target…';

  TargetSampleBuffer([this.targetFrames = 15]);

  void reset() {
    _means.clear();
    _housingK.clear();
    _stds.clear();
    holdReason = 'Hold steady…';
  }

  int get count => _means.length;
  double get progress => (_means.length / targetFrames).clamp(0.0, 1.0);
  bool get isComplete => _means.length >= targetFrames;

  bool addFrame(
    Uint16List rawPixels,
    int width,
    int height,
    double housingTempK,
    bool ffcValid,
    Rbfo? rbfo,
  ) {
    if (isComplete) return true;
    if (!ffcValid) {
      holdReason = 'Waiting for shutter (FFC)…';
      return false;
    }
    final r0 = math.max(0, height ~/ 2 - 3);
    final r1 = math.min(height, r0 + 6);
    final c0 = math.max(0, width ~/ 2 - 3);
    final c1 = math.min(width, c0 + 6);

    double sum = 0.0;
    int n = 0;
    for (int r = r0; r < r1; r++) {
      for (int c = c0; c < c1; c++) {
        sum += rawPixels[r * width + c];
        n++;
      }
    }
    final mean = sum / n;
    double vsum = 0.0;
    for (int r = r0; r < r1; r++) {
      for (int c = c0; c < c1; c++) {
        final d = rawPixels[r * width + c] - mean;
        vsum += d * d;
      }
    }
    final std = math.sqrt(vsum / n);
    if (rbfo != null && rbfo.isValid) _lastRbfo = rbfo;

    if (std > 85.0) {
      holdReason = 'Target too uneven — center uniform area';
      return false;
    }
    if (_means.isNotEmpty && (mean - _means.last).abs() > 40.0) {
      holdReason = 'Motion detected — restarting…';
      _means.clear();
      _housingK.clear();
      _stds.clear();
      return false;
    }

    _means.add(mean);
    _housingK.add(housingTempK);
    _stds.add(std);
    holdReason = isComplete ? 'Locked!' : 'Hold steady… ${_means.length}/$targetFrames';
    return isComplete;
  }

  SampleStats? get stats {
    if (_means.isEmpty) return null;
    double sr = 0, st = 0, ss = 0;
    double mn = double.infinity, mx = double.negativeInfinity;
    for (int i = 0; i < _means.length; i++) {
      sr += _means[i];
      st += _housingK[i];
      ss += _stds[i];
      if (_means[i] < mn) mn = _means[i];
      if (_means[i] > mx) mx = _means[i];
    }
    return SampleStats(
      meanRaw: sr / _means.length,
      meanHousingTempK: st / _housingK.length,
      spatialStdRaw: ss / _means.length,
      temporalDriftRaw: mx - mn,
      frameCount: _means.length,
      rbfo: (_lastRbfo != null && _lastRbfo!.isValid)
          ? _lastRbfo!
          : RadiometryEngine.fallbackRbfo,
    );
  }
}

class TempCalibrationResult {
  final bool valid;
  final String? error;
  final bool twoPoint;
  final double tauEff;
  final double deltaW0;
  final double beforeErr1C;
  final double afterErr1C;
  final double beforeErr2C;
  final double afterErr2C;

  const TempCalibrationResult({
    required this.valid,
    this.error,
    required this.twoPoint,
    required this.tauEff,
    required this.deltaW0,
    required this.beforeErr1C,
    required this.afterErr1C,
    required this.beforeErr2C,
    required this.afterErr2C,
  });

  factory TempCalibrationResult.fail(String msg) => TempCalibrationResult(
        valid: false,
        error: msg,
        twoPoint: false,
        tauEff: 1.0,
        deltaW0: 0.0,
        beforeErr1C: 0,
        afterErr1C: 0,
        beforeErr2C: 0,
        afterErr2C: 0,
      );
}

class MsxAlignResult {
  final double scale;
  final double offsetX;
  final double offsetY;
  final double score;

  const MsxAlignResult(this.scale, this.offsetX, this.offsetY, this.score);
}

class FlatFieldReport {
  final double netdMk;
  final double spatialStdC;
  final List<int> badPixelIndices;
  final int frameCount;

  const FlatFieldReport({
    required this.netdMk,
    required this.spatialStdC,
    required this.badPixelIndices,
    required this.frameCount,
  });
}

class CalibrationSolver {
  static const int defaultSampleFrames = 15;
  static const int flatFieldFrames = 20;
  static const double minTau = 0.70;
  static const double maxTau = 1.15;
  static const double min2PtSpanK = 10.0;

  static TempCalibrationResult solve1Point(
    SampleStats s,
    double knownTempC,
    double targetEps,
    double bgTempC,
    Rbfo rbfo,
  ) {
    if (!rbfo.isValid) {
      return TempCalibrationResult.fail('Missing valid RBFO constants');
    }
    final knownK = knownTempC + 273.15;
    final bgK = bgTempC + 273.15;
    final eps = targetEps.clamp(0.10, 1.00);
    final wSceneExpected =
        eps * rbfo.tempKToRadiance(knownK) + (1.0 - eps) * rbfo.tempKToRadiance(bgK);
    final dw0 = (s.meanRaw - rbfo.o) - wSceneExpected;
    final beforeC = RadiometryEngine.rawToTempC(
        s.meanRaw, rbfo, eps, bgK, 1.0, 0.0, s.meanHousingTempK);
    final afterC = RadiometryEngine.rawToTempC(
        s.meanRaw, rbfo, eps, bgK, 1.0, dw0, s.meanHousingTempK);
    if (!beforeC.isFinite || !afterC.isFinite) {
      return TempCalibrationResult.fail('Computed temperature out of range');
    }
    return TempCalibrationResult(
      valid: true,
      twoPoint: false,
      tauEff: 1.0,
      deltaW0: dw0,
      beforeErr1C: beforeC - knownTempC,
      afterErr1C: afterC - knownTempC,
      beforeErr2C: 0,
      afterErr2C: 0,
    );
  }

  static TempCalibrationResult solve2Point(
    SampleStats s1,
    double knownTemp1C,
    double eps1,
    SampleStats s2,
    double knownTemp2C,
    double eps2,
    double bgTempC,
    Rbfo rbfo,
  ) {
    if (!rbfo.isValid) {
      return TempCalibrationResult.fail('Missing valid RBFO constants');
    }
    if ((knownTemp2C - knownTemp1C).abs() < min2PtSpanK) {
      return TempCalibrationResult.fail(
          'Reference points must be at least 10°C (18°F) apart');
    }
    final bgK = bgTempC + 273.15;
    final wBg = rbfo.tempKToRadiance(bgK);
    final e1 = eps1.clamp(0.10, 1.00);
    final e2 = eps2.clamp(0.10, 1.00);

    final w1 = e1 * rbfo.tempKToRadiance(knownTemp1C + 273.15) + (1.0 - e1) * wBg;
    final w2 = e2 * rbfo.tempKToRadiance(knownTemp2C + 273.15) + (1.0 - e2) * wBg;
    final wt1 = rbfo.tempKToRadiance(s1.meanHousingTempK);
    final wt2 = rbfo.tempKToRadiance(s2.meanHousingTempK);
    final r1 = s1.meanRaw - rbfo.o;
    final r2 = s2.meanRaw - rbfo.o;

    final denom = (w2 - wt2) - (w1 - wt1);
    if (denom.abs() < 20.0) {
      return TempCalibrationResult.fail(
          'Radiance difference too small — pick warmer/colder targets');
    }
    final tauEff = ((r2 - wt2) - (r1 - wt1)) / denom;
    final dw0 = (r1 - wt1) - tauEff * (w1 - wt1);

    if (!tauEff.isFinite || !dw0.isFinite) {
      return TempCalibrationResult.fail('Calibration failed to converge');
    }
    if (tauEff < minTau || tauEff > maxTau) {
      return TempCalibrationResult.fail(
          'Solved window τ=${tauEff.toStringAsFixed(3)} is outside [$minTau, $maxTau]. Check emissivity/aim.');
    }

    final b1 = RadiometryEngine.rawToTempC(
        s1.meanRaw, rbfo, e1, bgK, 1.0, 0.0, s1.meanHousingTempK);
    final a1 = RadiometryEngine.rawToTempC(
        s1.meanRaw, rbfo, e1, bgK, tauEff, dw0, s1.meanHousingTempK);
    final b2 = RadiometryEngine.rawToTempC(
        s2.meanRaw, rbfo, e2, bgK, 1.0, 0.0, s2.meanHousingTempK);
    final a2 = RadiometryEngine.rawToTempC(
        s2.meanRaw, rbfo, e2, bgK, tauEff, dw0, s2.meanHousingTempK);

    return TempCalibrationResult(
      valid: true,
      twoPoint: true,
      tauEff: tauEff,
      deltaW0: dw0,
      beforeErr1C: b1 - knownTemp1C,
      afterErr1C: a1 - knownTemp1C,
      beforeErr2C: b2 - knownTemp2C,
      afterErr2C: a2 - knownTemp2C,
    );
  }

  static List<double> solveParallaxVector(
    double farDx,
    double farDy,
    double nearDx,
    double nearDy,
  ) =>
      [nearDx - farDx, nearDy - farDy];

  static Float32List computeGradientMag(Float32List img, int w, int h) {
    final g = Float32List(w * h);
    for (int y = 1; y < h - 1; y++) {
      final row = y * w;
      for (int x = 1; x < w - 1; x++) {
        final gx = -img[row - w + x - 1] +
            img[row - w + x + 1] -
            2.0 * img[row + x - 1] +
            2.0 * img[row + x + 1] -
            img[row + w + x - 1] +
            img[row + w + x + 1];
        final gy = -img[row - w + x - 1] -
            2.0 * img[row - w + x] -
            img[row - w + x + 1] +
            img[row + w + x - 1] +
            2.0 * img[row + w + x] +
            img[row + w + x + 1];
        g[row + x] = math.sqrt(gx * gx + gy * gy);
      }
    }
    return g;
  }

  static MsxAlignResult refineMsxAlignment(
    Float32List thermal,
    int tw,
    int th,
    Float32List visGrad,
    int vw,
    int vh,
    double initScale,
    double initDx,
    double initDy,
  ) {
    final thGrad = computeGradientMag(thermal, tw, th);
    double thMean = 0;
    for (final v in thGrad) { thMean += v; }
    thMean /= thGrad.length;
    double thVar = 0;
    for (final v in thGrad) {
      final d = v - thMean;
      thVar += d * d;
    }
    if (thVar < 1e-6) return MsxAlignResult(initScale, initDx, initDy, 0.0);
    final thStd = math.sqrt(thVar);

    double bestS = initScale, bestDx = initDx, bestDy = initDy, bestScore = -1.0;

    for (double ds = -0.15; ds <= 0.151; ds += 0.05) {
      final sc = (initScale + ds).clamp(1.05, 2.20);
      for (double dx = initDx - 0.08; dx <= initDx + 0.081; dx += 0.015) {
        for (double dy = initDy - 0.08; dy <= initDy + 0.081; dy += 0.015) {
          final s = _score(thGrad, tw, th, thMean, thStd, visGrad, vw, vh, sc, dx, dy);
          if (s > bestScore) {
            bestScore = s;
            bestS = sc;
            bestDx = dx;
            bestDy = dy;
          }
        }
      }
    }

    final cs = bestS, cdx = bestDx, cdy = bestDy;
    for (double ds = -0.04; ds <= 0.041; ds += 0.02) {
      final sc = (cs + ds).clamp(1.05, 2.20);
      for (double dx = cdx - 0.02; dx <= cdx + 0.021; dx += 0.004) {
        for (double dy = cdy - 0.02; dy <= cdy + 0.021; dy += 0.004) {
          final s = _score(thGrad, tw, th, thMean, thStd, visGrad, vw, vh, sc, dx, dy);
          if (s > bestScore) {
            bestScore = s;
            bestS = sc;
            bestDx = dx;
            bestDy = dy;
          }
        }
      }
    }
    return MsxAlignResult(bestS, bestDx, bestDy, bestScore);
  }

  static double _score(
    Float32List thGrad,
    int tw,
    int th,
    double thMean,
    double thStd,
    Float32List visGrad,
    int vw,
    int vh,
    double scale,
    double dx,
    double dy,
  ) {
    int n = 0;
    double sumV = 0, sumVV = 0, sumTV = 0;
    final invS = 1.0 / scale;
    for (int ty = 2; ty < th - 2; ty += 2) {
      final ny = ((ty + 0.5) / th - 0.5) * invS + 0.5 + dy;
      final vy = (ny * (vh - 1)).round();
      if (vy < 1 || vy >= vh - 1) return -1.0;
      for (int tx = 2; tx < tw - 2; tx += 2) {
        final nx = ((tx + 0.5) / tw - 0.5) * invS + 0.5 + dx;
        final vx = (nx * (vw - 1)).round();
        if (vx < 1 || vx >= vw - 1) return -1.0;
        final t = thGrad[ty * tw + tx];
        final v = visGrad[vy * vw + vx];
        sumV += v;
        sumVV += v * v;
        sumTV += (t - thMean) * v;
        n++;
      }
    }
    if (n < 50) return -1.0;
    final vVar = sumVV - (sumV * sumV) / n;
    if (vVar < 1e-6) return 0.0;
    final scaleFactor = math.sqrt((tw * th) / n);
    return (sumTV * scaleFactor) / (thStd * math.sqrt(vVar));
  }

  static FlatFieldReport analyzeFlatField(
    List<Float32List> frames,
    int width,
    int height,
  ) {
    final nFrames = frames.length;
    final npix = width * height;
    if (nFrames < 2 || npix == 0) {
      return FlatFieldReport(
        netdMk: 0,
        spatialStdC: 0,
        badPixelIndices: const [],
        frameCount: nFrames,
      );
    }

    final mean = Float64List(npix);
    final m2 = Float64List(npix);
    for (int f = 0; f < nFrames; f++) {
      final fr = frames[f];
      final k = f + 1.0;
      for (int i = 0; i < npix; i++) {
        final x = fr[i];
        final delta = x - mean[i];
        mean[i] += delta / k;
        m2[i] += delta * (x - mean[i]);
      }
    }

    double sumVar = 0;
    for (int i = 0; i < npix; i++) {
      sumVar += m2[i] / (nFrames - 1);
    }
    final netdC = math.sqrt(sumVar / npix);

    final absResid = List<double>.filled(npix, 0);
    final nb = List<double>.filled(9, 0);
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        int c = 0;
        for (int dy = -1; dy <= 1; dy++) {
          final yy = (y + dy).clamp(0, height - 1);
          for (int dx = -1; dx <= 1; dx++) {
            final xx = (x + dx).clamp(0, width - 1);
            nb[c++] = mean[yy * width + xx];
          }
        }
        nb.sort();
        absResid[y * width + x] = (mean[y * width + x] - nb[4]).abs();
      }
    }
    final sortedAbs = List<double>.from(absResid)..sort();
    final mad = sortedAbs[npix ~/ 2];
    final robustSigma = math.max(netdC, 1.4826 * mad);
    final threshold = math.max(0.5, 5.0 * robustSigma);

    double gMean = 0;
    for (final v in mean) { gMean += v; }
    gMean /= npix;
    double gVar = 0;
    for (final v in mean) {
      final d = v - gMean;
      gVar += d * d;
    }

    final bad = <int>[];
    for (int i = 0; i < npix; i++) {
      final pxStd = math.sqrt(m2[i] / (nFrames - 1));
      if ((absResid[i] > threshold || pxStd > math.max(0.6, 6.0 * netdC)) &&
          bad.length < math.min(npix ~/ 10, 200)) {
        bad.add(i);
      }
    }

    return FlatFieldReport(
      netdMk: netdC * 1000.0,
      spatialStdC: math.sqrt(gVar / npix),
      badPixelIndices: bad,
      frameCount: nFrames,
    );
  }
}
