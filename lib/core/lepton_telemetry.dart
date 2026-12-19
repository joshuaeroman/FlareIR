import 'dart:typed_data';
import 'dart:math' as math;

class Rbfo {
  final double r;
  final double b;
  final double f;
  final double o;

  const Rbfo(this.r, this.b, this.f, this.o);

  bool get isValid =>
      r.isFinite &&
      b.isFinite &&
      f.isFinite &&
      o.isFinite &&
      r > 1000.0 &&
      b > 500.0 &&
      b < 5000.0 &&
      f > 0.1 &&
      f < 10.0;

  double tempKToRadiance(double tempK) {
    final denom = math.exp(b / tempK) - f;
    if (denom <= 0.0) return 0.0;
    return r / denom;
  }

  double radianceToTempK(double w) {
    if (w <= 1e-6) return double.nan;
    final ratio = r / w + f;
    if (ratio <= 1.0) return double.nan;
    return b / math.log(ratio);
  }

  double rawToTempK(double raw) => radianceToTempK(raw - o);

  Map<String, double> toJson() => {'r': r, 'b': b, 'f': f, 'o': o};
}

class LeptonTelemetry {
  final bool valid;
  final int revision;
  final int uptimeMs;
  final int statusBits;
  final int ffcStateBits;
  final int frameCounter;
  final int frameMeanRaw;

  final double fpaTempK;
  final double housingTempK;
  final double fpaTempAtFfcK;
  final double housingTempAtFfcK;
  final int lastFfcTimeMs;

  final Rbfo? highGainExternal;
  final Rbfo? highGainInternal;
  final Rbfo? lowGainExternal;
  final Rbfo? lowGainInternal;

  final double coreEmissivity;
  final double coreBgTempK;

  final double spotMeanK;
  final double spotMaxK;
  final double spotMinK;
  final int spotPopulation;
  final int spotRow1, spotCol1, spotRow2, spotCol2;

  const LeptonTelemetry({
    required this.valid,
    required this.revision,
    required this.uptimeMs,
    required this.statusBits,
    required this.ffcStateBits,
    required this.frameCounter,
    required this.frameMeanRaw,
    required this.fpaTempK,
    required this.housingTempK,
    required this.fpaTempAtFfcK,
    required this.housingTempAtFfcK,
    required this.lastFfcTimeMs,
    this.highGainExternal,
    this.highGainInternal,
    this.lowGainExternal,
    this.lowGainInternal,
    required this.coreEmissivity,
    required this.coreBgTempK,
    required this.spotMeanK,
    required this.spotMaxK,
    required this.spotMinK,
    required this.spotPopulation,
    required this.spotRow1,
    required this.spotCol1,
    required this.spotRow2,
    required this.spotCol2,
  });

  static const empty = LeptonTelemetry(
    valid: false,
    revision: 0,
    uptimeMs: 0,
    statusBits: 0,
    ffcStateBits: 0,
    frameCounter: 0,
    frameMeanRaw: 0,
    fpaTempK: double.nan,
    housingTempK: double.nan,
    fpaTempAtFfcK: double.nan,
    housingTempAtFfcK: double.nan,
    lastFfcTimeMs: 0,
    coreEmissivity: 1.0,
    coreBgTempK: 295.15,
    spotMeanK: double.nan,
    spotMaxK: double.nan,
    spotMinK: double.nan,
    spotPopulation: 0,
    spotRow1: 0,
    spotCol1: 0,
    spotRow2: 0,
    spotCol2: 0,
  );

  double get secondsSinceFfc {
    if (!valid || uptimeMs < lastFfcTimeMs) return double.nan;
    return (uptimeMs - lastFfcTimeMs) / 1000.0;
  }

