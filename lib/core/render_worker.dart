import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'calibration_store.dart';
import 'color_palette.dart';
import 'thermal_frame.dart';
import 'thermal_renderer.dart';
import 'calibration_solver.dart';

class RenderConfig {
  final ThermalPaletteId palette;
  final ThermalViewMode viewMode;
  final DenoiseLevel denoiseLevel;
  final bool destripeEnabled;
  final double minAutoSpanC;
  final double isothermThresholdC;
  final bool showPip;
  final double emissivity;
  final double reflectedTempC;
  final double tauEff;
  final double deltaW0;
  final double msxFovScale;
  final double msxFarDx;
  final double msxFarDy;
  final double msxParallaxVx;
  final double msxParallaxVy;
  final bool hasParallaxVector;
  final double msxParallaxT;
  final double msxStrength;
  final double blendOpacity;
  final List<int> badPixelIndices;
  final bool rangeLocked;
  final double lockMinC;
  final double lockMaxC;
  final bool alignPreview;
  final double alignScale;
  final double alignDx;
  final double alignDy;

  const RenderConfig({
    required this.palette,
    required this.viewMode,
    required this.denoiseLevel,
    required this.destripeEnabled,
    required this.minAutoSpanC,
    required this.isothermThresholdC,
    required this.showPip,
    required this.emissivity,
    required this.reflectedTempC,
    required this.tauEff,
    required this.deltaW0,
    required this.msxFovScale,
    required this.msxFarDx,
    required this.msxFarDy,
    required this.msxParallaxVx,
    required this.msxParallaxVy,
    required this.hasParallaxVector,
    required this.msxParallaxT,
    required this.msxStrength,
    required this.blendOpacity,
    required this.badPixelIndices,
    required this.rangeLocked,
    required this.lockMinC,
    required this.lockMaxC,
    required this.alignPreview,
    required this.alignScale,
    required this.alignDx,
    required this.alignDy,
  });

  factory RenderConfig.from(
    CalibrationStore s, {
    required bool rangeLocked,
    required double lockMinC,
    required double lockMaxC,
    required bool alignPreview,
    required double alignScale,
    required double alignDx,
    required double alignDy,
  }) =>
      RenderConfig(
        palette: s.palette,
        viewMode: s.viewMode,
        denoiseLevel: s.denoiseLevel,
        destripeEnabled: s.destripeEnabled,
        minAutoSpanC: s.minAutoSpanC,
        isothermThresholdC: s.isothermThresholdC,
        showPip: s.showPip,
        emissivity: s.emissivity,
        reflectedTempC: s.reflectedTempC,
        tauEff: s.tauEff,
        deltaW0: s.deltaW0,
        msxFovScale: s.msxFovScale,
        msxFarDx: s.msxFarDx,
        msxFarDy: s.msxFarDy,
        msxParallaxVx: s.msxParallaxVx,
        msxParallaxVy: s.msxParallaxVy,
        hasParallaxVector: s.hasParallaxVector,
        msxParallaxT: s.msxParallaxT,
        msxStrength: s.msxStrength,
        blendOpacity: s.blendOpacity,
        badPixelIndices: List<int>.from(s.badPixelIndices),
        rangeLocked: rangeLocked,
        lockMinC: lockMinC,
        lockMaxC: lockMaxC,
        alignPreview: alignPreview,
        alignScale: alignScale,
        alignDx: alignDx,
        alignDy: alignDy,
      );

