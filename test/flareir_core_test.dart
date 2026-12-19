import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:flareir/core/calibration_solver.dart';
import 'package:flareir/core/calibration_store.dart';
import 'package:flareir/core/color_palette.dart';
import 'package:flareir/core/orientation_mapper.dart';
import 'package:flareir/core/radiometry_engine.dart';
import 'package:flareir/core/thermal_filter.dart';
import 'package:flareir/core/thermal_frame.dart';
import 'package:flareir/ui/thermal_viewport.dart';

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

  test('Export spec preserves aspect ratios, colorbar rule, and even dimensions', () {
    final landPhoto = computeExportSpec(
      rotDeg: 0,
      mirror: false,
      viewMode: ThermalViewMode.msx,
      swapPip: false,
      hasVisible: true,
      showColorbar: true,
      isPhoto: true,
    );
    expect(landPhoto.frameW / landPhoto.frameH, closeTo(4 / 3, 1e-6));
    expect(landPhoto.includeColorbar, isTrue);
    expect(landPhoto.outputW.isEven, isTrue);
    expect(landPhoto.outputH.isEven, isTrue);
    expect(landPhoto.outputW, greaterThan(landPhoto.outputH));

    final landClean = computeExportSpec(
      rotDeg: 0,
      mirror: false,
      viewMode: ThermalViewMode.thermal,
      swapPip: false,
      hasVisible: true,
      showColorbar: false,
      isPhoto: true,
    );
    expect(landClean.includeColorbar, isFalse);
    expect(landClean.outputW, 1280);
    expect(landClean.outputH, 960);

    final visOnly = computeExportSpec(
      rotDeg: 90,
      mirror: false,
      viewMode: ThermalViewMode.visible,
      swapPip: false,
      hasVisible: true,
      showColorbar: true,
      isPhoto: false,
    );
    expect(visOnly.includeColorbar, isFalse);
    expect(visOnly.outputW, 720);
    expect(visOnly.outputH, 960);

    final splitLand = computeExportSpec(
      rotDeg: 0,
      mirror: false,
      viewMode: ThermalViewMode.split,
      swapPip: false,
      hasVisible: true,
      showColorbar: true,
      isPhoto: false,
    );
    expect(splitLand.splitSideBySide, isFalse);
    expect(splitLand.outputW.isEven, isTrue);
    expect(splitLand.outputH.isEven, isTrue);

    final splitPort = computeExportSpec(
      rotDeg: 90,
      mirror: false,
      viewMode: ThermalViewMode.split,
      swapPip: false,
      hasVisible: true,
      showColorbar: true,
      isPhoto: false,
    );
    expect(splitPort.splitSideBySide, isTrue);
    expect(splitPort.outputW.isEven, isTrue);
    expect(splitPort.outputH.isEven, isTrue);
  });

  test('placeMarkerPill stays inside frame, flips off edges, and avoids overlaps', () {
    const frame = Rect.fromLTWH(20, 20, 400, 300);
    const sz = Size(64, 14);
    final placed = <Rect>[];

    // Near top edge: must flip below anchor and stay inside frame.deflate(4)
    final hot = placeMarkerPill(
      anchor: const Offset(200, 22),
      textSize: sz,
      frameBounds: frame,
      placedRects: placed,
      preferAbove: true,
    );
    expect(hot.top, greaterThanOrEqualTo(frame.top + 4));
    expect(hot.right, lessThanOrEqualTo(frame.right - 4));
    expect(hot.bottom, lessThanOrEqualTo(frame.bottom - 4));
    placed.add(hot);

    // Cold marker right next to hot marker: must not overlap hot pill
    final cold = placeMarkerPill(
      anchor: const Offset(205, 24),
      textSize: sz,
      frameBounds: frame,
      placedRects: placed,
      preferAbove: false,
    );
    expect(cold.overlaps(hot), isFalse);
    expect(cold.left, greaterThanOrEqualTo(frame.left + 4));
    expect(cold.right, lessThanOrEqualTo(frame.right - 4));
    expect(cold.bottom, lessThanOrEqualTo(frame.bottom - 4));

    // Near right edge: must flip left of anchor
    final rightEdge = placeMarkerPill(
      anchor: Offset(frame.right - 10, 150),
      textSize: sz,
      frameBounds: frame,
      placedRects: const [],
      preferAbove: true,
    );
    expect(rightEdge.right, lessThanOrEqualTo(frame.right - 4));
    expect(rightEdge.left, lessThan(frame.right - 10));
  });

  test('SceneOverlayOptions separates capture defaults from live store', () {
    final store = CalibrationStore();
    store.showPip = false;
    store.showCenterMarker = false;
    store.showHotColdMarkers = false;

    final live = SceneOverlayOptions.fromLiveStore(store);
    final cap = SceneOverlayOptions.fromCaptureStore(store);

    expect(live.showPip, isFalse);
    expect(live.showCenterMarker, isFalse);
    expect(live.showHotColdMarkers, isFalse);
    expect(live.roundedCorners, isTrue);

    expect(cap.showColorbar, isTrue);
    expect(cap.showPip, isTrue);
    expect(cap.showCenterMarker, isTrue);
    expect(cap.showHotColdMarkers, isTrue);
    expect(cap.showSpots, isTrue);
    expect(cap.roundedCorners, isFalse);
  });

  test('computeLivePipRect docks in left gutter when wide, insets when narrow', () {
    // Ultrawide phone landscape: plenty of room to the left of the 4:3 frame.
    final docked = computeLivePipRect(
      viewportSize: const Size(905, 369),
      drawn: const Rect.fromLTWH(187, 14, 455, 341),
      pad: 14,
      rotDeg: 0,
    );
    expect(docked.left, 14);
    expect(docked.right, lessThanOrEqualTo(187 - 12));
    expect(docked.width / docked.height, closeTo(4 / 3, 1e-4));

    // Narrow portrait viewport: falls back to bottom-right corner inset.
    const narrowDrawn = Rect.fromLTWH(8, 120, 320, 426);
    final inset = computeLivePipRect(
      viewportSize: const Size(400, 700),
      drawn: narrowDrawn,
      pad: 8,
      rotDeg: 90,
    );
    expect(inset.left, greaterThan(narrowDrawn.left));
    expect(inset.right, closeTo(narrowDrawn.right - 10, 1e-4));
    expect(inset.bottom, closeTo(narrowDrawn.bottom - 10, 1e-4));
  });
}
