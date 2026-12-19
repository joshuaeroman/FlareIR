import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'color_palette.dart';
import 'radiometry_engine.dart';

enum ThermalViewMode {
  msx('MSX'),
  thermal('Thermal'),
  visible('Visible'),
  blend('Blend'),
  split('Split');

  final String label;
  const ThermalViewMode(this.label);
}

enum DenoiseLevel {
  off('Off', 1.0, 0),
  smooth('Smooth', 0.30, 1),
  max('Max', 0.16, 2);

  final String label;
  final double emaAlpha;
  final int bilateralStrength;
  const DenoiseLevel(this.label, this.emaAlpha, this.bilateralStrength);
}

class CalibrationStore extends ChangeNotifier {
  SharedPreferences? _prefs;

  bool useFahrenheit = defaultUseFahrenheit();
  ThermalPaletteId palette = ThermalPaletteId.ironbow;
  ThermalViewMode viewMode = ThermalViewMode.msx;
  DenoiseLevel denoiseLevel = DenoiseLevel.smooth;
  bool destripeEnabled = true;
  double minAutoSpanC = 4.0;
  double isothermThresholdC = 45.0;

  int baseMountDeg = Platform.isLinux ? 0 : 90;
  bool selfieMirror = false;
  bool showCenterMarker = true;
  bool showHotColdMarkers = true;
  bool showPip = true;
  bool captureShowColorbar = true;
  bool captureShowPip = true;
  bool captureShowCenterMarker = true;
  bool captureShowHotColdMarkers = true;
  bool captureShowSpots = true;
  bool captureRoundedCorners = false;
  bool saveRawBundle = true;
  bool saveLocation = true;
  bool recordMicAudio = true;

  double emissivity = 0.95;
  double reflectedTempC = 22.0;

  String tempCalMode = 'FACTORY';
  double tauEff = 1.0;
  double deltaW0 = 0.0;
  String tempCalSummary = 'Factory';

  double msxFovScale = 1.48;
  double msxFarDx = 0.0;
  double msxFarDy = 0.0;
  double msxParallaxVx = 0.0;
  double msxParallaxVy = 0.0;
  bool hasParallaxVector = false;
  double msxParallaxT = 0.0;
  double msxStrength = 0.55;
  double blendOpacity = 0.55;

  List<int> badPixelIndices = const [];
  double lastNetdMk = -1;

  static bool defaultUseFahrenheit() {
    try {
      final loc = Platform.localeName; // e.g. en_US.UTF-8 or en-US
      final parts = loc.split(RegExp(r'[_.\-]'));
      String country = '';
      for (int i = 1; i < parts.length; i++) {
        if (parts[i].length == 2 && parts[i].toUpperCase() == parts[i]) {
          country = parts[i].toUpperCase();
          break;
        }
      }
      if (country.isEmpty) return true;
      return const {'US', 'BS', 'BZ', 'KY', 'PW', 'FM', 'MH', 'LR'}
          .contains(country);
    } catch (_) {
      return true;
    }
  }

  Future<void> init() async {
    _prefs = await SharedPreferences.getInstance();
    final p = _prefs!;
    useFahrenheit = p.getBool('use_f') ?? defaultUseFahrenheit();
    palette = ThermalPaletteId.byId(p.getString('palette'));
    viewMode = ThermalViewMode.values.firstWhere(
      (e) => e.name == p.getString('view_mode'),
      orElse: () => ThermalViewMode.msx,
    );
    denoiseLevel = DenoiseLevel.values.firstWhere(
      (e) => e.name == p.getString('denoise'),
      orElse: () => DenoiseLevel.smooth,
    );
    destripeEnabled = p.getBool('destripe') ?? true;
    minAutoSpanC = p.getDouble('min_span_c') ?? 4.0;
    isothermThresholdC = p.getDouble('isotherm_c') ?? 45.0;
    baseMountDeg = p.getInt('base_mount_deg') ?? (Platform.isLinux ? 0 : 90);
    selfieMirror = p.getBool('selfie_mirror') ?? false;
    showCenterMarker = p.getBool('show_center') ?? true;
    showHotColdMarkers = p.getBool('show_hot_cold') ?? true;
    showPip = p.getBool('show_pip') ?? true;
    captureShowColorbar = p.getBool('capture_colorbar') ?? true;
    captureShowPip = p.getBool('capture_pip') ?? true;
    captureShowCenterMarker = p.getBool('capture_center') ?? true;
    captureShowHotColdMarkers = p.getBool('capture_hot_cold') ?? true;
    captureShowSpots = p.getBool('capture_spots') ?? true;
    captureRoundedCorners = p.getBool('capture_rounded') ?? false;
    saveRawBundle = p.getBool('save_raw_bundle') ?? true;
    saveLocation = p.getBool('save_location') ?? true;
    recordMicAudio = p.getBool('record_mic') ?? true;
    emissivity = p.getDouble('emissivity') ?? 0.95;
    reflectedTempC = p.getDouble('bg_temp_c') ?? 22.0;

    tempCalMode = p.getString('temp_cal_mode') ?? 'FACTORY';
    tauEff = p.getDouble('tau_eff') ?? 1.0;
    deltaW0 = p.getDouble('delta_w0') ?? 0.0;
    tempCalSummary = p.getString('temp_cal_summary') ?? 'Factory';

    msxFovScale = p.getDouble('msx_scale') ?? 1.48;
    msxFarDx = p.getDouble('msx_far_dx') ?? 0.0;
    msxFarDy = p.getDouble('msx_far_dy') ?? 0.0;
    msxParallaxVx = p.getDouble('msx_pvx') ?? 0.0;
    msxParallaxVy = p.getDouble('msx_pvy') ?? 0.0;
    hasParallaxVector = p.getBool('msx_has_pvec') ?? false;
    msxParallaxT = p.getDouble('msx_pt') ?? 0.0;
    msxStrength = p.getDouble('msx_strength') ?? 0.55;
    blendOpacity = p.getDouble('blend_opacity') ?? 0.55;

    final bpStr = p.getString('bad_pixels') ?? '';
    badPixelIndices = bpStr.trim().isEmpty
        ? const []
        : bpStr.split(',').map((e) => int.tryParse(e.trim())).whereType<int>().toList();
    lastNetdMk = p.getDouble('last_netd_mk') ?? -1;
    notifyListeners();
  }