  void applyTo(CalibrationStore s, ThermalRenderer r) {
    s.palette = palette;
    s.viewMode = viewMode;
    s.denoiseLevel = denoiseLevel;
    s.destripeEnabled = destripeEnabled;
    s.minAutoSpanC = minAutoSpanC;
    s.isothermThresholdC = isothermThresholdC;
    s.showPip = showPip;
    s.emissivity = emissivity;
    s.reflectedTempC = reflectedTempC;
    s.tauEff = tauEff;
    s.deltaW0 = deltaW0;
    s.msxFovScale = msxFovScale;
    s.msxFarDx = msxFarDx;
    s.msxFarDy = msxFarDy;
    s.msxParallaxVx = msxParallaxVx;
    s.msxParallaxVy = msxParallaxVy;
    s.hasParallaxVector = hasParallaxVector;
    s.msxParallaxT = msxParallaxT;
    s.msxStrength = msxStrength;
    s.blendOpacity = blendOpacity;
    s.badPixelIndices = badPixelIndices;
    r.rangeLocked = rangeLocked;
    r.lockMinC = lockMinC;
    r.lockMaxC = lockMaxC;
    r.alignPreview = alignPreview;
    r.alignScale = alignScale;
    r.alignDx = alignDx;
    r.alignDy = alignDy;
  }
}

/// Runs ALL heavy frame math (visible JPEG decode, resize, Sobel/MSX, Planck LUT,
/// temporal/bilateral denoise, bicubic upscale) off the main UI isolate so the UI
/// stays locked at full 60/120 Hz regardless of camera frame rate.
class RenderWorker {
  Isolate? _isolate;
  ReceivePort? _rx;
  SendPort? _tx;
  bool _busy = false;
  Map<String, Object?>? _queued;
  final _outCtrl = StreamController<RenderOutput>.broadcast();
  final _snapCtrl = StreamController<MsxAlignResult?>.broadcast();

  Stream<RenderOutput> get results => _outCtrl.stream;

  Future<void> start() async {
    _rx = ReceivePort();
    _rx!.listen((msg) {
      if (msg is SendPort) {
        _tx = msg;
        _flush();
      } else if (msg is Map) {
        final kind = msg['kind'] as String?;
        if (kind == 'frame') {
          _busy = false;
          final mainRgba = (msg['mainRgba'] as TransferableTypedData).materialize().asUint8List();
          final visT = msg['visRgba'] as TransferableTypedData?;
          final tempBytes = (msg['tempGrid'] as TransferableTypedData).materialize().asUint8List();
          _outCtrl.add(RenderOutput(
            mainRgba: mainRgba,
            outW: msg['outW'] as int,
            outH: msg['outH'] as int,
            visRgba: visT?.materialize().asUint8List(),
            visW: msg['visW'] as int,
            visH: msg['visH'] as int,
            tempGridC: Float32List.view(tempBytes.buffer, tempBytes.offsetInBytes, tempBytes.length ~/ 4),
            thermalW: msg['thermalW'] as int,
            thermalH: msg['thermalH'] as int,
            spanMinC: msg['spanMinC'] as double,
            spanMaxC: msg['spanMaxC'] as double,
            minTempC: msg['minTempC'] as double,
            maxTempC: msg['maxTempC'] as double,
            minX: msg['minX'] as int,
            minY: msg['minY'] as int,
            maxX: msg['maxX'] as int,
            maxY: msg['maxY'] as int,
            centerTempC: msg['centerTempC'] as double,
            housingTempK: msg['housingTempK'] as double,
            secondsSinceFfc: msg['secondsSinceFfc'] as double?,
            ffcState: msg['ffcState'] as String,
            frameSeq: msg['frameSeq'] as int,
          ));
          _flush();
        } else if (kind == 'snap') {
          final ok = msg['ok'] == true;
          _snapCtrl.add(ok
              ? MsxAlignResult(
                  msg['scale'] as double,
                  msg['dx'] as double,
                  msg['dy'] as double,
                  msg['score'] as double,
                )
              : null);
        }
      }
    });
    _isolate = await Isolate.spawn(_workerMain, _rx!.sendPort);
  }

  void submit(ThermalFrame frame, RenderConfig cfg, {required bool frozen, required bool resetTemporal}) {
    _queued = {
      'kind': 'render',
      'thermalBin': frame.rawThermalBin,
      'visibleJpeg': frame.visibleJpeg,
      'seq': frame.frameSeq,
      'ffcState': frame.ffcState,
      'statusJson': frame.statusJson,
      'shutterK': frame.shutterTempK,
      'cfg': cfg,
      'frozen': frozen,
      'resetTemporal': resetTemporal,
    };
    _flush();
  }

