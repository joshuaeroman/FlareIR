import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import '../core/calibration_store.dart';
import '../core/thermal_frame.dart';
import '../core/thermal_renderer.dart';

String _slug() {
  final n = DateTime.now();
  String p2(int v) => v.toString().padLeft(2, '0');
  return 'FLARE_${n.year}${p2(n.month)}${p2(n.day)}_${p2(n.hour)}${p2(n.minute)}${p2(n.second)}';
}

class MediaExporter {
  static const _methods = MethodChannel('com.joshuaroman.flareir/control');

  static Future<bool> requestLocationPermission() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _methods.invokeMethod<bool>('requestLocationPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Save upright JPEG + optional raw radiometric bundle. Returns an error message on failure, or null on success.
  static Future<String?> savePhoto({
    required Uint8List rgbaBytes,
    required int width,
    required int height,
    required ThermalFrame? frame,
    required RenderOutput? render,
    required CalibrationStore store,
  }) async {
    final slug = _slug();
    final image = img.Image.fromBytes(
      width: width,
      height: height,
      bytes: rgbaBytes.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    final jpgBytes = Uint8List.fromList(img.encodeJpg(image, quality: 95));

    if (store.saveRawBundle && frame != null && render != null) {
      final meta = jsonEncode({
        'slug': slug,
        'timestampMs': frame.timestampMs,
        'thermalWidth': frame.width,
        'thermalHeight': frame.height,
        'palette': store.palette.id,
        'viewMode': store.viewMode.name,
        'emissivity': store.emissivity,
        'reflectedTempC': store.reflectedTempC,
        'tempCalMode': store.tempCalMode,
        'tauEff': store.tauEff,
        'deltaW0': store.deltaW0,
        'housingTempK': frame.effectiveHousingTempK,
        'ffcState': frame.ffcState,
        'minTempC': render.minTempC,
        'maxTempC': render.maxTempC,
        'centerTempC': render.centerTempC,
        if (frame.telemetry.highGainInternal != null)
          'highGainInternalRbfo': frame.telemetry.highGainInternal!.toJson(),
      });
      await _saveRawBundle(slug, frame, meta);
    }

    if (Platform.isAndroid) {
      final ok = await _methods.invokeMethod<bool>('saveJpegGallery', {
            'name': '$slug.jpg',
            'bytes': jpgBytes,
            'includeLocation': store.saveLocation,
          }) ??
          false;
      return ok ? null : 'Failed to save JPEG';
    }

    // Linux desktop
    final home = Platform.environment['HOME'] ?? '/tmp';
    final dir = Directory('$home/Pictures/FlareIR');
    dir.createSync(recursive: true);
    File('${dir.path}/$slug.jpg').writeAsBytesSync(jpgBytes);
    return null;
  }

  static Future<bool> _saveRawBundle(String slug, ThermalFrame frame, String metaJson) async {
    try {
      Directory root;
      if (Platform.isAndroid) {
        final ext = await getExternalStorageDirectory();
        if (ext == null) return false;
        root = Directory('${ext.path}/captures');
      } else {
        final home = Platform.environment['HOME'] ?? '/tmp';
        root = Directory('$home/.local/share/flareir/captures');
      }
      root.createSync(recursive: true);
      File('${root.path}/${slug}_thermal.bin').writeAsBytesSync(frame.rawThermalBin);
      if (frame.visibleJpeg != null) {
        File('${root.path}/${slug}_visible.jpg').writeAsBytesSync(frame.visibleJpeg!);
      }
      File('${root.path}/${slug}_meta.json').writeAsStringSync(metaJson);
      return true;
    } catch (_) {
      return false;
    }
  }
}

/// Cross-platform MP4 video recorder with optional microphone audio:
///  - Android: hardware MediaCodec H.264 + AudioRecord AAC-LC -> DCIM/FlareIR/*.mp4
///  - Linux: ffmpeg piped rawvideo + optional PulseAudio/PipeWire default mic -> ~/Videos/FlareIR/*.mp4
class CrossPlatformVideoRecorder {
  static const _methods = MethodChannel('com.joshuaroman.flareir/control');

  bool _recording = false;
  bool _audioActive = false;
  int _startMs = 0;
  String? _fileName;

  // Linux ffmpeg process
  Process? _ffmpeg;
  bool _linuxBusy = false;

  bool get isRecording => _recording;
  bool get isAudioActive => _audioActive;
  int get elapsedMs => _recording ? DateTime.now().millisecondsSinceEpoch - _startMs : 0;

  Future<bool> start({
    required int width,
    required int height,
    required bool requestAudio,
    bool includeLocation = false,
  }) async {
    if (_recording) return true;
    // H.264 requires even dimensions
    final w = width.isEven ? width : width - 1;
    final h = height.isEven ? height : height - 1;
    final slug = _slug();
    _fileName = '$slug.mp4';

    if (Platform.isAndroid) {
      final res = await _methods.invokeMapMethod<String, dynamic>('startVideo', {
        'name': _fileName,
        'width': w,
        'height': h,
        'audio': requestAudio,
        'includeLocation': includeLocation,
      });
      if (res != null && res['ok'] == true) {
        _recording = true;
        _audioActive = res['audio'] == true;
        _startMs = DateTime.now().millisecondsSinceEpoch;
        return true;
      }
      return false;
    }

    // Linux desktop via ffmpeg
    try {
      final home = Platform.environment['HOME'] ?? '/tmp';
      final dir = Directory('$home/Videos/FlareIR');
      dir.createSync(recursive: true);
      final outPath = '${dir.path}/$_fileName';
      final args = <String>[
        '-y',
        '-f', 'rawvideo',
        '-pix_fmt', 'rgba',
        '-s', '${w}x$h',
        '-r', '10',
        '-i', 'pipe:0',
        if (requestAudio) ...['-f', 'pulse', '-i', 'default'],
        '-c:v', 'libx264',
        '-preset', 'ultrafast',
        '-pix_fmt', 'yuv420p',
        if (requestAudio) ...['-c:a', 'aac', '-b:a', '96k', '-shortest'],
        '-movflags', '+faststart',
        outPath,
      ];
      _ffmpeg = await Process.start('ffmpeg', args);
      _recording = true;
      _audioActive = requestAudio;
      _startMs = DateTime.now().millisecondsSinceEpoch;
      return true;
    } catch (_) {
      if (requestAudio) {
        // Fallback video-only if pulse mic fails
        return start(width: w, height: h, requestAudio: false);
      }
      return false;
    }
  }

  Future<void> pushRgbaFrame(Uint8List rgba, int width, int height) async {
    if (!_recording) return;
    if (Platform.isAndroid) {
      try {
        await _methods.invokeMethod('pushVideoFrame', {
          'bytes': rgba,
          'width': width,
          'height': height,
        });
      } catch (_) {}
      return;
    }
    final p = _ffmpeg;
    if (p == null || _linuxBusy) return;
    _linuxBusy = true;
    try {
      p.stdin.add(rgba);
    } catch (_) {} finally {
      _linuxBusy = false;
    }
  }

  Future<String?> stop() async {
    if (!_recording) return null;
    _recording = false;
    final name = _fileName;
    if (Platform.isAndroid) {
      final res = await _methods.invokeMethod<String>('stopVideo');
      return res != null ? 'Saved DCIM/FlareIR/$res' : null;
    }
    final p = _ffmpeg;
    _ffmpeg = null;
    if (p != null) {
      try {
        await p.stdin.close();
        await p.exitCode.timeout(const Duration(seconds: 5));
      } catch (_) {
        p.kill();
      }
      return 'Saved ~/Videos/FlareIR/$name';
    }
    return null;
  }
}
