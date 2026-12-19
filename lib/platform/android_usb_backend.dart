import 'dart:async';
import 'package:flutter/services.dart';
import '../core/thermal_frame.dart';
import 'camera_backend.dart';

class AndroidUsbBackend implements CameraBackend {
  static const _methods = MethodChannel('com.joshuaroman.flareir/control');
  static const _events = EventChannel('com.joshuaroman.flareir/frames');

  final _framesCtrl = StreamController<ThermalFrame>.broadcast();
  final _infoCtrl = StreamController<CameraDeviceInfo>.broadcast();
  final _statusCtrl = StreamController<String>.broadcast();
  final _rotCtrl = StreamController<int>.broadcast();

  StreamSubscription? _sub;
  bool _live = false;

  @override
  Stream<ThermalFrame> get frames => _framesCtrl.stream;
  @override
  Stream<CameraDeviceInfo> get deviceInfo => _infoCtrl.stream;
  @override
  Stream<String> get status => _statusCtrl.stream;
  @override
  Stream<int> get displayRotationDeg => _rotCtrl.stream;
  @override
  bool get isLiveHardware => _live;

  @override
  Future<void> start() async {
    _sub?.cancel();
    _sub = _events.receiveBroadcastStream().listen((event) {
      if (event is! Map) return;
      final kind = event['kind'] as String?;
      if (kind == 'status') {
        _statusCtrl.add(event['text'] as String? ?? '');
      } else if (kind == 'live') {
        _live = event['value'] == true;
      } else if (kind == 'rotation') {
        _rotCtrl.add((event['deg'] as num?)?.toInt() ?? 0);
      } else if (kind == 'info') {
        _infoCtrl.add(CameraDeviceInfo(
          serialBoard: event['serialBoard'] as String? ?? '',
          serialLepton: event['serialLepton'] as String? ?? '',
          fwOperational: event['fwOp'] as String? ?? '',
          fwLepton: event['fwLep'] as String? ?? '',
          autoShutter: event['autoShutter'] as bool? ?? true,
          batteryPct: (event['batPct'] as num?)?.toInt() ?? -1,
          batteryVolts: (event['batV'] as num?)?.toDouble() ?? double.nan,
          chargingState: event['chgState'] as String? ?? '',
          chargingCurrentMa: (event['chgMa'] as num?)?.toInt() ?? 0,
        ));
      } else if (kind == 'frame') {
        final th = event['thermal'] as Uint8List?;
        if (th == null) return;
        final vj = event['visible'] as Uint8List?;
        _framesCtrl.add(ThermalFrame.fromRawBytes(
          th,
          vj,
          seq: (event['seq'] as num?)?.toInt() ?? 0,
          ffcState: event['ffcState'] as String? ?? 'FFC_VALID_RAD',
          statusJson: event['statusJson'] as String? ?? '',
          shutterTempK: (event['shutterK'] as num?)?.toDouble(),
        ));
      }
    });
    try {
      await _methods.invokeMethod('startUsb');
    } catch (e) {
      _statusCtrl.add('USB start error: $e');
    }
  }

  @override
  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    try {
      await _methods.invokeMethod('stopUsb');
    } catch (_) {}
  }

  @override
  void requestDiagnosticsDump() {
    _methods.invokeMethod('dumpDiagnostics');
  }

  @override
  void dispose() {
    stop();
    _framesCtrl.close();
    _infoCtrl.close();
    _statusCtrl.close();
    _rotCtrl.close();
  }
}
