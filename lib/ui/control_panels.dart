import 'dart:io';
import 'package:material_ui/material_ui.dart';
import '../core/calibration_store.dart';
import '../core/color_palette.dart';
import '../core/radiometry_engine.dart';
import '../platform/media_exporter.dart';

class PaletteStrip extends StatelessWidget {
  final CalibrationStore store;
  final VoidCallback onChanged;

  const PaletteStrip({super.key, required this.store, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      height: 76,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 4),
        itemCount: ThermalPaletteId.values.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (ctx, i) {
          final p = ThermalPaletteId.values[i];
          final sel = p == store.palette;
          final lut = ColorPalette.lutOf(p);
          final cols = List<Color>.generate(
            8, (k) => Color(ColorPalette.rgbaToArgbColor(lut[(k * 36).clamp(0, 255)])),
          );
          return InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () {
              store.palette = p;
              store.save();
              onChanged();
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              width: 82,
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: sel ? cs.primaryContainer : cs.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: sel ? cs.primary : Colors.transparent,
                  width: 2,
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    height: 22,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      gradient: LinearGradient(colors: cols),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    p.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: sel ? FontWeight.w700 : FontWeight.w500,
                      color: sel ? cs.onPrimaryContainer : cs.onSurface,
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class FusionControls extends StatelessWidget {
  final CalibrationStore store;
  final VoidCallback onChanged;

  const FusionControls({super.key, required this.store, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SegmentedButton<ThermalViewMode>(
          showSelectedIcon: false,
          segments: ThermalViewMode.values
              .map((m) => ButtonSegment(value: m, label: Text(m.label, style: const TextStyle(fontSize: 11.5))))
              .toList(),
          selected: {store.viewMode},
          onSelectionChanged: (s) {
            store.viewMode = s.first;
            store.save();
            onChanged();
          },
        ),
        const SizedBox(height: 8),
        _sliderRow(cs, 'MSX Edge', store.msxStrength, 0, 1, '${(store.msxStrength * 100).round()}%', (v) {
          store.msxStrength = v; store.save(); onChanged();
        }),
        _sliderRow(cs, 'Blend Opacity', store.blendOpacity, 0, 1, '${(store.blendOpacity * 100).round()}%', (v) {
          store.blendOpacity = v; store.save(); onChanged();
        }),
        _sliderRow(
          cs, 'Parallax', store.msxParallaxT, 0, 1,
          store.msxParallaxT < 0.05 ? 'Far' : (store.msxParallaxT > 0.95 ? 'Near' : '${(store.msxParallaxT * 100).round()}%'),
          (v) { store.msxParallaxT = v; store.save(); onChanged(); },
        ),
      ],
    );
  }

  Widget _sliderRow(ColorScheme cs, String label, double val, double min, double max,
      String badge, ValueChanged<double> onCh) {
    return Row(
      children: [
        SizedBox(width: 92, child: Text(label, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant))),
        Expanded(child: Slider(value: val.clamp(min, max), min: min, max: max, onChanged: onCh)),
        SizedBox(width: 44, child: Text(badge, textAlign: TextAlign.end, style: const TextStyle(fontFamily: 'monospace', fontSize: 11))),
      ],
    );
  }
}

class CaptureControls extends StatelessWidget {
  final CalibrationStore store;
  final VoidCallback onChanged;

  const CaptureControls({super.key, required this.store, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Applies to saved photos and videos only.',
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
        ),
        const SizedBox(height: 6),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Colorbar'),
          value: store.captureShowColorbar,
          onChanged: (v) { store.captureShowColorbar = v; store.save(); onChanged(); },
        ),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Visible PiP'),
          value: store.captureShowPip,
          onChanged: (v) { store.captureShowPip = v; store.save(); onChanged(); },
        ),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Center Crosshair'),
          value: store.captureShowCenterMarker,
          onChanged: (v) { store.captureShowCenterMarker = v; store.save(); onChanged(); },
        ),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Hot / Cold Markers'),
          value: store.captureShowHotColdMarkers,
          onChanged: (v) { store.captureShowHotColdMarkers = v; store.save(); onChanged(); },
        ),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Pinned Spot Probes'),
          value: store.captureShowSpots,
          onChanged: (v) { store.captureShowSpots = v; store.save(); onChanged(); },
        ),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Rounded Corners'),
          value: store.captureRoundedCorners,
          onChanged: (v) { store.captureRoundedCorners = v; store.save(); onChanged(); },
        ),
        const Divider(height: 18),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Save Raw Bundle with Photo'),
          value: store.saveRawBundle,
          onChanged: (v) { store.saveRawBundle = v; store.save(); onChanged(); },
        ),
        if (Platform.isAndroid)
          SwitchListTile.adaptive(
            dense: true, contentPadding: EdgeInsets.zero,
            title: const Text('Save Location Metadata'),
            value: store.saveLocation,
            onChanged: (v) async {
              if (!v) {
                store.saveLocation = false;
                store.save();
                onChanged();
                return;
              }
              final granted = await MediaExporter.requestLocationPermission();
              store.saveLocation = granted;
              store.save();
              onChanged();
              if (!granted && context.mounted) {
                ScaffoldMessenger.of(context)
                  ..hideCurrentSnackBar()
                  ..showSnackBar(const SnackBar(
                    content: Text('Location permission denied'),
                    behavior: SnackBarBehavior.floating,
                    duration: Duration(seconds: 2),
                  ));
              }
            },
          ),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Record Microphone Audio'),
          value: store.recordMicAudio,
          onChanged: (v) { store.recordMicAudio = v; store.save(); onChanged(); },
        ),
      ],
    );
  }
}

