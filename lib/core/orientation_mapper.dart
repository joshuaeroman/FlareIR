import 'dart:math' as math;

class OrientationMapper {
  static int computeRotationCw(
    int baseMountDeg,
    int displayRotationDeg,
    bool selfieMirror,
  ) {
    final deg = selfieMirror
        ? (baseMountDeg + displayRotationDeg)
        : (baseMountDeg - displayRotationDeg);
    return ((deg % 360) + 360) % 360;
  }

  static bool isPortraitOutput(int rotationCwDeg) {
    final r = ((rotationCwDeg % 360) + 360) % 360;
    return r == 90 || r == 270;
  }

  static List<double> mapSensorNormToRotNorm(
    double nx,
    double ny,
    int rotationCwDeg,
    bool mirrorX,
  ) {
    final x = nx - 0.5;
    final y = ny - 0.5;
    final rot = ((rotationCwDeg % 360) + 360) % 360;
    double rx, ry;
    switch (rot) {
      case 90:
        rx = -y;
        ry = x;
        break;
      case 180:
        rx = -x;
        ry = -y;
        break;
      case 270:
        rx = y;
        ry = -x;
        break;
      default:
        rx = x;
        ry = y;
        break;
    }
    if (mirrorX) rx = -rx;
    return [rx + 0.5, ry + 0.5];
  }

  static List<double> mapRotNormToSensorNorm(
    double rx,
    double ry,
    int rotationCwDeg,
    bool mirrorX,
  ) {
    double x = rx - 0.5;
    final y = ry - 0.5;
    if (mirrorX) x = -x;
    final rot = ((rotationCwDeg % 360) + 360) % 360;
    double sx, sy;
    switch (rot) {
      case 90:
        sx = y;
        sy = -x;
        break;
      case 180:
        sx = -x;
        sy = -y;
        break;
      case 270:
        sx = -y;
        sy = x;
        break;
      default:
        sx = x;
        sy = y;
        break;
    }
    return [sx + 0.5, sy + 0.5];
  }

  static List<double> mapViewDeltaToSensorDelta(
    double dvx,
    double dvy,
    double drawnW,
    double drawnH,
    int rotationCwDeg,
    bool mirrorX,
  ) {
    double x = dvx / math.max(1.0, drawnW);
    final y = dvy / math.max(1.0, drawnH);
    if (mirrorX) x = -x;
    final rot = ((rotationCwDeg % 360) + 360) % 360;
    switch (rot) {
      case 90:
        return [y, -x];
      case 180:
        return [-x, -y];
      case 270:
        return [-y, x];
      default:
        return [x, y];
    }
  }
}
