import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:dynamic_color/dynamic_color.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'core/calibration_store.dart';
import 'core/orientation_mapper.dart';
import 'core/thermal_frame.dart';
import 'core/render_worker.dart';
import 'core/thermal_renderer.dart';
import 'platform/android_usb_backend.dart';
import 'platform/camera_backend.dart';
import 'platform/linux_libusb_backend.dart';
import 'platform/media_exporter.dart';
import 'ui/calibration_wizard.dart';
import 'ui/control_panels.dart';
import 'ui/thermal_viewport.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  final store = CalibrationStore();
  await store.init();
  runApp(FlareIrApp(store: store));
}

class FlareIrApp extends StatelessWidget {
  final CalibrationStore store;
  const FlareIrApp({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    return DynamicColorBuilder(
      builder: (lightDynamic, darkDynamic) {
        // Use live Material You wallpaper palette on Android 12-17, warm thermal seed on Linux
        final darkScheme = darkDynamic?.harmonized() ??
            ColorScheme.fromSeed(
              seedColor: const Color(0xFFFF6D3F),
              brightness: Brightness.dark,
            );
        return MaterialApp(
          title: 'FlareIR',
          debugShowCheckedModeBanner: false,
          themeMode: ThemeMode.dark,
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: darkScheme,
            brightness: Brightness.dark,
          ),
          darkTheme: ThemeData(
            useMaterial3: true,
            colorScheme: darkScheme,
            brightness: Brightness.dark,
          ),
          home: FlareHomePage(store: store),
        );
      },
    );
  }
}

class FlareHomePage extends StatefulWidget {
  final CalibrationStore store;
  const FlareHomePage({super.key, required this.store});

  @override
  State<FlareHomePage> createState() => _FlareHomePageState();
}

class _FlareHomePageState extends State<FlareHomePage> {
  final _wizardKey = GlobalKey<CalibrationWizardSheetState>();
  final _worker = RenderWorker();
  final _recorder = CrossPlatformVideoRecorder();
  final _frameTick = ValueNotifier<int>(0);
  ExportSpec? _recordingSpec;
  SceneOverlayOptions? _recordingOverlays;
  Color _recordingPrimaryColor = const Color(0xFFFFB74D);
  bool _exportingVideoFrame = false;
  bool _locationPrompted = false;

  late CameraBackend _backend;

  StreamSubscription? _frameSub, _renderSub, _infoSub, _statusSub, _rotSub;
  Timer? _recTimer;

  ThermalFrame? _lastFrame;
  RenderOutput? _lastRender;
  ui.Image? _mainImage;
  ui.Image? _visImage;
  bool _decodingImage = false;
  RenderOutput? _pendingOutput;

  // Render settings mirrored for the background isolate
  bool _rangeLocked = false;
  double _lockMinC = 20, _lockMaxC = 35;
  bool _alignPreview = false;
  double _alignScale = 1.48, _alignDx = 0, _alignDy = 0;

  CameraDeviceInfo _info = const CameraDeviceInfo();
  String _statusText = 'Initializing…';
  int _displayRotDeg = 0;
  bool _hudVisible = true;
  bool _frozen = false;
  bool _swapPip = false;
  bool _wizardOpen = false;
  bool _wizardStartOnTemp = false;
  bool _flashOn = false;
  List<int>? _highlightBadPx;
  bool _showTargetRoi = false;
  double _targetRoiProg = 0;
  String _targetRoiLabel = '';
  final List<SpotPin> _spots = [];

  // Settings drawer stays hidden by default until user taps Settings
  bool _desktopDrawerOpen = false;
  int _activeDrawerTab = 0; // 0=Palette, 1=Fusion, 2=Capture, 3=More

  @override
  void initState() {
    super.initState();
    widget.store.addListener(_onStoreChanged);
    _renderSub = _worker.results.listen(_onRenderOutput);
    _worker.start().then((_) {
      if (mounted) _attachBackend(_createHardwareBackend());
    });
  }

  RenderConfig _currentConfig() => RenderConfig.from(
        widget.store,
        rangeLocked: _rangeLocked,
        lockMinC: _lockMinC,
        lockMaxC: _lockMaxC,
        alignPreview: _alignPreview,
        alignScale: _alignScale,
        alignDx: _alignDx,
        alignDy: _alignDy,
      );

  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  CameraBackend _createHardwareBackend() {
    if (Platform.isAndroid) return AndroidUsbBackend();
    return LinuxLibusbBackend();
  }

