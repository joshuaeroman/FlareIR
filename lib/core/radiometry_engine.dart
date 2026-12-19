import 'dart:math' as math;
import 'dart:typed_data';
import 'lepton_telemetry.dart';

class RadiometryEngine {
  static const double zeroCK = 273.15;
  static const Rbfo fallbackRbfo = Rbfo(359113.0, 1435.0, 1.0, 435.38);

  final Float32List _lutC = Float32List(65536);
  bool _lutValid = false;
  double _lastR = 0, _lastB = 0, _lastF = 0, _lastO = 0;
  double _lastEps = 0.95;
  double _lastBgK = 295.15;
  double _lastTau = 1.0;
  double _lastDw0 = 0.0;
  double _lastTwK = 298.15;

  static double cToF(double c) => c * 9.0 / 5.0 + 32.0;
  static double fToC(double f) => (f - 32.0) * 5.0 / 9.0;

  static double rawToTempC(
    double raw,
    Rbfo rbfo,
    double emissivity,
    double bgTempK,
    double tauEff,
    double deltaW0,
    double housingTempK,
  ) {
    final eps = emissivity.clamp(0.10, 1.00);
    final tau = tauEff.clamp(0.50, 1.50);
    final wRaw = raw - rbfo.o;
    final wHousing = rbfo.tempKToRadiance(housingTempK);
    final wScene = (wRaw - (1.0 - tau) * wHousing - deltaW0) / tau;
    final wBg = rbfo.tempKToRadiance(bgTempK);
    final wObj = (wScene - (1.0 - eps) * wBg) / eps;
    final tK = rbfo.radianceToTempK(wObj);
    if (!tK.isFinite) return double.nan;
    return tK - zeroCK;
  }

  void convertToCelsius(
    Uint16List rawPixels,
    Float32List outTempC,
    Rbfo? rbfo,
    double emissivity,
    double bgTempC,
    double tauEff,
    double deltaW0,
    double housingTempK,
  ) {
    final active = (rbfo != null && rbfo.isValid) ? rbfo : fallbackRbfo;
    final eps = emissivity.clamp(0.10, 1.00);
    final bgK = (bgTempC + zeroCK).clamp(200.0, 600.0);
    final tau = tauEff.clamp(0.50, 1.50);
    final twK = (housingTempK.isFinite && housingTempK > 200.0)
        ? housingTempK
        : 298.15;

    final needRebuild = !_lutValid ||
        active.r != _lastR ||
        active.b != _lastB ||
        active.f != _lastF ||
        active.o != _lastO ||
        (eps - _lastEps).abs() > 1e-4 ||
        (bgK - _lastBgK).abs() > 0.1 ||
        (tau - _lastTau).abs() > 1e-5 ||
        (deltaW0 - _lastDw0).abs() > 1e-4 ||
        ((tau - 1.0).abs() > 1e-5 && (twK - _lastTwK).abs() > 0.2);

    if (needRebuild) {
      _rebuildLut(active, eps, bgK, tau, deltaW0, twK);
    }

    final n = rawPixels.length;
    for (int i = 0; i < n; i++) {
      outTempC[i] = _lutC[rawPixels[i]];
    }
  }

  void _rebuildLut(
    Rbfo rbfo,
    double eps,
    double bgK,
    double tau,
    double deltaW0,
    double twK,
  ) {
    final wHousing = rbfo.tempKToRadiance(twK);
    final wBg = rbfo.tempKToRadiance(bgK);
    final winOffset = (1.0 - tau) * wHousing + deltaW0;
    final bgTerm = (1.0 - eps) * wBg;
    final invTau = 1.0 / tau;
    final invEps = 1.0 / eps;

    for (int raw = 0; raw < 65536; raw++) {
      final wRaw = raw - rbfo.o;
      final wScene = (wRaw - winOffset) * invTau;
      final wObj = (wScene - bgTerm) * invEps;
      if (wObj <= 1e-6) {
        _lutC[raw] = -40.0;
      } else {
        final ratio = rbfo.r / wObj + rbfo.f;
        if (ratio <= 1.0) {
          _lutC[raw] = -40.0;
        } else {
          double c = rbfo.b / math.log(ratio) - zeroCK;
          if (!c.isFinite || c < -40.0) {
            c = -40.0;
          } else if (c > 450.0) {
            c = 450.0;
          }
          _lutC[raw] = c;
        }
      }
    }

    _lastR = rbfo.r;
    _lastB = rbfo.b;
    _lastF = rbfo.f;
    _lastO = rbfo.o;
    _lastEps = eps;
    _lastBgK = bgK;
    _lastTau = tau;
    _lastDw0 = deltaW0;
    _lastTwK = twK;
    _lutValid = true;
  }
}