  void resetTemporal() {
    _tx?.send({'kind': 'reset'});
  }

  Future<MsxAlignResult?> requestAutoSnap(double initScale, double initDx, double initDy) async {
    final tx = _tx;
    if (tx == null) return null;
    final fut = _snapCtrl.stream.first.timeout(
      const Duration(seconds: 3),
      onTimeout: () => null,
    );
    tx.send({
      'kind': 'snap',
      'scale': initScale,
      'dx': initDx,
      'dy': initDy,
    });
    return fut;
  }

  void _flush() {
    if (_busy || _tx == null || _queued == null) return;
    final job = _queued!;
    _queued = null;
    _busy = true;
    _tx!.send(job);
  }

  void dispose() {
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _rx?.close();
    _rx = null;
    _tx = null;
    _outCtrl.close();
    _snapCtrl.close();
  }
}

void _workerMain(SendPort mainPort) {
  final rx = ReceivePort();
  mainPort.send(rx.sendPort);

  final store = CalibrationStore();
  final renderer = ThermalRenderer();
  RenderOutput? lastOut;

  rx.listen((msg) {
    if (msg is! Map) return;
    final kind = msg['kind'] as String?;
    if (kind == 'reset') {
      renderer.resetTemporal();
      return;
    }
    if (kind == 'snap') {
      final out = lastOut;
      final vg = renderer.msx.visGradMag;
      if (out == null || vg == null || renderer.msx.visWidth <= 0) {
        mainPort.send({'kind': 'snap', 'ok': false});
        return;
      }
      final res = CalibrationSolver.refineMsxAlignment(
        out.tempGridC, out.thermalW, out.thermalH,
        vg, renderer.msx.visWidth, renderer.msx.visHeight,
        msg['scale'] as double, msg['dx'] as double, msg['dy'] as double,
      );
      mainPort.send({
        'kind': 'snap',
        'ok': true,
        'scale': res.scale,
        'dx': res.offsetX,
        'dy': res.offsetY,
        'score': res.score,
      });
      return;
    }
    if (kind == 'render') {
      if (msg['resetTemporal'] == true) {
        renderer.resetTemporal();
      }
      final cfg = msg['cfg'] as RenderConfig;
      cfg.applyTo(store, renderer);

      final frame = ThermalFrame.fromRawBytes(
        msg['thermalBin'] as Uint8List,
        msg['visibleJpeg'] as Uint8List?,
        seq: msg['seq'] as int,
        ffcState: msg['ffcState'] as String,
        statusJson: msg['statusJson'] as String,
        shutterTempK: msg['shutterK'] as double?,
      );
      final out = renderer.render(frame, store, frozen: msg['frozen'] == true);
      lastOut = out;

      final tempBytes = out.tempGridC.buffer.asUint8List(
        out.tempGridC.offsetInBytes, out.tempGridC.lengthInBytes,
      );
      mainPort.send({
        'kind': 'frame',
        'mainRgba': TransferableTypedData.fromList([out.mainRgba]),
        'outW': out.outW,
        'outH': out.outH,
        'visRgba': out.visRgba != null ? TransferableTypedData.fromList([out.visRgba!]) : null,
        'visW': out.visW,
        'visH': out.visH,
        'tempGrid': TransferableTypedData.fromList([tempBytes]),
        'thermalW': out.thermalW,
        'thermalH': out.thermalH,
        'spanMinC': out.spanMinC,
        'spanMaxC': out.spanMaxC,
        'minTempC': out.minTempC,
        'maxTempC': out.maxTempC,
        'minX': out.minX,
        'minY': out.minY,
        'maxX': out.maxX,
        'maxY': out.maxY,
        'centerTempC': out.centerTempC,
        'housingTempK': out.housingTempK,
        'secondsSinceFfc': out.secondsSinceFfc,
        'ffcState': out.ffcState,
        'frameSeq': out.frameSeq,
      });
    }
  });
}