  Rbfo? selectActiveInternalRbfo(Uint16List activeRaw, int width, int height) {
    final hg = highGainInternal;
    final lg = lowGainInternal;
    if (hg == null || !hg.isValid) {
      return (lg != null && lg.isValid) ? lg : null;
    }
    if (lg == null || !lg.isValid) return hg;

    if (spotPopulation > 0 &&
        spotMeanK.isFinite &&
        spotMeanK > 100.0 &&
        spotRow1 >= 0 &&
        spotRow2 < height &&
        spotCol1 >= 0 &&
        spotCol2 < width &&
        spotRow2 >= spotRow1 &&
        spotCol2 >= spotCol1) {
      double sum = 0.0;
      int cnt = 0;
      for (int r = spotRow1; r <= spotRow2; r++) {
        for (int c = spotCol1; c <= spotCol2; c++) {
          sum += activeRaw[r * width + c];
          cnt++;
        }
      }
      if (cnt > 0) {
        final meanRaw = sum / cnt;
        final hiT = hg.rawToTempK(meanRaw);
        final loT = lg.rawToTempK(meanRaw);
        final hiErr = hiT.isFinite ? (hiT - spotMeanK).abs() : double.infinity;
        final loErr = loT.isFinite ? (loT - spotMeanK).abs() : double.infinity;
        if (loErr + 0.5 < hiErr && loErr < 10.0) return lg;
      }
    }
    return hg;
  }

  static LeptonTelemetry parse(
    Uint8List buf,
    int thermalOff,
    int thermalSize,
    int activeHeight,
    int strideWords,
  ) {
    final totalRows = thermalSize ~/ (strideWords * 2);
    if (totalRows < activeHeight + 3 || strideWords < 82) {
      return empty;
    }
    final bd = ByteData.sublistView(buf, thermalOff, thermalOff + thermalSize);
    int u16(int rowOff, int w) => bd.getUint16(rowOff + w * 2, Endian.little);
    int u32(int rowOff, int w) =>
        u16(rowOff, w) | (u16(rowOff, w + 1) << 16);
    int i32(int rowOff, int w) {
      final v = u32(rowOff, w);
      return v >= 0x80000000 ? v - 0x100000000 : v;
    }

    Rbfo readRbfo(int rowOff, int w) => Rbfo(
          u32(rowOff, w).toDouble(),
          u32(rowOff, w + 2) / 1000.0,
          u32(rowOff, w + 4) / 1000.0,
          i32(rowOff, w + 6) / 1000.0,
        );

    final rowA = activeHeight * strideWords * 2 + 4;
    final rowB = (activeHeight + 1) * strideWords * 2 + 4;
    final rowC = (activeHeight + 2) * strideWords * 2 + 4;

    final statusBits = u32(rowA, 3);
    final hgExt = readRbfo(rowB, 3);
    final hgInt = readRbfo(rowB, 11);
    final lgExt = readRbfo(rowC, 32);
    final lgInt = readRbfo(rowC, 40);

    return LeptonTelemetry(
      valid: hgInt.isValid || lgInt.isValid,
      revision: u16(rowA, 0),
      uptimeMs: u32(rowA, 1),
      statusBits: statusBits,
      ffcStateBits: (statusBits >> 4) & 0x3,
      frameCounter: u32(rowA, 20),
      frameMeanRaw: u16(rowA, 22),
      fpaTempK: u16(rowA, 24) / 100.0,
      housingTempK: u16(rowA, 26) / 100.0,
      fpaTempAtFfcK: u16(rowA, 29) / 100.0,
      lastFfcTimeMs: u32(rowA, 30),
      housingTempAtFfcK: u16(rowA, 32) / 100.0,
      highGainExternal: hgExt,
      highGainInternal: hgInt,
      lowGainExternal: lgExt,
      lowGainInternal: lgInt,
      coreEmissivity: u16(rowB, 19) / 8192.0,
      coreBgTempK: u16(rowB, 20) / 100.0,
      spotMeanK: u16(rowC, 50) / 100.0,
      spotMaxK: u16(rowC, 51) / 100.0,
      spotMinK: u16(rowC, 52) / 100.0,
      spotPopulation: u16(rowC, 53),
      spotRow1: u16(rowC, 54),
      spotCol1: u16(rowC, 55),
      spotRow2: u16(rowC, 56),
      spotCol2: u16(rowC, 57),
    );
  }
}
