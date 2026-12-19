import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:flareir/core/calibration_solver.dart';
import 'package:flareir/core/color_palette.dart';
import 'package:flareir/core/orientation_mapper.dart';
import 'package:flareir/core/radiometry_engine.dart';
import 'package:flareir/core/thermal_filter.dart';
import 'package:flareir/core/thermal_frame.dart';

Uint8List _buildSyntheticFrame({
  required double sceneTempK,
  required double housingTempK,
}) {
  const w = 80, h = 60, stride = 82, totalRows = 63;
  final buf = Uint8List(totalRows * stride * 2);
  final bd = ByteData.sublistView(buf);
  const rbfo = RadiometryEngine.fallbackRbfo;
  final rawScene = (rbfo.tempKToRadiance(sceneTempK) + rbfo.o).round();

  for (int y = 0; y < h; y++) {
    final rowOff = y * stride * 2;
    bd.setUint16(rowOff, y, Endian.little);
    for (int x = 0; x < w; x++) {
      bd.setUint16(rowOff + (x + 2) * 2, rawScene, Endian.little);
    }
  }

  void setU16(int row, int word, int val) {
    bd.setUint16((row * stride + 2 + word) * 2, val & 0xFFFF, Endian.little);
  }

  void setU32(int row, int word, int val) {
    setU16(row, word, val & 0xFFFF);
    setU16(row, word + 1, (val >> 16) & 0xFFFF);
  }

  // Row A (60): housing temp at word 26 (centi-K), uptime/last FFC
  setU32(60, 1, 120000);
  setU16(60, 24, (housingTempK * 100).round());
  setU16(60, 26, (housingTempK * 100).round());
  setU32(60, 30, 100000);

  // Row B (61): high-gain internal RBFO at words 11..18
  setU32(61, 11, rbfo.r.round());
  setU32(61, 13, (rbfo.b * 1000).round());
  setU32(61, 15, (rbfo.f * 1000).round());
  setU32(61, 17, (rbfo.o * 1000).round());

  // Row C (62): live spotmeter ROI (29,39)-(30,40) at words 50..57
  final spotK = rbfo.rawToTempK(rawScene.toDouble());
  setU16(62, 50, (spotK * 100).round());
  setU16(62, 51, (spotK * 100).round());
  setU16(62, 52, (spotK * 100).round());
  setU16(62, 53, 4);
  setU16(62, 54, 29);
  setU16(62, 55, 39);
  setU16(62, 56, 30);
  setU16(62, 57, 40);

  return buf;
}

