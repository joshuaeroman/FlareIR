import 'package:material_ui/material_ui.dart';
import '../core/calibration_solver.dart';
import '../core/calibration_store.dart';
import '../core/thermal_frame.dart';
import '../core/radiometry_engine.dart';
import '../core/thermal_renderer.dart';

enum _WizScreen { hub, tempP1, tempP2, tempReview, msxFar, msxNear, flatField, flatReview }

class CalibrationWizardSheet extends StatefulWidget {
  final CalibrationStore store;
  final ValueChanged<bool> onEnterMsxAlign;
  final void Function(double scale, double dx, double dy) onAlignUpdated;
  final Future<MsxAlignResult?> Function(double s, double dx, double dy) onAutoSnap;
  final VoidCallback onToggleFreeze;
  final void Function(bool show, double progress, String label) onRoiOverlay;
  final ValueChanged<List<int>?> onHighlightBadPixels;
  final VoidCallback onCalibrationApplied;
  final VoidCallback onClose;
  final bool startOnTemp;

  const CalibrationWizardSheet({
    super.key,
    required this.store,
    required this.onEnterMsxAlign,
    required this.onAlignUpdated,
    required this.onAutoSnap,
    required this.onToggleFreeze,
    required this.onRoiOverlay,
    required this.onHighlightBadPixels,
    required this.onCalibrationApplied,
    required this.onClose,
    this.startOnTemp = false,
  });

  @override
  State<CalibrationWizardSheet> createState() => CalibrationWizardSheetState();
}

class CalibrationWizardSheetState extends State<CalibrationWizardSheet> {
  _WizScreen _screen = _WizScreen.hub;

  final _sampleBuf = TargetSampleBuffer(CalibrationSolver.defaultSampleFrames);
  bool _capturingTemp = false;
  double _p1TempC = 22.2, _p1Eps = 0.95; // 72°F room / probe default
  double _p2TempC = 36.5, _p2Eps = 0.98;
  double _liveRoiTempC = double.nan;
  int _lastLiveUiMs = 0;
  final _tempCtrl = TextEditingController();
  final _epsCtrl = TextEditingController();
  SampleStats? _p1Stats;
  SampleStats? _p2Stats;
  TempCalibrationResult? _tempRes;
  String _tempStatus = '';

  double _msxScale = 1.48, _msxFarDx = 0, _msxFarDy = 0, _msxNearDx = 0.08, _msxNearDy = 0;

  bool _capturingFlat = false;
  final List<dynamic> _flatFrames = [];
  int _flatW = 0, _flatH = 0;
  FlatFieldReport? _flatReport;
  String _flatStatus = '';

