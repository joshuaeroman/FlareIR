import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import '../core/thermal_frame.dart';
import 'camera_backend.dart';

// --- libusb-1.0 C signatures ---
typedef _LibusbInitC = Int32 Function(Pointer<Pointer<Void>> ctx);
typedef _LibusbInitD = int Function(Pointer<Pointer<Void>> ctx);

typedef _LibusbExitC = Void Function(Pointer<Void> ctx);
typedef _LibusbExitD = void Function(Pointer<Void> ctx);

typedef _LibusbOpenVidPidC = Pointer<Void> Function(Pointer<Void> ctx, Uint16 vid, Uint16 pid);
typedef _LibusbOpenVidPidD = Pointer<Void> Function(Pointer<Void> ctx, int vid, int pid);

typedef _LibusbCloseC = Void Function(Pointer<Void> dev);
typedef _LibusbCloseD = void Function(Pointer<Void> dev);

typedef _LibusbClaimC = Int32 Function(Pointer<Void> dev, Int32 iface);
typedef _LibusbClaimD = int Function(Pointer<Void> dev, int iface);

typedef _LibusbReleaseC = Int32 Function(Pointer<Void> dev, Int32 iface);
typedef _LibusbReleaseD = int Function(Pointer<Void> dev, int iface);

typedef _LibusbCtrlC = Int32 Function(
    Pointer<Void> dev, Uint8 bmReq, Uint8 bReq, Uint16 wVal, Uint16 wIdx,
    Pointer<Uint8> data, Uint16 wLen, Uint32 timeout);
typedef _LibusbCtrlD = int Function(
    Pointer<Void> dev, int bmReq, int bReq, int wVal, int wIdx,
    Pointer<Uint8> data, int wLen, int timeout);

typedef _LibusbBulkC = Int32 Function(
    Pointer<Void> dev, Uint8 ep, Pointer<Uint8> data, Int32 len,
    Pointer<Int32> transferred, Uint32 timeout);
typedef _LibusbBulkD = int Function(
    Pointer<Void> dev, int ep, Pointer<Uint8> data, int len,
    Pointer<Int32> transferred, int timeout);

/// Direct Dart FFI libusb-1.0.so.0 backend for Linux desktop.
/// Runs inside a background Isolate so USB polling never stalls the 60 FPS UI.
class LinuxLibusbBackend implements CameraBackend {
  final _framesCtrl = StreamController<ThermalFrame>.broadcast();
  final _infoCtrl = StreamController<CameraDeviceInfo>.broadcast();
  final _statusCtrl = StreamController<String>.broadcast();
  final _rotCtrl = StreamController<int>.broadcast();