  void _attachBackend(CameraBackend backend) {
    _frameSub?.cancel();
    _infoSub?.cancel();
    _statusSub?.cancel();
    _rotSub?.cancel();
    _backend = backend;

    _frameSub = backend.frames.listen((frame) {
      if (_frozen) return;
      _lastFrame = frame;
      _worker.submit(frame, _currentConfig(), frozen: false, resetTemporal: false);
    });
    _infoSub = backend.deviceInfo.listen((d) {
      if (mounted) setState(() => _info = d);
    });
    _statusSub = backend.status.listen((s) {
      if (mounted) setState(() => _statusText = s);
    });
    _rotSub = backend.displayRotationDeg.listen((deg) {
      if (mounted && deg != _displayRotDeg) {
        setState(() => _displayRotDeg = deg);
      }
    });
    backend.start();
  }

  void _onRenderOutput(RenderOutput out) {
    final frame = _lastFrame;
    if (_decodingImage) {
      _pendingOutput = out;
      return;
    }
    _decodingImage = true;
    _lastRender = out;

    if (!_frozen && _wizardOpen && frame != null) {
      _wizardKey.currentState?.onLiveFrame(frame, out);
    }

    ui.decodeImageFromPixels(
      out.mainRgba, out.outW, out.outH, ui.PixelFormat.rgba8888,
      (mainImg) {
        void finish(ui.Image? visImg) {
          if (!mounted) {
            mainImg.dispose();
            visImg?.dispose();
            _decodingImage = false;
            return;
          }
          final oldMain = _mainImage;
          final oldVis = _visImage;
          _mainImage = mainImg;
          if (visImg != null) _visImage = visImg;
          oldMain?.dispose();
          if (visImg != null) oldVis?.dispose();
          _decodingImage = false;

          // Repaint ONLY the thermal viewport & status pill — keeps UI at full 60/120 Hz!
          _frameTick.value++;

          if (_recorder.isRecording && !_frozen) {
            _pushCapturedVideoFrame();
          }
          final next = _pendingOutput;
          if (next != null) {
            _pendingOutput = null;
            _onRenderOutput(next);
          }
        }

        if (out.visRgba != null && out.visW > 0 && out.visH > 0) {
          ui.decodeImageFromPixels(
            out.visRgba!, out.visW, out.visH, ui.PixelFormat.rgba8888, finish,
          );
        } else {
          finish(null);
        }
      },
    );
  }

  void _reRenderCurrent({bool resetTemporal = false}) {
    final f = _lastFrame;
    if (f != null) {
      _worker.submit(f, _currentConfig(), frozen: true, resetTemporal: resetTemporal);
    }
    _frameTick.value++;
    setState(() {});
  }

  Future<void> _capturePhoto() async {
    if (_mainImage == null || _lastRender == null) {
      _toast('No thermal frame ready');
      return;
    }
    if (Platform.isAndroid && widget.store.saveLocation && !_locationPrompted) {
      _locationPrompted = true;
      await MediaExporter.requestLocationPermission();
    }
    if (!mounted) return;
    final mainImg = _mainImage;
    final rr = _lastRender;
    if (mainImg == null || rr == null) {
      _toast('No thermal frame ready');
      return;
    }
    setState(() => _flashOn = true);
    Future<void>.delayed(const Duration(milliseconds: 140), () {
      if (mounted) setState(() => _flashOn = false);
    });
    final primaryColor = Theme.of(context).colorScheme.primary;
    final rot = OrientationMapper.computeRotationCw(
      widget.store.baseMountDeg,
      _displayRotDeg,
      widget.store.selfieMirror,
    );
    final spec = computeExportSpec(
      rotDeg: rot,
      mirror: widget.store.selfieMirror,
      viewMode: widget.store.viewMode,
      swapPip: _swapPip,
      hasVisible: _visImage != null,
      showColorbar: widget.store.captureShowColorbar,
      isPhoto: true,
    );
    final overlays = SceneOverlayOptions.fromCaptureStore(widget.store);
    final img = await renderThermalExportImage(
      mainImage: mainImg,
      visibleImage: _visImage,
      renderOutput: rr,
      store: widget.store,
      spec: spec,
      overlays: overlays,
      rangeLocked: _rangeLocked,
      spots: _spots,
      primaryColor: primaryColor,
    );
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    final w = img.width, h = img.height;
    img.dispose();
    if (bd == null) return;
    final err = await MediaExporter.savePhoto(
      rgbaBytes: bd.buffer.asUint8List(),
      width: w,
      height: h,
      frame: _lastFrame,
      render: rr,
      store: widget.store,
    );
    if (err != null) _toast(err);
  }