  @override
  void initState() {
    super.initState();
    final s = widget.store;
    _msxScale = s.msxFovScale;
    _msxFarDx = s.msxFarDx;
    _msxFarDy = s.msxFarDy;
    _msxNearDx = _msxFarDx + (s.hasParallaxVector ? s.msxParallaxVx : 0.08);
    _msxNearDy = _msxFarDy + (s.hasParallaxVector ? s.msxParallaxVy : 0);
    if (widget.startOnTemp) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _go(_WizScreen.tempP1);
      });
    }
  }

  @override
  void dispose() {
    _tempCtrl.dispose();
    _epsCtrl.dispose();
    widget.onEnterMsxAlign(false);
    widget.onRoiOverlay(false, 0, '');
    widget.onHighlightBadPixels(null);
    super.dispose();
  }

  void onAlignGesture(double scale, double ddx, double ddy) {
    if (!mounted) return;
    setState(() {
      if (_screen == _WizScreen.msxFar) {
        _msxScale = scale;
        _msxFarDx = (_msxFarDx + ddx).clamp(-0.35, 0.35);
        _msxFarDy = (_msxFarDy + ddy).clamp(-0.35, 0.35);
        widget.onAlignUpdated(_msxScale, _msxFarDx, _msxFarDy);
      } else if (_screen == _WizScreen.msxNear) {
        _msxNearDx = (_msxNearDx + ddx).clamp(-0.35, 0.35);
        _msxNearDy = (_msxNearDy + ddy).clamp(-0.35, 0.35);
        widget.onAlignUpdated(_msxScale, _msxNearDx, _msxNearDy);
      }
    });
  }

  void onLiveFrame(ThermalFrame frame, RenderOutput out) {
    if (!mounted) return;
    if (_screen == _WizScreen.tempP1 || _screen == _WizScreen.tempP2) {
      // Sample center 6x6 box in °C for live readout (throttled ~4 Hz)
      final r0 = (out.thermalH ~/ 2 - 3).clamp(0, out.thermalH - 1);
      final r1 = (r0 + 6).clamp(0, out.thermalH);
      final c0 = (out.thermalW ~/ 2 - 3).clamp(0, out.thermalW - 1);
      final c1 = (c0 + 6).clamp(0, out.thermalW);
      double sum = 0;
      int cnt = 0;
      for (int r = r0; r < r1; r++) {
        for (int c = c0; c < c1; c++) {
          sum += out.tempGridC[r * out.thermalW + c];
          cnt++;
        }
      }
      final now = DateTime.now().millisecondsSinceEpoch;
      if (cnt > 0 && now - _lastLiveUiMs >= 250) {
        _lastLiveUiMs = now;
        _liveRoiTempC = sum / cnt;
        if (!_capturingTemp) setState(() {});
      }
    }
    if (_capturingTemp && (_screen == _WizScreen.tempP1 || _screen == _WizScreen.tempP2)) {
      final rbfo = frame.telemetry.selectActiveInternalRbfo(frame.rawPixels, frame.width, frame.height);
      final done = _sampleBuf.addFrame(
        frame.rawPixels, frame.width, frame.height,
        frame.effectiveHousingTempK, frame.isFfcValidRad, rbfo,
      );
      widget.onRoiOverlay(true, _sampleBuf.progress, _sampleBuf.holdReason);
      setState(() => _tempStatus = _sampleBuf.holdReason);
      if (done) {
        _capturingTemp = false;
        if (_screen == _WizScreen.tempP1) {
          _p1Stats = _sampleBuf.stats;
          _tempRes = CalibrationSolver.solve1Point(
            _p1Stats!, _p1TempC, _p1Eps, widget.store.reflectedTempC, _p1Stats!.rbfo,
          );
          _go(_WizScreen.tempP2);
        } else {
          _p2Stats = _sampleBuf.stats;
          _tempRes = CalibrationSolver.solve2Point(
            _p1Stats!, _p1TempC, _p1Eps, _p2Stats!, _p2TempC, _p2Eps,
            widget.store.reflectedTempC, _p2Stats!.rbfo,
          );
          _go(_WizScreen.tempReview);
        }
      }
    }

    if (_capturingFlat && _screen == _WizScreen.flatField) {
      if (!frame.isFfcValidRad) {
        setState(() => _flatStatus = 'Waiting for shutter (FFC)…');
        return;
      }
      if (_flatW != out.thermalW || _flatH != out.thermalH) {
        _flatFrames.clear();
        _flatW = out.thermalW;
        _flatH = out.thermalH;
      }
      _flatFrames.add(out.tempGridC);
      final c = _flatFrames.length;
      const tot = CalibrationSolver.flatFieldFrames;
      widget.onRoiOverlay(true, c / tot, 'Sampling… $c/$tot');
      setState(() => _flatStatus = 'Hold steady on uniform surface… $c/$tot');
      if (c >= tot) {
        _capturingFlat = false;
        _flatReport = CalibrationSolver.analyzeFlatField(
          _flatFrames.cast(), _flatW, _flatH,
        );
        _go(_WizScreen.flatReview);
      }
    }
  }

  void _go(_WizScreen s) {
    setState(() {
      _screen = s;
      _capturingTemp = false;
      _capturingFlat = false;
    });
    widget.onHighlightBadPixels(null);
    if (s == _WizScreen.tempP1 || s == _WizScreen.tempP2) {
      _sampleBuf.reset();
      final tC = s == _WizScreen.tempP1 ? _p1TempC : _p2TempC;
      final eps = s == _WizScreen.tempP1 ? _p1Eps : _p2Eps;
      final disp = widget.store.useFahrenheit ? RadiometryEngine.cToF(tC) : tC;
      _tempCtrl.text = disp.toStringAsFixed(1);
      _epsCtrl.text = eps.toStringAsFixed(2);
      _tempStatus = 'Aim yellow 6×6 box at target and tap Capture.';
      widget.onRoiOverlay(true, 0, 'Aim at target');
      widget.onEnterMsxAlign(false);
    } else if (s == _WizScreen.msxFar) {
      widget.onRoiOverlay(false, 0, '');
      widget.onEnterMsxAlign(true);
      widget.onAlignUpdated(_msxScale, _msxFarDx, _msxFarDy);
    } else if (s == _WizScreen.msxNear) {
      widget.onRoiOverlay(false, 0, '');
      widget.onEnterMsxAlign(true);
      widget.onAlignUpdated(_msxScale, _msxNearDx, _msxNearDy);
    } else if (s == _WizScreen.flatField) {
      _flatFrames.clear();
      _flatStatus = 'Hold ~10 cm from a matte uniform wall or cardboard.';
      widget.onRoiOverlay(true, 0, 'Uniform surface');
      widget.onEnterMsxAlign(false);
    } else if (s == _WizScreen.flatReview && _flatReport != null) {
      widget.onRoiOverlay(false, 0, '');
      widget.onEnterMsxAlign(false);
      widget.onHighlightBadPixels(_flatReport!.badPixelIndices);
    } else {
      widget.onRoiOverlay(false, 0, '');
      widget.onEnterMsxAlign(false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surfaceContainerHigh.withValues(alpha: 0.94),
      borderRadius: BorderRadius.circular(24),
      elevation: 8,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 420),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: switch (_screen) {
            _WizScreen.hub => _buildHub(cs),
            _WizScreen.tempP1 => _buildTempStep(1, cs),
            _WizScreen.tempP2 => _buildTempStep(2, cs),
            _WizScreen.tempReview => _buildTempReview(cs),
            _WizScreen.msxFar => _buildMsxStep(true, cs),
            _WizScreen.msxNear => _buildMsxStep(false, cs),
            _WizScreen.flatField => _buildFlatField(cs),
            _WizScreen.flatReview => _buildFlatReview(cs),
          },
        ),
      ),
    );
  }

  Widget _header(String title, VoidCallback onBack) => Row(
        children: [
          IconButton(icon: const Icon(Icons.arrow_back_rounded), onPressed: onBack),
          Expanded(child: Text(title, style: Theme.of(context).textTheme.titleMedium)),
          IconButton(icon: const Icon(Icons.close_rounded), onPressed: widget.onClose),
        ],
      );

  Widget _buildHub(ColorScheme cs) {
    final s = widget.store;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header('Calibration', widget.onClose),
        const SizedBox(height: 4),
        _hubRow(
          cs, Icons.thermostat_rounded, 'Temperature', s.tempCalSummary,
          'Match readings against a thermometer or reference surface.',
          () { _p1Stats = null; _p2Stats = null; _go(_WizScreen.tempP1); },
          () { s.resetTempCalibration(); widget.onCalibrationApplied(); setState(() {}); },
        ),
        const Divider(height: 16),
        _hubRow(
          cs, Icons.layers_rounded, 'Edge alignment', s.msxStatusText,
          'Line up visible outlines with thermal edges and close-up parallax.',
          () => _go(_WizScreen.msxFar),
          () { s.resetMsxAlignment(); widget.onCalibrationApplied(); setState(() {}); },
        ),
        const Divider(height: 16),
        _hubRow(
          cs, Icons.grid_on_rounded, 'Dead pixels', s.sensorHealthStatusText,
          'Point at a blank wall for 2 seconds to mask stuck or hot pixels.',
          () => _go(_WizScreen.flatField),
          () { s.resetSensorHealth(); widget.onCalibrationApplied(); setState(() {}); },
        ),
      ],
    );
  }

  Widget _hubRow(ColorScheme cs, IconData icon, String title, String status, String desc,
      VoidCallback onRun, VoidCallback onReset) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(icon, color: cs.primary, size: 20),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14)),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      status,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text(desc, style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
              const SizedBox(height: 6),
              Row(
                children: [
                  FilledButton.tonal(onPressed: onRun, child: const Text('Start')),
                  const SizedBox(width: 8),
                  TextButton(onPressed: onReset, child: const Text('Reset')),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTempStep(int step, ColorScheme cs) {
    final useF = widget.store.useFahrenheit;
    final unit = useF ? '°F' : '°C';
    void pickPreset(double c, double eps) {
      final v = useF ? RadiometryEngine.cToF(c) : c;
      _tempCtrl.text = v.toStringAsFixed(1);
      _epsCtrl.text = eps.toStringAsFixed(2);
      setState(() {});
    }
    final liveStr = _liveRoiTempC.isFinite ? widget.store.formatTemp(_liveRoiTempC) : '--';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(step == 1 ? 'Set Known Temp (Point 1)' : 'Optional 2nd Point (Window τ)', () => _go(_WizScreen.hub)),
        Card.filled(
          color: cs.surfaceContainerHighest,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Box reads now:', style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant)),
                Text(liveStr, style: TextStyle(fontFamily: 'monospace', fontSize: 16, fontWeight: FontWeight.bold, color: cs.primary)),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            ActionChip(label: Text(useF ? 'Room 72°F' : 'Room 22°C'), onPressed: () => pickPreset(22.2, 0.95)),
            ActionChip(label: Text(useF ? 'Ice 32°F' : 'Ice 0°C'), onPressed: () => pickPreset(0, 0.96)),
            ActionChip(label: Text(useF ? 'Eye 98°F' : 'Eye 36.5°C'), onPressed: () => pickPreset(36.5, 0.98)),
            ActionChip(label: Text(useF ? 'Boil 212°F' : 'Boil 100°C'), onPressed: () => pickPreset(100, 0.96)),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: TextField(controller: _tempCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true, signed: true), decoration: InputDecoration(labelText: 'Probe temp ($unit)', border: const OutlineInputBorder(), isDense: true))),
            const SizedBox(width: 10),
            Expanded(child: TextField(controller: _epsCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Emissivity', border: OutlineInputBorder(), isDense: true))),
          ],
        ),
        const SizedBox(height: 8),
        if (_capturingTemp) LinearProgressIndicator(value: _sampleBuf.progress),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(_tempStatus, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5)),
        ),
        Row(
          children: [
            if (step == 2 && _tempRes != null && _tempRes!.valid) ...[
              Expanded(child: OutlinedButton(onPressed: () => _go(_WizScreen.tempReview), child: const Text('Apply 1-Pt'))),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: FilledButton(
                onPressed: () {
                  final rawT = double.tryParse(_tempCtrl.text.trim()) ?? (step == 1 ? _p1TempC : _p2TempC);
                  final tC = useF ? RadiometryEngine.fToC(rawT) : rawT;
                  final eps = (double.tryParse(_epsCtrl.text.trim()) ?? 0.95).clamp(0.1, 1.0);
                  if (step == 1) { _p1TempC = tC; _p1Eps = eps; } else { _p2TempC = tC; _p2Eps = eps; }
                  _sampleBuf.reset();
                  setState(() { _capturingTemp = true; _tempStatus = 'Hold steady…'; });
                },
                child: Text(step == 1 ? 'Match This Spot' : 'Capture Point 2'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildTempReview(ColorScheme cs) {
    final r = _tempRes;
    if (r == null || !r.valid) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header('Calibration Review', () => _go(_WizScreen.hub)),
          Text(r?.error ?? 'Invalid result', style: TextStyle(color: cs.error)),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => _go(_WizScreen.tempP1), child: const Text('Try Again')),
        ],
      );
    }
    final unit = widget.store.useFahrenheit ? '°F' : '°C';
    final f = widget.store.useFahrenheit ? 1.8 : 1.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header('Review', () => _go(_WizScreen.hub)),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            '${r.twoPoint ? 'Two-point calibration' : 'Single-point offset'}\n'
            '${r.twoPoint ? 'Window transmission: ${(r.tauEff * 100).toStringAsFixed(0)}%\n' : ''}'
            'Point 1 error: ${(r.beforeErr1C * f).toStringAsFixed(1)}$unit → ${(r.afterErr1C * f).toStringAsFixed(1)}$unit'
            '${r.twoPoint ? '\nPoint 2 error: ${(r.beforeErr2C * f).toStringAsFixed(1)}$unit → ${(r.afterErr2C * f).toStringAsFixed(1)}$unit' : ''}',
            style: const TextStyle(fontSize: 13.5, height: 1.5, fontFeatures: [FontFeature.tabularFigures()]),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: OutlinedButton(onPressed: () => _go(_WizScreen.tempP1), child: const Text('Retry'))),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton(
                onPressed: () {
                  final mode = r.twoPoint ? 'TWO_POINT' : 'ONE_POINT';
                  final sum = r.twoPoint ? '2-point' : '1-point';
                  widget.store.saveTempCalibration(mode, r.tauEff, r.deltaW0, sum);
                  widget.onCalibrationApplied();
                  _go(_WizScreen.hub);
                },
                child: const Text('Save'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildMsxStep(bool far, ColorScheme cs) {
    final dx = far ? _msxFarDx : _msxNearDx;
    final dy = far ? _msxFarDy : _msxNearDy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(far ? 'MSX Align — Far (~1.5 m)' : 'MSX Align — Near (~0.3 m)', () => _go(_WizScreen.hub)),
        Text(
          far
              ? 'Drag to align visible outlines, pinch or slide to zoom, or tap Align.'
              : 'Hold an object about 30 cm away and drag to set close-up parallax.',
          style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        Text(
          'Scale ${_msxScale.toStringAsFixed(2)}×  |  dx ${dx >= 0 ? '+' : ''}${dx.toStringAsFixed(3)}  |  dy ${dy >= 0 ? '+' : ''}${dy.toStringAsFixed(3)}',
          style: TextStyle(fontFamily: 'monospace', fontSize: 12, color: cs.primary),
        ),
        if (far)
          Slider(
            value: _msxScale.clamp(1.05, 2.20),
            min: 1.05,
            max: 2.20,
            onChanged: (v) {
              setState(() => _msxScale = v);
              widget.onAlignUpdated(_msxScale, _msxFarDx, _msxFarDy);
            },
          ),
        Row(
          children: [
            Expanded(child: OutlinedButton.icon(icon: const Icon(Icons.pause_rounded, size: 18), label: const Text('Freeze'), onPressed: widget.onToggleFreeze)),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.tonalIcon(
                icon: const Icon(Icons.auto_fix_high_rounded, size: 18),
                label: const Text('Align'),
                onPressed: () async {
                  final res = await widget.onAutoSnap(_msxScale, dx, dy);
                  if (res == null || !mounted) return;
                  setState(() {
                    if (far) {
                      _msxScale = res.scale; _msxFarDx = res.offsetX; _msxFarDy = res.offsetY;
                      widget.onAlignUpdated(_msxScale, _msxFarDx, _msxFarDy);
                    } else {
                      _msxNearDx = res.offsetX; _msxNearDy = res.offsetY;
                      widget.onAlignUpdated(_msxScale, _msxNearDx, _msxNearDy);
                    }
                  });
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (far)
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () {
                    final s = widget.store;
                    s.saveMsxAlignment(_msxScale, _msxFarDx, _msxFarDy, s.msxParallaxVx, s.msxParallaxVy, s.hasParallaxVector);
                    widget.onCalibrationApplied();
                    _go(_WizScreen.hub);
                  },
                  child: const Text('Save Far Only'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(child: FilledButton(onPressed: () => _go(_WizScreen.msxNear), child: const Text('Next: Near'))),
            ],
          )
        else
          FilledButton(
            onPressed: () {
              final pv = CalibrationSolver.solveParallaxVector(_msxFarDx, _msxFarDy, _msxNearDx, _msxNearDy);
              widget.store.saveMsxAlignment(_msxScale, _msxFarDx, _msxFarDy, pv[0], pv[1], true);
              widget.onCalibrationApplied();
              _go(_WizScreen.hub);
            },
            child: const Text('Save Alignment + Parallax'),
          ),
      ],
    );
  }

  Widget _buildFlatField(ColorScheme cs) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header('Dead pixels', () => _go(_WizScreen.hub)),
        if (_capturingFlat)
          LinearProgressIndicator(value: _flatFrames.length / CalibrationSolver.flatFieldFrames),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(_flatStatus, style: TextStyle(color: cs.onSurfaceVariant)),
        ),
        FilledButton(
          onPressed: () {
            _flatFrames.clear();
            setState(() { _capturingFlat = true; _flatStatus = 'Hold steady…'; });
          },
          child: const Text('Start'),
        ),
      ],
    );
  }

  Widget _buildFlatReview(ColorScheme cs) {
    final r = _flatReport;
    if (r == null) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header('Results', () => _go(_WizScreen.hub)),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text(
            'Noise: ${r.netdMk.toStringAsFixed(0)} mK\n'
            'Dead or hot pixels found: ${r.badPixelIndices.length}',
            style: const TextStyle(fontSize: 13.5, height: 1.5, fontFeatures: [FontFeature.tabularFigures()]),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: OutlinedButton(onPressed: () => _go(_WizScreen.flatField), child: const Text('Retry'))),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton(
                onPressed: () {
                  widget.store.saveSensorHealth(r.badPixelIndices, r.netdMk);
                  widget.onCalibrationApplied();
                  _go(_WizScreen.hub);
                },
                child: const Text('Save'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}