  void save({bool notify = true}) {
    final p = _prefs;
    if (p != null) {
      p.setBool('use_f', useFahrenheit);
      p.setString('palette', palette.id);
      p.setString('view_mode', viewMode.name);
      p.setString('denoise', denoiseLevel.name);
      p.setBool('destripe', destripeEnabled);
      p.setDouble('min_span_c', minAutoSpanC);
      p.setDouble('isotherm_c', isothermThresholdC);
      p.setInt('base_mount_deg', baseMountDeg);
      p.setBool('selfie_mirror', selfieMirror);
      p.setBool('show_center', showCenterMarker);
      p.setBool('show_hot_cold', showHotColdMarkers);
      p.setBool('show_pip', showPip);
      p.setBool('capture_colorbar', captureShowColorbar);
      p.setBool('capture_pip', captureShowPip);
      p.setBool('capture_center', captureShowCenterMarker);
      p.setBool('capture_hot_cold', captureShowHotColdMarkers);
      p.setBool('capture_spots', captureShowSpots);
      p.setBool('capture_rounded', captureRoundedCorners);
      p.setBool('save_raw_bundle', saveRawBundle);
      p.setBool('save_location', saveLocation);
      p.setBool('record_mic', recordMicAudio);
      p.setDouble('emissivity', emissivity);
      p.setDouble('bg_temp_c', reflectedTempC);
      p.setDouble('msx_pt', msxParallaxT);
      p.setDouble('msx_strength', msxStrength);
      p.setDouble('blend_opacity', blendOpacity);
    }
    if (notify) notifyListeners();
  }

  void saveTempCalibration(String mode, double tau, double dw0, String summary) {
    tempCalMode = mode;
    tauEff = tau;
    deltaW0 = dw0;
    tempCalSummary = summary;
    _prefs?.setString('temp_cal_mode', mode);
    _prefs?.setDouble('tau_eff', tau);
    _prefs?.setDouble('delta_w0', dw0);
    _prefs?.setString('temp_cal_summary', summary);
    notifyListeners();
  }

  void resetTempCalibration() => saveTempCalibration('FACTORY', 1.0, 0.0, 'Factory');

  void saveMsxAlignment(
    double scale,
    double farDx,
    double farDy,
    double pvx,
    double pvy,
    bool hasPvec,
  ) {
    msxFovScale = scale;
    msxFarDx = farDx;
    msxFarDy = farDy;
    msxParallaxVx = pvx;
    msxParallaxVy = pvy;
    hasParallaxVector = hasPvec;
    _prefs?.setDouble('msx_scale', scale);
    _prefs?.setDouble('msx_far_dx', farDx);
    _prefs?.setDouble('msx_far_dy', farDy);
    _prefs?.setDouble('msx_pvx', pvx);
    _prefs?.setDouble('msx_pvy', pvy);
    _prefs?.setBool('msx_has_pvec', hasPvec);
    notifyListeners();
  }

  void resetMsxAlignment() {
    msxParallaxT = 0;
    _prefs?.setDouble('msx_pt', 0);
    saveMsxAlignment(1.48, 0, 0, 0, 0, false);
  }

  void saveSensorHealth(List<int> indices, double netdMk) {
    badPixelIndices = List<int>.from(indices);
    lastNetdMk = netdMk;
    _prefs?.setString('bad_pixels', badPixelIndices.join(','));
    _prefs?.setDouble('last_netd_mk', netdMk);
    notifyListeners();
  }

  void resetSensorHealth() => saveSensorHealth(const [], -1);

  double get activeMsxDx =>
      msxFarDx + (hasParallaxVector ? msxParallaxT * msxParallaxVx : msxParallaxT * 0.08);
  double get activeMsxDy =>
      msxFarDy + (hasParallaxVector ? msxParallaxT * msxParallaxVy : 0.0);

  String get msxStatusText {
    final aligned = msxFarDx.abs() > 0.001 ||
        msxFarDy.abs() > 0.001 ||
        (msxFovScale - 1.48).abs() > 0.01;
    if (hasParallaxVector) return 'Aligned + Parallax';
    if (aligned) return 'Aligned';
    return 'Default';
  }

  String get sensorHealthStatusText {
    if (lastNetdMk < 0) return 'Not checked';
    return '${badPixelIndices.length} bad px • ${lastNetdMk.toStringAsFixed(0)} mK';
  }

  String formatTemp(double tempC) {
    if (!tempC.isFinite) return '--';
    if (useFahrenheit) {
      return '${RadiometryEngine.cToF(tempC).toStringAsFixed(1)}°F';
    }
    return '${tempC.toStringAsFixed(1)}°C';
  }
}