  Isolate? _isolate;
  ReceivePort? _rxPort;
  SendPort? _cmdPort;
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
    await stop();
    _rxPort = ReceivePort();
    _rxPort!.listen((msg) {
      if (msg is SendPort) {
        _cmdPort = msg;
      } else if (msg is Map) {
        final kind = msg['kind'] as String?;
        if (kind == 'status') {
          _statusCtrl.add(msg['text'] as String);
        } else if (kind == 'live') {
          _live = msg['value'] == true;
        } else if (kind == 'info') {
          _infoCtrl.add(CameraDeviceInfo(
            serialBoard: msg['serialBoard'] as String? ?? '',
            serialLepton: msg['serialLepton'] as String? ?? '',
            fwOperational: msg['fwOp'] as String? ?? '',
            fwLepton: msg['fwLep'] as String? ?? '',
            autoShutter: msg['autoShutter'] as bool? ?? true,
            batteryPct: msg['batPct'] as int? ?? -1,
            batteryVolts: msg['batV'] as double? ?? double.nan,
            chargingState: msg['chgState'] as String? ?? '',
            chargingCurrentMa: msg['chgMa'] as int? ?? 0,
          ));
        } else if (kind == 'frame') {
          final th = (msg['thermal'] as TransferableTypedData).materialize().asUint8List();
          final vjRaw = msg['visible'] as TransferableTypedData?;
          final vj = vjRaw?.materialize().asUint8List();
          final statusJson = msg['statusJson'] as String? ?? '';
          final ffc = msg['ffcState'] as String? ?? 'FFC_VALID_RAD';
          final shutterK = msg['shutterK'] as double?;
          final seq = msg['seq'] as int? ?? 0;
          _framesCtrl.add(ThermalFrame.fromRawBytes(
            th,
            vj,
            seq: seq,
            ffcState: ffc,
            statusJson: statusJson,
            shutterTempK: shutterK,
          ));
        }
      }
    });
    _isolate = await Isolate.spawn(_usbIsolateMain, _rxPort!.sendPort);
  }

  @override
  Future<void> stop() async {
    _cmdPort?.send('stop');
    await Future<void>.delayed(const Duration(milliseconds: 120));
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _rxPort?.close();
    _rxPort = null;
    _cmdPort = null;
    _live = false;
  }

  @override
  void requestDiagnosticsDump() {
    _cmdPort?.send('diag');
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

void _usbIsolateMain(SendPort mainPort) {
  final cmdPort = ReceivePort();
  mainPort.send(cmdPort.sendPort);

  bool running = true;
  bool pendingDiag = false;
  cmdPort.listen((msg) {
    if (msg == 'stop') running = false;
    if (msg == 'diag') pendingDiag = true;
  });

  DynamicLibrary lib;
  try {
    lib = DynamicLibrary.open('libusb-1.0.so.0');
  } catch (e) {
    mainPort.send({'kind': 'status', 'text': 'libusb-1.0.so.0 not found: $e'});
    return;
  }

  final init = lib.lookupFunction<_LibusbInitC, _LibusbInitD>('libusb_init');
  final exit = lib.lookupFunction<_LibusbExitC, _LibusbExitD>('libusb_exit');
  final openVidPid = lib.lookupFunction<_LibusbOpenVidPidC, _LibusbOpenVidPidD>('libusb_open_device_with_vid_pid');
  final close = lib.lookupFunction<_LibusbCloseC, _LibusbCloseD>('libusb_close');
  final claim = lib.lookupFunction<_LibusbClaimC, _LibusbClaimD>('libusb_claim_interface');
  final release = lib.lookupFunction<_LibusbReleaseC, _LibusbReleaseD>('libusb_release_interface');
  final ctrl = lib.lookupFunction<_LibusbCtrlC, _LibusbCtrlD>('libusb_control_transfer');
  final bulk = lib.lookupFunction<_LibusbBulkC, _LibusbBulkD>('libusb_bulk_transfer');

  final epBuf = calloc<Uint8>(131072);
  final iapTmp = calloc<Uint8>(4096);
  final transferred = calloc<Int32>();
  final initCtxPtr = calloc<Pointer<Void>>();

  Pointer<Void> ctx = nullptr;
  try {
    while (running) {
      // Re-init libusb context on each poll so hot-plug works inside Flatpak
      // (where udev/netlink notifications aren't available to the sandbox).
      if (ctx.address != 0) {
        exit(ctx);
        ctx = nullptr;
      }
      if (init(initCtxPtr) != 0) {
        mainPort.send({'kind': 'status', 'text': 'Could not initialize USB'});
        sleep(const Duration(seconds: 1));
        continue;
      }
      ctx = initCtxPtr.value;

      final dev = openVidPid(ctx, 0x09CB, 0x1996);
      if (dev.address == 0) {
        mainPort.send({'kind': 'live', 'value': false});
        mainPort.send({'kind': 'status', 'text': 'Waiting for camera…'});
        sleep(const Duration(seconds: 1));
        continue;
      }

      try {
        for (final intf in [0, 1, 2]) {
          claim(dev, intf);
        }
        ctrl(dev, 0x01, 0x0B, 0, 2, nullptr, 0, 1000);
        ctrl(dev, 0x01, 0x0B, 0, 1, nullptr, 0, 1000);
        sleep(const Duration(milliseconds: 100));
        ctrl(dev, 0x01, 0x0B, 1, 1, nullptr, 0, 1000);
        ctrl(dev, 0x01, 0x0B, 1, 2, nullptr, 0, 1000);

        mainPort.send({'kind': 'live', 'value': true});
        mainPort.send({'kind': 'status', 'text': 'Connected'});

        final frameBuf = BytesBuilder(copy: false);
        var bufBytes = Uint8List(0);
        final iapBuf = BytesBuilder(copy: false);
        var iapBytes = Uint8List(0);
        int seq = 0;

        String serialBoard = '', serialLepton = '', fwOp = '', fwLep = '', chgState = '';
        bool autoShutter = true;
        int batPct = -1, chgMa = 0;
        double batV = double.nan;

        while (running) {
          // Drain iAP EP 0x81 quickly
          final rc1 = bulk(dev, 0x81, iapTmp, 4096, transferred, 15);
          if (rc1 == 0 && transferred.value > 0) {
            final chunk = Uint8List.fromList(iapTmp.asTypedList(transferred.value));
            iapBuf.add(iapBytes);
            iapBuf.add(chunk);
            iapBytes = iapBuf.takeBytes();
            while (iapBytes.length >= 16) {
              final idx = _findMagic(iapBytes, 0xCC, 0x01, 0x00, 0x00);
              if (idx < 0) {
                iapBytes = iapBytes.length > 3 ? iapBytes.sublist(iapBytes.length - 3) : iapBytes;
                break;
              }
              if (idx > 0) iapBytes = iapBytes.sublist(idx);
              if (iapBytes.length < 16) break;
              final bd = ByteData.sublistView(iapBytes);
              final plen = bd.getUint32(8, Endian.little);
              final expectedCrc = bd.getUint32(12, Endian.little);
              if (plen < 0 || plen > 32768 || _crc32(iapBytes, 12) != expectedCrc) {
                iapBytes = iapBytes.sublist(4);
                continue;
              }
              final tot = 16 + plen;
              if (iapBytes.length < tot) break;
              int end = 16 + plen;
              while (end > 16 && iapBytes[end - 1] == 0) { end--; }
              try {
                final str = utf8.decode(iapBytes.sublist(16, end), allowMalformed: true);
                if (str.startsWith('{')) {
                  final obj = jsonDecode(str) as Map<String, dynamic>;
                  final data = obj['data'] as Map<String, dynamic>?;
                  if (data != null) {
                    switch (obj['type']) {
                      case 'sledInformation':
                        serialBoard = data['serialNumberBoard']?.toString() ?? serialBoard;
                        serialLepton = data['serialNumberLepton']?.toString() ?? serialLepton;
                        fwOp = data['versionRosebudOperationalESW']?.toString() ?? fwOp;
                        fwLep = data['versionLepton']?.toString() ?? fwLep;
                        autoShutter = (data['automaticShutter']?.toString() ?? 'Y').toUpperCase() == 'Y';
                        break;
                      case 'batteryVoltageUpdate':
                        batPct = (data['percentage'] as num?)?.toInt() ?? batPct;
                        batV = (data['voltage'] as num?)?.toDouble() ?? batV;
                        break;
                      case 'batteryChargingStateUpdate':
                        chgState = data['chargingState']?.toString() ?? chgState;
                        break;
                      case 'batteryChargingCurrentUpdate':
                        chgMa = (data['chargingCurrent'] as num?)?.toInt() ?? chgMa;
                        break;
                    }
                    mainPort.send({
                      'kind': 'info',
                      'serialBoard': serialBoard,
                      'serialLepton': serialLepton,
                      'fwOp': fwOp,
                      'fwLep': fwLep,
                      'autoShutter': autoShutter,
                      'batPct': batPct,
                      'batV': batV,
                      'chgState': chgState,
                      'chgMa': chgMa,
                    });
                  }
                }
              } catch (_) {}
              iapBytes = iapBytes.sublist(tot);
            }
          }

          // Read EP 0x85 frame data
          final rc5 = bulk(dev, 0x85, epBuf, 131072, transferred, 250);
          if (rc5 != 0 && rc5 != -7) {
            mainPort.send({'kind': 'status', 'text': 'Thermal camera disconnected (err=$rc5)'});
            break;
          }
          if (rc5 == 0 && transferred.value > 0) {
            final chunk = Uint8List.fromList(epBuf.asTypedList(transferred.value));
            if (bufBytes.length + chunk.length > 524288) {
              bufBytes = Uint8List(0);
            }
            frameBuf.add(bufBytes);
            frameBuf.add(chunk);
            bufBytes = frameBuf.takeBytes();

            while (running) {
              final idx = _findMagic(bufBytes, 0xEF, 0xBE, 0x00, 0x00);
              if (idx < 0) {
                bufBytes = bufBytes.length > 3 ? bufBytes.sublist(bufBytes.length - 3) : bufBytes;
                break;
              }
              if (idx > 0) bufBytes = bufBytes.sublist(idx);
              if (bufBytes.length < 28) break;
              final bd = ByteData.sublistView(bufBytes);
              final fs = bd.getUint32(8, Endian.little);
              final ts = bd.getUint32(12, Endian.little);
              final js = bd.getUint32(16, Endian.little);
              final ss = bd.getUint32(20, Endian.little);
              if (fs <= 0 || fs > 400000 || ts + js + ss > fs + 64) {
                bufBytes = bufBytes.sublist(4);
                continue;
              }
              final tot = 28 + fs;
              if (bufBytes.length < tot) break;

              final thermal = Uint8List.fromList(bufBytes.sublist(28, 28 + ts));
              final visible = js > 0 ? Uint8List.fromList(bufBytes.sublist(28 + ts, 28 + ts + js)) : null;
              int sEnd = 28 + ts + js + ss;
              while (sEnd > 28 + ts + js && bufBytes[sEnd - 1] == 0) { sEnd--; }
              final statusJson = ss > 0
                  ? utf8.decode(bufBytes.sublist(28 + ts + js, sEnd), allowMalformed: true)
                  : '';
              String ffc = 'FFC_VALID_RAD';
              double? shutterK;
              try {
                final st = jsonDecode(statusJson) as Map<String, dynamic>;
                ffc = st['ffcState']?.toString() ?? ffc;
                shutterK = (st['shutterTemperature'] as num?)?.toDouble();
              } catch (_) {}

              if (pendingDiag) {
                pendingDiag = false;
                _saveLinuxDiag(thermal, visible, statusJson, batPct, batV, serialBoard);
                mainPort.send({'kind': 'status', 'text': 'Saved diagnostics to ~/.local/share/flareir/diag.txt'});
              }

              mainPort.send({
                'kind': 'frame',
                'seq': ++seq,
                'thermal': TransferableTypedData.fromList([thermal]),
                'visible': visible != null ? TransferableTypedData.fromList([visible]) : null,
                'statusJson': statusJson,
                'ffcState': ffc,
                'shutterK': shutterK,
              });
              bufBytes = bufBytes.sublist(tot);
            }
          }
        }
        ctrl(dev, 0x01, 0x0B, 0, 2, nullptr, 0, 500);
        ctrl(dev, 0x01, 0x0B, 0, 1, nullptr, 0, 500);
      } finally {
        for (final intf in [2, 1, 0]) {
          release(dev, intf);
        }
        close(dev);
      }
      if (running) sleep(const Duration(seconds: 1));
    }
  } finally {
    calloc.free(epBuf);
    calloc.free(iapTmp);
    calloc.free(transferred);
    calloc.free(initCtxPtr);
    if (ctx.address != 0) exit(ctx);
  }
}

void _saveLinuxDiag(Uint8List thermal, Uint8List? visible, String statusJson,
    int batPct, double batV, String serial) {
  try {
    final home = Platform.environment['HOME'] ?? '/tmp';
    final dir = Directory('$home/.local/share/flareir');
    dir.createSync(recursive: true);
    File('${dir.path}/diag.txt').writeAsStringSync(
      'serial=$serial\nbattery=$batPct% ${batV.toStringAsFixed(2)}V\nstatus=$statusJson\nthermalBytes=${thermal.length}\nvisibleBytes=${visible?.length ?? 0}\n',
    );
    File('${dir.path}/diag_thermal.bin').writeAsBytesSync(thermal);
    if (visible != null) File('${dir.path}/diag_visible.jpg').writeAsBytesSync(visible);
  } catch (_) {}
}

int _findMagic(Uint8List b, int m0, int m1, int m2, int m3) {
  final lim = b.length - 4;
  for (int i = 0; i <= lim; i++) {
    if (b[i] == m0 && b[i + 1] == m1 && b[i + 2] == m2 && b[i + 3] == m3) {
      return i;
    }
  }
  return -1;
}

final List<int> _crcTable = List<int>.generate(256, (i) {
  int c = i;
  for (int k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
  }
  return c;
});

int _crc32(Uint8List data, int len) {
  int c = 0xFFFFFFFF;
  for (int i = 0; i < len; i++) {
    c = _crcTable[(c ^ data[i]) & 0xFF] ^ (c >>> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
