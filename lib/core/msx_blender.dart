import 'dart:math' as math;
import 'dart:typed_data';
import 'package:image/image.dart' as img;

class MsxBlender {
  Uint32List? _visRgba;
  Float32List? _visLuma;
  Float32List? _visEdgeSigned;
  Float32List? _visGradMag;
  int _visW = 0;
  int _visH = 0;
  int _lastSeq = -1;
  bool _edgesValid = false;

  int get visWidth => _visW;
  int get visHeight => _visH;
  Uint32List? get visRgba => _visRgba;
  Float32List? get visGradMag {
    if (!_edgesValid && _visRgba != null) {
      _computeEdges();
      _edgesValid = true;
    }
    return _visGradMag;
  }

  /// Decode visible JPEG (downsampled to 360x270 for fast MSX & PiP on both Linux & Android).
  bool ensureDecoded(Uint8List? jpeg, int frameSeq, bool needEdges) {
    if (jpeg == null || jpeg.isEmpty) return false;
    if (frameSeq == _lastSeq && _visRgba != null) {
      if (needEdges && !_edgesValid) {
        _computeEdges();
        _edgesValid = true;
      }
      return true;
    }

    final decoded = img.decodeJpg(jpeg);
    if (decoded == null) return false;

    final scaled = (decoded.width > 360)
        ? img.copyResize(decoded, width: 360, height: 270, interpolation: img.Interpolation.linear)
        : decoded;

    final w = scaled.width;
    final h = scaled.height;
    final n = w * h;
    if (_visRgba == null || _visRgba!.length != n) {
      _visRgba = Uint32List(n);
      _visLuma = Float32List(n);
      _visEdgeSigned = Float32List(n);
      _visGradMag = Float32List(n);
    }
    final rgba = _visRgba!;
    final rawBytes = scaled.getBytes(order: img.ChannelOrder.rgba);
    rgba.buffer.asUint8List().setRange(0, n * 4, rawBytes);

    _visW = w;
    _visH = h;
    _lastSeq = frameSeq;
    _edgesValid = false;
    if (needEdges) {
      _computeEdges();
      _edgesValid = true;
    }
    return true;
  }

  void _computeEdges() {
    final w = _visW, h = _visH;
    final rgba = _visRgba!;
    final luma = _visLuma!;
    final hpOut = _visEdgeSigned!;
    final gmOut = _visGradMag!;

    for (int i = 0; i < w * h; i++) {
      final p = rgba[i];
      final r = p & 0xFF;
      final g = (p >> 8) & 0xFF;
      final b = (p >> 16) & 0xFF;
      luma[i] = (77 * r + 150 * g + 29 * b) * (1.0 / 256.0);
    }

    for (int y = 1; y < h - 1; y++) {
      final row = y * w;
      for (int x = 1; x < w - 1; x++) {
        final c = luma[row + x];
        final avg = (luma[row - w + x - 1] +
                luma[row - w + x] +
                luma[row - w + x + 1] +
                luma[row + x - 1] +
                luma[row + x + 1] +
                luma[row + w + x - 1] +
                luma[row + w + x] +
                luma[row + w + x + 1]) *
            0.125;
        double hp = c - avg;
        final absHp = hp.abs();
        if (absHp < 2.5) {
          hp = 0;
        } else {
          hp = hp > 0 ? hp - 2.5 : hp + 2.5;
        }
        hpOut[row + x] = hp;

        final gx = -luma[row - w + x - 1] +
            luma[row - w + x + 1] -
            2.0 * luma[row + x - 1] +
            2.0 * luma[row + x + 1] -
            luma[row + w + x - 1] +
            luma[row + w + x + 1];
        final gy = -luma[row - w + x - 1] -
            2.0 * luma[row - w + x] -
            luma[row - w + x + 1] +
            luma[row + w + x - 1] +
            2.0 * luma[row + w + x] +
            luma[row + w + x + 1];
        gmOut[row + x] = math.sqrt(gx * gx + gy * gy);
      }
    }
  }

