import 'dart:async';
import '../core/thermal_frame.dart';

abstract class CameraBackend {
  Stream<ThermalFrame> get frames;
  Stream<CameraDeviceInfo> get deviceInfo;
  Stream<String> get status;
  Stream<int> get displayRotationDeg;
  bool get isLiveHardware;

  Future<void> start();
  Future<void> stop();
  void requestDiagnosticsDump();
  void dispose();
}
