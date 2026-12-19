import 'dart:math' as math;
import 'dart:typed_data';

class ThermalFilter {
  Float32List? _workA;
  Float32List? _workB;
  Float32List? _ema;
  Float32List? _colMedians;
  List<double>? _colScratch;
  int _cachedW = 0, _cachedH = 0;
  bool _emaValid = false;
  String? _lastFfcState;

  void reset() {
    _emaValid = false;
    _lastFfcState = null;
  }

  Float32List apply(
    Float32List inputTempC,
    int w,
    int h,
    String ffcState,
    List<int> badPixels,
    bool destripe,
    double emaAlpha,
    int bilateralStrength,
  ) {
    final n = w * h;
    if (w != _cachedW || h != _cachedH || _workA == null) {
      _cachedW = w;
      _cachedH = h;
      _workA = Float32List(n);
      _workB = Float32List(n);
      _ema = Float32List(n);
      _colMedians = Float32List(w);
      _colScratch = List<double>.filled(h, 0);
      _emaValid = false;
    }

    if (ffcState != _lastFfcState) {
      if (ffcState == 'FFC_VALID_RAD' && _lastFfcState != null) {
        _emaValid = false;
      }
      _lastFfcState = ffcState;
    }

    final workA = _workA!;
    final workB = _workB!;
    final ema = _ema!;
    workA.setRange(0, n, inputTempC);

    // 1. Bad-pixel replacement (3x3 neighbor median)
    if (badPixels.isNotEmpty) {
      final nb = List<double>.filled(8, 0);
      for (final idx in badPixels) {
        if (idx < 0 || idx >= n) continue;
        final y = idx ~/ w;
        final x = idx - y * w;
        int c = 0;
        for (int dy = -1; dy <= 1; dy++) {
          final yy = y + dy;
          if (yy < 0 || yy >= h) continue;
          for (int dx = -1; dx <= 1; dx++) {
            final xx = x + dx;
            if (xx < 0 || xx >= w || (dx == 0 && dy == 0)) continue;
            nb[c++] = inputTempC[yy * w + xx];
          }
        }
        if (c > 0) {
          final sub = nb.sublist(0, c)..sort();
          workA[idx] = sub[c ~/ 2];
        }
      }
    }

    // 2. Clamped column destriping
    if (destripe && w >= 5 && h >= 10) {
      _applyDestripe(workA, w, h);
    }

    // 3. Motion-adaptive temporal EMA
    if (!_emaValid || emaAlpha >= 0.99) {
      ema.setRange(0, n, workA);
      _emaValid = true;
    } else {
      const motionThresh = 0.65;
      for (int i = 0; i < n; i++) {
        final curr = workA[i];
        final prev = ema[i];
        final diff = (curr - prev).abs();
        double a;
        if (diff < motionThresh) {
          a = emaAlpha;
        } else if (diff >= motionThresh * 2.5) {
          a = 1.0;
        } else {
          final t = (diff - motionThresh) / (motionThresh * 1.5);
          a = emaAlpha + (1.0 - emaAlpha) * t;
        }
        ema[i] = prev + a * (curr - prev);
      }
    }

    if (bilateralStrength <= 0) return ema;

    final sigmaR = bilateralStrength == 1 ? 0.55 : 1.05;
    final inv2s2 = 1.0 / (2.0 * sigmaR * sigmaR);
    final centerW = bilateralStrength == 1 ? 2.2 : 1.4;

    double expFast(double x) => x < -8.0 ? 0.0 : math.exp(x);

    for (int y = 0; y < h; y++) {
      final row = y * w;
      final ym = math.max(0, y - 1) * w;
      final yp = math.min(h - 1, y + 1) * w;
      for (int x = 0; x < w; x++) {
        final xm = math.max(0, x - 1);
        final xp = math.min(w - 1, x + 1);
        final c = ema[row + x];
        double sum = c * centerW;
        double wSum = centerW;

        void acc(int idx, double baseW) {
          final v = ema[idx];
          final d = v - c;
          final wt = baseW * expFast(-d * d * inv2s2);
          sum += v * wt;
          wSum += wt;
        }

        acc(ym + x, 1.0);
        acc(yp + x, 1.0);
        acc(row + xm, 1.0);
        acc(row + xp, 1.0);
        acc(ym + xm, 0.7);
        acc(ym + xp, 0.7);
        acc(yp + xm, 0.7);
        acc(yp + xp, 0.7);

        workB[row + x] = sum / wSum;
      }
    }
    return workB;
  }

  void _applyDestripe(Float32List data, int w, int h) {
    final med = _colMedians!;
    final scr = _colScratch!;
    for (int x = 0; x < w; x++) {
      for (int y = 0; y < h; y++) {
        scr[y] = data[y * w + x];
      }
      scr.sort();
      med[x] = scr[h ~/ 2];
    }
    final nb5 = List<double>.filled(5, 0);
    for (int x = 0; x < w; x++) {
      for (int k = -2; k <= 2; k++) {
        nb5[k + 2] = med[(x + k).clamp(0, w - 1)];
      }
      nb5.sort();
      double bias = (med[x] - nb5[2]).clamp(-0.25, 0.25);
      for (int y = 0; y < h; y++) {
        data[y * w + x] -= bias;
      }
    }
  }
}