class SettingsControls extends StatelessWidget {
  final CalibrationStore store;
  final VoidCallback onChanged;
  final VoidCallback onOpenWizard;
  final VoidCallback onDumpDiag;

  const SettingsControls({
    super.key,
    required this.store,
    required this.onChanged,
    required this.onOpenWizard,
    required this.onDumpDiag,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        FilledButton.icon(
          onPressed: onOpenWizard,
          icon: const Icon(Icons.tune_rounded),
          label: Text('Calibration Wizard  •  ${store.tempCalSummary}'),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            const Expanded(child: Text('Temperature Unit')),
            SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: true, label: Text('°F')),
                ButtonSegment(value: false, label: Text('°C')),
              ],
              selected: {store.useFahrenheit},
              onSelectionChanged: (s) { store.useFahrenheit = s.first; store.save(); onChanged(); },
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            const Expanded(child: Text('Denoise')),
            SegmentedButton<DenoiseLevel>(
              showSelectedIcon: false,
              segments: DenoiseLevel.values
                  .map((d) => ButtonSegment(value: d, label: Text(d.label, style: const TextStyle(fontSize: 11.5))))
                  .toList(),
              selected: {store.denoiseLevel},
              onSelectionChanged: (s) { store.denoiseLevel = s.first; store.save(); onChanged(); },
            ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          'Min Auto-Span: ${store.useFahrenheit ? '${(store.minAutoSpanC * 1.8).toStringAsFixed(0)}°F' : '${store.minAutoSpanC.toStringAsFixed(0)}°C'}',
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
        ),
        Slider(
          value: store.minAutoSpanC.clamp(1, 20),
          min: 1, max: 20, divisions: 19,
          onChanged: (v) { store.minAutoSpanC = v; store.save(); onChanged(); },
        ),
        Text(
          'Hot Alert Threshold: ${store.useFahrenheit ? '${RadiometryEngine.cToF(store.isothermThresholdC).toStringAsFixed(0)}°F' : '${store.isothermThresholdC.toStringAsFixed(0)}°C'}',
          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
        ),
        Slider(
          value: store.isothermThresholdC.clamp(0, 120),
          min: 0, max: 120,
          onChanged: (v) { store.isothermThresholdC = v; store.save(); onChanged(); },
        ),
        Wrap(
          spacing: 6,
          children: [
            for (final e in const [('Matte .95', 0.95), ('Skin .98', 0.98), ('Paint .85', 0.85), ('Metal .60', 0.60)])
              ChoiceChip(
                label: Text(e.$1, style: const TextStyle(fontSize: 11)),
                selected: (store.emissivity - e.$2).abs() < 0.015,
                onSelected: (_) { store.emissivity = e.$2; store.save(); onChanged(); },
              ),
          ],
        ),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Column Destriping'),
          value: store.destripeEnabled,
          onChanged: (v) { store.destripeEnabled = v; store.save(); onChanged(); },
        ),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Center Crosshair'),
          value: store.showCenterMarker,
          onChanged: (v) { store.showCenterMarker = v; store.save(); onChanged(); },
        ),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Hot / Cold Markers'),
          value: store.showHotColdMarkers,
          onChanged: (v) { store.showHotColdMarkers = v; store.save(); onChanged(); },
        ),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Visible PiP'),
          value: store.showPip,
          onChanged: (v) { store.showPip = v; store.save(); onChanged(); },
        ),
        SwitchListTile.adaptive(
          dense: true, contentPadding: EdgeInsets.zero,
          title: const Text('Mirror / Selfie Flip'),
          value: store.selfieMirror,
          onChanged: (v) { store.selfieMirror = v; store.save(); onChanged(); },
        ),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          onPressed: onDumpDiag,
          icon: const Icon(Icons.bug_report_outlined, size: 18),
          label: const Text('Dump USB Diagnostics'),
        ),
      ],
    );
  }
}
