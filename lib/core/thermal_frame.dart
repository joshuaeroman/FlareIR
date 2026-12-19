import 'dart:typed_data';
import 'lepton_telemetry.dart';

class ThermalFrame {
  final int width;
  final int height;
  final Uint16List rawPixels;
  final Uint8List rawThermalBin;
  final Uint8List? visibleJpeg;
  final LeptonTelemetry telemetry;
  final String statusJson;
  final double? shutterTempK;
  final String ffcState;
  final int timestampMs;
  final int frameSeq;

  const ThermalFrame({
    required this.width,
    required this.height,
    required this.rawPixels,
    required this.rawThermalBin,
    required this.visibleJpeg,
    required this.telemetry,
    required this.statusJson,
    required this.shutterTempK,
    required this.ffcState,
    required this.timestampMs,
    required this.frameSeq,
  });

  double get effectiveHousingTempK {
    if (telemetry.valid &&
        telemetry.housingTempK.isFinite &&
        telemetry.housingTempK > 200.0) {
      return telemetry.housingTempK;
    }
    if (shutterTempK != null &&
        shutterTempK!.isFinite &&
        shutterTempK! > 200.0) {
      return shutterTempK!;
    }
    return 298.15;
  }

  bool get isFfcValidRad => ffcState == 'FFC_VALID_RAD';

  /// Build a ThermalFrame from a raw thermal payload + optional visible JPEG.
  static ThermalFrame fromRawBytes(
    Uint8List thermalBin,
    Uint8List? visibleJpeg, {
    int seq = 0,
    String ffcState = 'FFC_VALID_RAD',
    String statusJson = '',
    double? shutterTempK,
  }) {
    int width = 80;
    int height = 60;
    int stride = 82;
    if (thermalBin.length >= 164 * 120 * 2) {
      width = 160;
      height = 120;
      stride = 164;
    }
    final raw = Uint16List(width * height);
    if (thermalBin.length >= stride * height * 2) {
      final bd = ByteData.sublistView(thermalBin);
      for (int y = 0; y < height; y++) {
        final rowByte = y * stride * 2;
        for (int x = 0; x < width; x++) {
          raw[y * width + x] = bd.getUint16(rowByte + (x + 2) * 2, Endian.little);
        }
      }
    }
    final telem = LeptonTelemetry.parse(
      thermalBin,
      0,
      thermalBin.length,
      height,
      stride,
    );
    return ThermalFrame(
      width: width,
      height: height,
      rawPixels: raw,
      rawThermalBin: thermalBin,
      visibleJpeg: visibleJpeg,
      telemetry: telem,
      statusJson: statusJson,
      shutterTempK: shutterTempK ?? (telem.valid ? telem.housingTempK : null),
      ffcState: ffcState,
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      frameSeq: seq,
    );
  }
}

class CameraDeviceInfo {
  final String serialBoard;
  final String serialLepton;
  final String fwOperational;
  final String fwLepton;
  final bool autoShutter;
  final int batteryPct;
  final double batteryVolts;
  final String chargingState;
  final int chargingCurrentMa;

  const CameraDeviceInfo({
    this.serialBoard = '',
    this.serialLepton = '',
    this.fwOperational = '',
    this.fwLepton = '',
    this.autoShutter = true,
    this.batteryPct = -1,
    this.batteryVolts = double.nan,
    this.chargingState = '',
    this.chargingCurrentMa = 0,
  });

  bool get isCharging =>
      chargingState.isNotEmpty && !chargingState.contains('NoCharging');
}