void main() {
  test('Telemetry & Planck LUT match synthetic reference spotmeter', () {
    final bin = _buildSyntheticFrame(sceneTempK: 303.48, housingTempK: 303.40);
    final frame = ThermalFrame.fromRawBytes(bin, null);
    expect(frame.telemetry.valid, isTrue);
    expect(frame.telemetry.housingTempK, closeTo(303.40, 0.02));
    expect(frame.telemetry.spotMeanK, closeTo(303.48, 0.02));
    expect(frame.telemetry.secondsSinceFfc, closeTo(20.0, 0.1));

    final rbfo = frame.telemetry.selectActiveInternalRbfo(frame.rawPixels, 80, 60);
    final engine = RadiometryEngine();
    final temps = Float32List(80 * 60);
    engine.convertToCelsius(
      frame.rawPixels, temps, rbfo, 1.0, 22.0, 1.0, 0.0, frame.telemetry.housingTempK,
    );

    double sum = 0;
    int cnt = 0;
    final t = frame.telemetry;
    for (int r = t.spotRow1; r <= t.spotRow2; r++) {
      for (int c = t.spotCol1; c <= t.spotCol2; c++) {
        sum += temps[r * 80 + c] + 273.15;
        cnt++;
      }
    }
    expect(sum / cnt, closeTo(t.spotMeanK, 0.02));
  });

  test('2-point radiance solver recovers tau and offset across housing temp drift', () {
    const rbfo = RadiometryEngine.fallbackRbfo;
    const trueTau = 0.908;
    const trueDw0 = 14.5;
    const bgC = 22.0;
    final wBg = rbfo.tempKToRadiance(bgC + 273.15);
    final w1 = 0.96 * rbfo.tempKToRadiance(273.15) + 0.04 * wBg;
    final w2 = 0.98 * rbfo.tempKToRadiance(309.65) + 0.02 * wBg;
    final r1 = trueTau * w1 + (1 - trueTau) * rbfo.tempKToRadiance(300.0) + trueDw0 + rbfo.o;
    final r2 = trueTau * w2 + (1 - trueTau) * rbfo.tempKToRadiance(307.0) + trueDw0 + rbfo.o;

    final s1 = SampleStats(meanRaw: r1, meanHousingTempK: 300.0, spatialStdRaw: 2, temporalDriftRaw: 1, frameCount: 15, rbfo: rbfo);
    final s2 = SampleStats(meanRaw: r2, meanHousingTempK: 307.0, spatialStdRaw: 2, temporalDriftRaw: 1, frameCount: 15, rbfo: rbfo);
    final res = CalibrationSolver.solve2Point(s1, 0.0, 0.96, s2, 36.5, 0.98, bgC, rbfo);
    expect(res.valid, isTrue);
    expect(res.tauEff, closeTo(trueTau, 1e-4));
    expect(res.deltaW0, closeTo(trueDw0, 0.05));
    expect(res.afterErr1C, closeTo(0.0, 0.01));
    expect(res.afterErr2C, closeTo(0.0, 0.01));
  });

  test('Flat-field NETD estimator detects stuck pixel', () {
    final rng = Random(42);
    const w = 40, h = 30;
    final frames = List.generate(20, (_) {
      final f = Float32List(w * h);
      for (int i = 0; i < w * h; i++) {
        f[i] = 25.0 + (rng.nextDouble() - 0.5) * 0.173;
      }
      f[10 * w + 15] = 32.0;
      return f;
    });
    final rep = CalibrationSolver.analyzeFlatField(frames, w, h);
    expect(rep.netdMk, closeTo(50.0, 10.0));
    expect(rep.badPixelIndices, contains(10 * w + 15));
  });

  test('ThermalFilter EMA reduces noise and escapes step changes', () {
    final filter = ThermalFilter();
    final rng = Random(7);
    const w = 20, h = 15, n = w * h;
    final input = Float32List(n);
    double vIn = 0, vOut = 0;
    for (int k = 0; k < 15; k++) {
      for (int i = 0; i < n; i++) {
        input[i] = 25 + (rng.nextDouble() - 0.5) * 0.6;
      }
      final out = filter.apply(input, w, h, 'FFC_VALID_RAD', const [], false, 0.25, 0);
      if (k >= 10) {
        for (int i = 0; i < n; i++) {
          vIn += (input[i] - 25) * (input[i] - 25);
          vOut += (out[i] - 25) * (out[i] - 25);
        }
      }
    }
    expect(vOut, lessThan(vIn * 0.35));
    for (int i = 0; i < n; i++) {
      input[i] = 40.0;
    }
    final step = filter.apply(input, w, h, 'FFC_VALID_RAD', const [], false, 0.25, 0);
    expect(step[100], closeTo(40.0, 0.1));
  });

  test('Palettes & OrientationMapper invariants', () {
    for (final p in ThermalPaletteId.values) {
      expect(ColorPalette.lutOf(p).length, 256);
    }
    for (final rot in [0, 90, 180, 270]) {
      for (final mirror in [false, true]) {
        final r = OrientationMapper.mapSensorNormToRotNorm(0.23, 0.71, rot, mirror);
        final back = OrientationMapper.mapRotNormToSensorNorm(r[0], r[1], rot, mirror);
        expect(back[0], closeTo(0.23, 1e-5));
        expect(back[1], closeTo(0.71, 1e-5));
      }
    }
  });
}