  Future<void> _toggleRecord() async {
    if (_recorder.isRecording) {
      _recTimer?.cancel();
      _recordingSpec = null;
      _recordingOverlays = null;
      await _recorder.stop();
      setState(() {});
      return;
    }
    if (_mainImage == null || _lastRender == null) {
      _toast('No live frame to record');
      return;
    }
    if (Platform.isAndroid && widget.store.saveLocation && !_locationPrompted) {
      _locationPrompted = true;
      await MediaExporter.requestLocationPermission();
    }
    if (!mounted) return;
    final rot = OrientationMapper.computeRotationCw(
      widget.store.baseMountDeg,
      _displayRotDeg,
      widget.store.selfieMirror,
    );
    final spec = computeExportSpec(
      rotDeg: rot,
      mirror: widget.store.selfieMirror,
      viewMode: widget.store.viewMode,
      swapPip: _swapPip,
      hasVisible: _visImage != null,
      showColorbar: widget.store.captureShowColorbar,
      isPhoto: false,
    );
    final overlays = SceneOverlayOptions.fromCaptureStore(widget.store);
    final primaryColor = Theme.of(context).colorScheme.primary;

    final ok = await _recorder.start(
      width: spec.outputW,
      height: spec.outputH,
      requestAudio: widget.store.recordMicAudio,
      includeLocation: widget.store.saveLocation,
    );
    if (!ok) {
      _toast('Could not start video recording');
      return;
    }
    _recordingSpec = spec;
    _recordingOverlays = overlays;
    _recordingPrimaryColor = primaryColor;
    _recTimer?.cancel();
    _recTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (mounted) setState(() {});
    });
    _toast(_recorder.isAudioActive ? 'Recording MP4 + mic audio' : 'Recording MP4');
    setState(() {});
  }

  Future<void> _pushCapturedVideoFrame() async {
    final mainImg = _mainImage;
    final rr = _lastRender;
    final spec = _recordingSpec;
    final overlays = _recordingOverlays;
    if (mainImg == null || rr == null || spec == null || overlays == null) return;
    if (_exportingVideoFrame) return;
    _exportingVideoFrame = true;
    try {
      final img = await renderThermalExportImage(
        mainImage: mainImg,
        visibleImage: _visImage,
        renderOutput: rr,
        store: widget.store,
        spec: spec,
        overlays: overlays,
        rangeLocked: _rangeLocked,
        spots: _spots,
        primaryColor: _recordingPrimaryColor,
      );
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final w = img.width, h = img.height;
      img.dispose();
      if (bd != null) {
        await _recorder.pushRgbaFrame(bd.buffer.asUint8List(), w, h);
      }
    } finally {
      _exportingVideoFrame = false;
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ));
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStoreChanged);
    _recTimer?.cancel();
    _recorder.stop();
    _frameSub?.cancel();
    _renderSub?.cancel();
    _infoSub?.cancel();
    _statusSub?.cancel();
    _rotSub?.cancel();
    _backend.dispose();
    _worker.dispose();
    _frameTick.dispose();
    _mainImage?.dispose();
    _visImage?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isWide = MediaQuery.sizeOf(context).width >= 900;

    final viewport = RepaintBoundary(
      child: ValueListenableBuilder<int>(
        valueListenable: _frameTick,
        builder: (context, _, _) => ThermalViewport(
          mainImage: _mainImage,
          visibleImage: _visImage,
          renderOutput: _lastRender,
          store: widget.store,
          displayRotationDeg: _displayRotDeg,
          rangeLocked: _rangeLocked,
          spots: _spots,
          swapPip: _swapPip,
          alignMode: _wizardOpen && _alignPreview,
          alignScale: _alignScale,
          showTargetRoi: _showTargetRoi,
          targetRoiProgress: _targetRoiProg,
          targetRoiLabel: _targetRoiLabel,
          highlightBadPixels: _highlightBadPx,
          renderVersion: _frameTick.value,
          onToggleUnit: () {
            widget.store.useFahrenheit = !widget.store.useFahrenheit;
            widget.store.save();
            _toast('Units: ${widget.store.useFahrenheit ? '°F' : '°C'}');
            _reRenderCurrent();
          },
          onToggleHud: () => setState(() => _hudVisible = !_hudVisible),
          onToggleSwapPip: () => setState(() => _swapPip = !_swapPip),
          onToggleSpot: (sp) {
            setState(() {
              final idx = _spots.indexWhere((p) {
                final dx = p.nx - sp.nx, dy = p.ny - sp.ny;
                return dx * dx + dy * dy < 0.005;
              });
              if (idx >= 0) {
                _spots.removeAt(idx);
              } else {
                if (_spots.length >= 3) _spots.removeAt(0);
                _spots.add(sp);
              }
            });
          },
          onClearSpots: () => setState(() => _spots.clear()),
          onAlignDelta: (scale, ddx, ddy) => _wizardKey.currentState?.onAlignGesture(scale, ddx, ddy),
        ),
      ),
    );

    final mainCanvas = Stack(
      children: [
        Positioned.fill(child: viewport),
        if (_flashOn)
          Positioned.fill(
            child: IgnorePointer(child: Container(color: Colors.white.withValues(alpha: 0.7))),
          ),
        if (_hudVisible && !_wizardOpen)
          Positioned(
            top: 8, left: 10, right: 10,
            child: ValueListenableBuilder<int>(
              valueListenable: _frameTick,
              builder: (_, _, _) => _buildStatusPill(cs),
            ),
          ),
        if (_wizardOpen)
          Positioned(
            left: 12, right: 12, bottom: 12,
            child: CalibrationWizardSheet(
              key: _wizardKey,
              store: widget.store,
              startOnTemp: _wizardStartOnTemp,
              onEnterMsxAlign: (en) {
                setState(() => _alignPreview = en);
                _reRenderCurrent();
              },
              onAlignUpdated: (s, dx, dy) {
                _alignScale = s;
                _alignDx = dx;
                _alignDy = dy;
                _reRenderCurrent();
              },
              onAutoSnap: (s, dx, dy) async {
                final res = await _worker.requestAutoSnap(s, dx, dy);
                if (res != null) {
                  _toast('Edges aligned');
                }
                return res;
              },
              onToggleFreeze: () {
                setState(() => _frozen = !_frozen);
                if (!_frozen) _worker.resetTemporal();
              },
              onRoiOverlay: (show, prog, lbl) => setState(() {
                _showTargetRoi = show; _targetRoiProg = prog; _targetRoiLabel = lbl;
              }),
              onHighlightBadPixels: (idx) => setState(() => _highlightBadPx = idx),
              onCalibrationApplied: () => _reRenderCurrent(resetTemporal: true),
              onClose: () {
                setState(() {
                  _wizardOpen = false;
                  _wizardStartOnTemp = false;
                  _alignPreview = false;
                  _showTargetRoi = false;
                  _highlightBadPx = null;
                });
                _reRenderCurrent();
              },
            ),
          ),
        if (_hudVisible && !_wizardOpen)
          Positioned(
            left: 12,
            right: 12,
            bottom: 14,
            child: _buildCameraBar(cs, isWide),
          ),
      ],
    );

    return Scaffold(
      backgroundColor: const Color(0xFF0A0C10),
      body: SafeArea(
        child: isWide
            ? Row(
                children: [
                  Expanded(child: mainCanvas),
                  if (_desktopDrawerOpen && !_wizardOpen)
                    Container(
                      width: 360,
                      color: cs.surfaceContainerLow,
                      child: _buildSettingsContent(
                        cs,
                        onClose: () => setState(() => _desktopDrawerOpen = false),
                        closeBeforeWizard: () => setState(() {
                          _desktopDrawerOpen = false;
                          _wizardStartOnTemp = false;
                          _wizardOpen = true;
                        }),
                        closeBeforeQuickTemp: () => setState(() {
                          _desktopDrawerOpen = false;
                          _wizardStartOnTemp = true;
                          _wizardOpen = true;
                        }),
                      ),
                    ),
                ],
              )
            : mainCanvas,
      ),
    );
  }

  Widget _buildStatusPill(ColorScheme cs) {
    final rec = _recorder.isRecording;
    final elapsedSec = _recorder.elapsedMs ~/ 1000;
    final r = _lastRender;
    final shutterBusy = r != null && (r.ffcState == 'FFC_IN_PROGRESS' || r.ffcState == 'FFC_DESIRED');
    final hasBattery = _info.batteryPct >= 0;
    final waiting = r == null;

    // Only show status elements for dynamic or notable state (avoid noisy constant telemetry).
    if (!waiting && !_frozen && !rec && !shutterBusy && !hasBattery) {
      return const SizedBox.shrink();
    }

    final statusLabel = waiting
        ? _statusText
        : _frozen
            ? 'Paused'
            : (r.ffcState == 'FFC_IN_PROGRESS' ? 'Calibrating shutter' : 'Shutter soon');
    final showText = waiting || _frozen || shutterBusy;

    return Align(
      alignment: Alignment.topCenter,
      child: Material(
        color: cs.surfaceContainerHigh.withValues(alpha: 0.80),
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_frozen) ...[
                Icon(Icons.pause_rounded, size: 15, color: cs.onSurface),
                const SizedBox(width: 4),
              ],
              if (showText)
                Flexible(
                  child: Text(
                    statusLabel,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: cs.onSurface),
                  ),
                ),
              if (rec) ...[
                if (showText) const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFFCC2222),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.fiber_manual_record_rounded, size: 10, color: Colors.white),
                      const SizedBox(width: 4),
                      Text(
                        '${(elapsedSec ~/ 60).toString().padLeft(2, '0')}:${(elapsedSec % 60).toString().padLeft(2, '0')}',
                        style: const TextStyle(color: Colors.white, fontSize: 11.5, fontFeatures: [FontFeature.tabularFigures()], fontWeight: FontWeight.w600),
                      ),
                      if (_recorder.isAudioActive) ...[
                        const SizedBox(width: 4),
                        const Icon(Icons.mic_rounded, size: 12, color: Colors.white),
                      ],
                    ],
                  ),
                ),
              ],
              if (hasBattery) ...[
                if (showText || rec) const SizedBox(width: 10),
                if (_info.isCharging) ...[
                  Icon(Icons.bolt_rounded, size: 14, color: cs.primary),
                  const SizedBox(width: 1),
                ],
                Text(
                  '${_info.batteryPct}%',
                  style: TextStyle(
                    fontSize: 12,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    fontWeight: FontWeight.w600,
                    color: _info.batteryPct <= 15
                        ? cs.error
                        : (_info.batteryPct <= 25 ? Colors.amber : cs.onSurfaceVariant),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Camera-style bottom bar: Settings (hidden menu) | BIG Photo Shutter | BIG Video Record.
  Widget _buildCameraBar(ColorScheme cs, bool isWide) {
    final rec = _recorder.isRecording;
    final drawerOpen = isWide && _desktopDrawerOpen;
    return Align(
      alignment: Alignment.bottomCenter,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Hidden settings menu trigger
          SizedBox(
            width: 56,
            height: 56,
            child: IconButton.filledTonal(
              tooltip: 'Settings',
              style: IconButton.styleFrom(
                backgroundColor: drawerOpen
                    ? cs.primaryContainer.withValues(alpha: 0.92)
                    : cs.surfaceContainerHigh.withValues(alpha: 0.82),
                foregroundColor: drawerOpen ? cs.onPrimaryContainer : cs.onSurface,
              ),
              icon: Icon(drawerOpen ? Icons.close_rounded : Icons.settings_rounded, size: 26),
              onPressed: () {
                if (isWide) {
                  setState(() => _desktopDrawerOpen = !_desktopDrawerOpen);
                } else {
                  _openSettingsSheet();
                }
              },
            ),
          ),
          const SizedBox(width: 24),
          // Big tactile Photo Shutter button
          Semantics(
            button: true,
            label: 'Take photo',
            child: GestureDetector(
              onTap: _capturePhoto,
              child: Container(
                width: 76,
                height: 76,
                padding: const EdgeInsets.all(5),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 3.5),
                  color: Colors.black.withValues(alpha: 0.28),
                  boxShadow: const [
                    BoxShadow(color: Color(0x66000000), blurRadius: 12, offset: Offset(0, 4)),
                  ],
                ),
                child: Container(
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.white,
                  ),
                  child: const Icon(Icons.camera_alt_rounded, color: Color(0xFF15181E), size: 30),
                ),
              ),
            ),
          ),
          const SizedBox(width: 24),
          // Big tactile Video Record / Stop button
          Semantics(
            button: true,
            label: rec ? 'Stop recording' : 'Record video',
            child: GestureDetector(
              onTap: _toggleRecord,
              child: Container(
                width: 68,
                height: 68,
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.white, width: 3),
                  color: Colors.black.withValues(alpha: 0.28),
                  boxShadow: const [
                    BoxShadow(color: Color(0x66000000), blurRadius: 12, offset: Offset(0, 4)),
                  ],
                ),
                child: Center(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 180),
                    curve: Curves.easeOutCubic,
                    width: rec ? 26 : 50,
                    height: rec ? 26 : 50,
                    decoration: BoxDecoration(
                      color: const Color(0xFFFF3B30),
                      borderRadius: BorderRadius.circular(rec ? 7 : 25),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSettingsContent(
    ColorScheme cs, {
    required VoidCallback onClose,
    required VoidCallback closeBeforeWizard,
    required VoidCallback closeBeforeQuickTemp,
  }) {
    final rr = _lastRender;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
          child: Row(
            children: [
              Icon(Icons.tune_rounded, color: cs.primary, size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Settings',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close_rounded),
                onPressed: onClose,
              ),
            ],
          ),
        ),
        if (rr != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Card.filled(
              color: cs.surfaceContainerHighest,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _metric('Center', widget.store.formatTemp(rr.centerTempC), cs.onSurface),
                    _metric('Max', widget.store.formatTemp(rr.maxTempC), const Color(0xFFFF7A59)),
                    _metric('Min', widget.store.formatTemp(rr.minTempC), const Color(0xFF56CCF2)),
                  ],
                ),
              ),
            ),
          ),
        // Quick actions moved out of main viewfinder bar
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _toggleRangeLock,
                  icon: Icon(_rangeLocked ? Icons.lock_rounded : Icons.lock_open_rounded, size: 16),
                  label: Text(_rangeLocked ? 'Locked' : 'Span', style: const TextStyle(fontSize: 12)),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () { setState(() => _frozen = !_frozen); if (!_frozen) _worker.resetTemporal(); },
                  icon: Icon(_frozen ? Icons.play_arrow_rounded : Icons.pause_rounded, size: 16),
                  label: Text(_frozen ? 'Live' : 'Freeze', style: const TextStyle(fontSize: 12)),
                ),
              ),
              const SizedBox(width: 6),
              IconButton.outlined(
                tooltip: 'Set Known Temp',
                icon: const Icon(Icons.thermostat_rounded, size: 18),
                onPressed: closeBeforeQuickTemp,
              ),
              const SizedBox(width: 4),
              IconButton.outlined(
                tooltip: 'Rotate mount +90°',
                icon: const Icon(Icons.rotate_right_rounded, size: 18),
                onPressed: () {
                  widget.store.baseMountDeg = (widget.store.baseMountDeg + 90) % 360;
                  widget.store.save();
                  setState(() {});
                },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 0, label: Text('Palette', style: TextStyle(fontSize: 12))),
              ButtonSegment(value: 1, label: Text('Fusion', style: TextStyle(fontSize: 12))),
              ButtonSegment(value: 2, label: Text('Capture', style: TextStyle(fontSize: 12))),
              ButtonSegment(value: 3, label: Text('More', style: TextStyle(fontSize: 12))),
            ],
            selected: {_activeDrawerTab},
            onSelectionChanged: (s) => setState(() => _activeDrawerTab = s.first),
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: switch (_activeDrawerTab) {
              0 => PaletteStrip(store: widget.store, onChanged: _reRenderCurrent),
              1 => FusionControls(store: widget.store, onChanged: _reRenderCurrent),
              2 => CaptureControls(store: widget.store, onChanged: _reRenderCurrent),
              _ => SettingsControls(
                  store: widget.store,
                  onChanged: _reRenderCurrent,
                  onOpenWizard: closeBeforeWizard,
                  onDumpDiag: () {
                    onClose();
                    _backend.requestDiagnosticsDump();
                    _toast('Diagnostic dump requested');
                  },
                ),
            },
          ),
        ),
      ],
    );
  }

  Widget _metric(String label, String value, Color color) => Column(
        children: [
          Text(label, style: const TextStyle(fontSize: 10.5, color: Colors.white60)),
          Text(value, style: TextStyle(fontFamily: 'monospace', fontSize: 14, fontWeight: FontWeight.bold, color: color)),
        ],
      );

  void _toggleRangeLock() {
    final rr = _lastRender;
    setState(() {
      if (_rangeLocked) {
        _rangeLocked = false;
      } else if (rr != null) {
        _rangeLocked = true;
        _lockMinC = rr.spanMinC;
        _lockMaxC = rr.spanMaxC;
      }
    });
    _reRenderCurrent();
  }

  void _openSettingsSheet() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => ListenableBuilder(
        listenable: Listenable.merge([widget.store]),
        builder: (ctx, _) => StatefulBuilder(
          builder: (ctx, setSheetState) {
            void refresh() {
              _reRenderCurrent();
              setSheetState(() {});
            }
            return SizedBox(
              height: MediaQuery.sizeOf(ctx).height * 0.72,
              child: _buildSettingsSheetBody(ctx, Theme.of(ctx).colorScheme, setSheetState, refresh),
            );
          },
        ),
      ),
    );
  }

  Widget _buildSettingsSheetBody(
    BuildContext ctx,
    ColorScheme cs,
    StateSetter setSheetState,
    VoidCallback refresh,
  ) {
    final rr = _lastRender;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (rr != null)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
            child: Card.filled(
              color: cs.surfaceContainerHighest,
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceAround,
                  children: [
                    _metric('Center', widget.store.formatTemp(rr.centerTempC), cs.onSurface),
                    _metric('Max', widget.store.formatTemp(rr.maxTempC), const Color(0xFFFF7A59)),
                    _metric('Min', widget.store.formatTemp(rr.minTempC), const Color(0xFF56CCF2)),
                  ],
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () { _toggleRangeLock(); setSheetState(() {}); },
                  icon: Icon(_rangeLocked ? Icons.lock_rounded : Icons.lock_open_rounded, size: 16),
                  label: Text(_rangeLocked ? 'Locked' : 'Span', style: const TextStyle(fontSize: 12)),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    setState(() => _frozen = !_frozen);
                    if (!_frozen) _worker.resetTemporal();
                    setSheetState(() {});
                  },
                  icon: Icon(_frozen ? Icons.play_arrow_rounded : Icons.pause_rounded, size: 16),
                  label: Text(_frozen ? 'Live' : 'Freeze', style: const TextStyle(fontSize: 12)),
                ),
              ),
              const SizedBox(width: 6),
              IconButton.outlined(
                tooltip: 'Set Known Temp',
                icon: const Icon(Icons.thermostat_rounded, size: 18),
                onPressed: () {
                  Navigator.pop(ctx);
                  setState(() {
                    _wizardStartOnTemp = true;
                    _wizardOpen = true;
                  });
                },
              ),
              const SizedBox(width: 4),
              IconButton.outlined(
                tooltip: 'Rotate mount +90°',
                icon: const Icon(Icons.rotate_right_rounded, size: 18),
                onPressed: () {
                  widget.store.baseMountDeg = (widget.store.baseMountDeg + 90) % 360;
                  widget.store.save();
                  refresh();
                },
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: SegmentedButton<int>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 0, label: Text('Palette', style: TextStyle(fontSize: 12))),
              ButtonSegment(value: 1, label: Text('Fusion', style: TextStyle(fontSize: 12))),
              ButtonSegment(value: 2, label: Text('Capture', style: TextStyle(fontSize: 12))),
              ButtonSegment(value: 3, label: Text('More', style: TextStyle(fontSize: 12))),
            ],
            selected: {_activeDrawerTab},
            onSelectionChanged: (s) {
              setState(() => _activeDrawerTab = s.first);
              setSheetState(() {});
            },
          ),
        ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: switch (_activeDrawerTab) {
              0 => PaletteStrip(store: widget.store, onChanged: refresh),
              1 => FusionControls(store: widget.store, onChanged: refresh),
              2 => CaptureControls(store: widget.store, onChanged: refresh),
              _ => SettingsControls(
                  store: widget.store,
                  onChanged: refresh,
                  onOpenWizard: () { Navigator.pop(ctx); setState(() { _wizardStartOnTemp = false; _wizardOpen = true; }); },
                  onDumpDiag: () {
                    Navigator.pop(ctx);
                    _backend.requestDiagnosticsDump();
                    _toast('Diagnostic dump requested');
                  },
                ),
            },
          ),
        ),
      ],
    );
  }
}
