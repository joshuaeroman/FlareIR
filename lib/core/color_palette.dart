import 'dart:typed_data';

enum ThermalPaletteId {
  ironbow('IRONBOW', 'Ironbow'),
  turbo('TURBO', 'Turbo'),
  inferno('INFERNO', 'Inferno'),
  arctic('ARCTIC', 'Arctic'),
  whiteHot('WHITE_HOT', 'White Hot'),
  blackHot('BLACK_HOT', 'Black Hot'),
  hotAlert('HOT_ALERT', 'Hot Alert');

  final String id;
  final String label;
  const ThermalPaletteId(this.id, this.label);

  bool get isIsotherm => this == ThermalPaletteId.hotAlert;

  static ThermalPaletteId byId(String? id) {
    if (id != null) {
      for (final p in values) {
        if (p.id.toUpperCase() == id.toUpperCase()) return p;
      }
    }
    return ThermalPaletteId.ironbow;
  }
}

class ColorPalette {
  static final Map<ThermalPaletteId, Uint32List> _luts = {
    ThermalPaletteId.ironbow: _build([
      [0, 0, 0], [32, 0, 76], [106, 0, 145], [186, 12, 112],
      [235, 62, 35], [255, 145, 0], [255, 224, 52], [255, 255, 235],
    ]),
    ThermalPaletteId.turbo: _build([
      [48, 18, 59], [69, 91, 205], [40, 188, 235], [84, 240, 152],
      [193, 245, 58], [253, 179, 54], [228, 70, 22], [122, 4, 3],
    ]),
    ThermalPaletteId.inferno: _build([
      [0, 0, 4], [40, 11, 84], [101, 21, 110], [159, 42, 99],
      [212, 72, 66], [245, 125, 21], [250, 193, 39], [252, 255, 164],
    ]),
    ThermalPaletteId.arctic: _build([
      [10, 16, 68], [24, 72, 168], [38, 164, 224], [168, 232, 246],
      [248, 248, 240], [255, 206, 98], [245, 112, 28], [180, 24, 14],
    ]),
    ThermalPaletteId.whiteHot: _build([
      [0, 0, 0], [255, 255, 255],
    ]),
    ThermalPaletteId.blackHot: _build([
      [255, 255, 255], [0, 0, 0],
    ]),
    ThermalPaletteId.hotAlert: _build([
      [0, 0, 0], [140, 140, 140], [210, 210, 210],
      [255, 32, 0], [255, 235, 32],
    ]),
  };

  static Uint32List lutOf(ThermalPaletteId p) => _luts[p]!;

  /// Returns packed RGBA8888 (R in low byte, A in high byte — little-endian for Flutter ui.decodeImageFromPixels RGBA).
  static int mapRgba(
    ThermalPaletteId p,
    double norm01,
    double tempC,
    double isothermThresholdC,
  ) {
    if (p == ThermalPaletteId.hotAlert) {
      final g = (norm01 * 210.0).round().clamp(0, 255);
      if (tempC < isothermThresholdC) {
        return 0xFF000000 | (g << 16) | (g << 8) | g;
      }
      final hot = ((tempC - isothermThresholdC) / 10.0).clamp(0.0, 1.0);
      final gr = (32 + 215 * hot).round();
      final b = (24 * hot).round();
      return 0xFF000000 | (b << 16) | (gr << 8) | 255;
    }
    final idx = (norm01 * 255.0).round().clamp(0, 255);
    return _luts[p]![idx];
  }

  /// Convert packed RGBA8888 (R low byte) to Flutter ARGB Color int.
  static int rgbaToArgbColor(int rgba) {
    final r = rgba & 0xFF;
    final g = (rgba >> 8) & 0xFF;
    final b = (rgba >> 16) & 0xFF;
    return 0xFF000000 | (r << 16) | (g << 8) | b;
  }

  static Uint32List _build(List<List<int>> stops) {
    final lut = Uint32List(256);
    final segs = stops.length - 1;
    for (int i = 0; i < 256; i++) {
      final pos = (i / 255.0) * segs;
      final idx = pos.floor().clamp(0, segs - 1);
      final t = pos - idx;
      final a = stops[idx];
      final b = stops[idx + 1];
      final r = (a[0] + (b[0] - a[0]) * t).round();
      final g = (a[1] + (b[1] - a[1]) * t).round();
      final bl = (a[2] + (b[2] - a[2]) * t).round();
      lut[i] = 0xFF000000 | (bl << 16) | (g << 8) | r; // RGBA bytes in LE
    }
    return lut;
  }
}