  void blendMsx(
    Uint32List rgba,
    int outW,
    int outH,
    double fovScale,
    double offsetX,
    double offsetY,
    double strength,
  ) {
    final edges = _visEdgeSigned;
    if (edges == null || strength <= 0.01) return;
    final invS = 1.0 / math.max(1.0, fovScale);
    final gain = strength * 3.8;
    final vw1 = _visW - 1;
    final vh1 = _visH - 1;

    for (int y = 0; y < outH; y++) {
      final ny = (y + 0.5) / outH;
      final vy = (((ny - 0.5) * invS + 0.5 + offsetY) * vh1).round();
      if (vy < 1 || vy >= vh1) continue;
      final vRow = vy * _visW;
      final oRow = y * outW;
      for (int x = 0; x < outW; x++) {
        final nx = (x + 0.5) / outW;
        final vx = (((nx - 0.5) * invS + 0.5 + offsetX) * vw1).round();
        if (vx < 1 || vx >= vw1) continue;
        final edge = edges[vRow + vx];
        if (edge == 0) continue;
        final delta = (edge * gain).round().clamp(-110, 110);
        final p = rgba[oRow + x];
        final r = ((p & 0xFF) + delta).clamp(0, 255);
        final g = (((p >> 8) & 0xFF) + delta).clamp(0, 255);
        final b = (((p >> 16) & 0xFF) + delta).clamp(0, 255);
        rgba[oRow + x] = 0xFF000000 | (b << 16) | (g << 8) | r;
      }
    }
  }

  void blendAlignEdges(
    Uint32List rgba,
    int outW,
    int outH,
    double fovScale,
    double offsetX,
    double offsetY,
  ) {
    final gmArr = _visGradMag;
    if (gmArr == null) return;
    final invS = 1.0 / math.max(1.0, fovScale);
    final vw1 = _visW - 1;
    final vh1 = _visH - 1;

    for (int y = 0; y < outH; y++) {
      final ny = (y + 0.5) / outH;
      final vy = (((ny - 0.5) * invS + 0.5 + offsetY) * vh1).round();
      if (vy < 1 || vy >= vh1) continue;
      final vRow = vy * _visW;
      final oRow = y * outW;
      for (int x = 0; x < outW; x++) {
        final nx = (x + 0.5) / outW;
        final vx = (((nx - 0.5) * invS + 0.5 + offsetX) * vw1).round();
        if (vx < 1 || vx >= vw1) continue;
        final gm = gmArr[vRow + vx];
        if (gm < 42) continue;
        final a = ((gm - 42) / 110.0).clamp(0.0, 1.0);
        final p = rgba[oRow + x];
        final r = ((p & 0xFF) * (1 - a)).round();
        final g = (((p >> 8) & 0xFF) * (1 - a) + 255 * a).round();
        final b = (((p >> 16) & 0xFF) * (1 - a) + 255 * a).round();
        rgba[oRow + x] = 0xFF000000 | (b << 16) | (g << 8) | r;
      }
    }
  }

  void blendAlphaOverVisible(
    Uint32List thermalRgba,
    int outW,
    int outH,
    double fovScale,
    double offsetX,
    double offsetY,
    double thermalAlpha,
  ) {
    final vis = _visRgba;
    if (vis == null) return;
    final invS = 1.0 / math.max(1.0, fovScale);
    final a = thermalAlpha.clamp(0.0, 1.0);
    final ia = 1.0 - a;
    final vw1 = _visW - 1;
    final vh1 = _visH - 1;

    for (int y = 0; y < outH; y++) {
      final ny = (y + 0.5) / outH;
      final vy = (((ny - 0.5) * invS + 0.5 + offsetY) * vh1).round();
      if (vy < 0 || vy > vh1) continue;
      final vRow = vy * _visW;
      final oRow = y * outW;
      for (int x = 0; x < outW; x++) {
        final nx = (x + 0.5) / outW;
        final vx = (((nx - 0.5) * invS + 0.5 + offsetX) * vw1).round();
        if (vx < 0 || vx > vw1) continue;
        final tp = thermalRgba[oRow + x];
        final vp = vis[vRow + vx];
        final r = ((vp & 0xFF) * ia + (tp & 0xFF) * a).round();
        final g = (((vp >> 8) & 0xFF) * ia + ((tp >> 8) & 0xFF) * a).round();
        final b = (((vp >> 16) & 0xFF) * ia + ((tp >> 16) & 0xFF) * a).round();
        thermalRgba[oRow + x] = 0xFF000000 | (b << 16) | (g << 8) | r;
      }
    }
  }
}
