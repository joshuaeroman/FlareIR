# FlareIR

An open-source thermal camera app for **Android** and **Linux** (Flatpak).

Plug in a compatible FLIR One camera (`0x09cb:0x1996`) to view live radiometric temperatures, blend visible edges, record photos and videos with audio, and calibrate accuracy against a reference thermometer.

## Compatibility

FlareIR only supports **FLIR One** USB cameras that enumerate as `0x09cb:0x1996` (shared across multiple FLIR One models rather than unique to one unit).

- **Tested:** USB-C `80×60` FLIR One
- **Untested:** Other `0x09cb:0x1996` FLIR One variants (`160×120` frames are handled in code, but have not been hardware-tested)
- **Not supported:** Other USB thermal cameras (such as UVC-based dongles or cameras using different vendor protocols)

## Features

- **Camera-first layout:** Full-screen viewfinder with large **Photo** and **Video** buttons. Secondary controls live in the **Settings** menu until needed.
- **Adaptive styling:** Follows Android wallpaper colors on Android 12+ and adapts between phones, landscape, foldables, and desktop windows.
- **Separate thermal & visible streams:** Choose **Edge Fusion** (visible outlines over thermal), **Alpha Blend**, **Thermal**, **Visible**, **Picture-in-Picture**, or **Side-by-Side Split**.
- **Noise reduction:** Motion-adaptive temporal averaging, optional edge-preserving smoothing, column destriping, and a minimum auto-span floor reduce grain on low-contrast walls.
- **7 palettes:** `Ironbow`, `Turbo`, `Inferno`, `Arctic`, `White Hot`, `Black Hot`, and `Hot Alert` (highlights pixels above a chosen threshold).
- **Photo & video capture:** Saves JPEGs and MP4 videos (`DCIM/FlareIR/` on Android so Google Photos picks them up, `~/Pictures/FlareIR/` and `~/Videos/FlareIR/` on Linux) with optional microphone audio, timestamps, Android location metadata, and a raw radiometric bundle (16-bit thermal frame, visible JPEG, JSON metadata).
- **Spot meters:** Tap to pin up to 3 spot temperatures, see center and min/max readings, tap the colorbar to toggle `°F` / `°C`, or double-tap to hide controls.
- **Calibration tools:**
  - **Temperature:** Point at a surface with a known temperature for a quick 1-point offset, or add a 2nd point to solve window transmission across the full range.
  - **Edge alignment:** Drag and zoom visible outlines onto thermal edges, use **Align**, and optionally set close-up parallax.
  - **Dead pixels:** 2-second capture against a blank wall to mask stuck or hot pixels.
- **Rotation & locale defaults:** Handles all four screen rotations and fold/unfold changes without dropping USB, and defaults to `°F` in Fahrenheit locales or `°C` elsewhere.

## Quick Start

### Android
1. Install the **FlareIR** APK on an Android device with USB Host support.
2. Plug in your compatible USB-C thermal camera (`0x09cb:0x1996`).
3. Choose **FlareIR** when prompted and grant USB permission.
4. Grant microphone permission on first video recording if you want audio.

### Linux (Flatpak)
1. Grant your user read/write USB access (one-time setup):
   ```bash
   echo 'SUBSYSTEM=="usb", ATTR{idVendor}=="09cb", ATTR{idProduct}=="1996", MODE="0666"' | sudo tee /etc/udev/rules.d/99-flareir.rules
   sudo udevadm control --reload-rules && sudo udevadm trigger --attr-match=idVendor=09cb --attr-match=idProduct=1996
   ```
2. Install the Flatpak bundle:
   ```bash
   flatpak install --user -y com.joshuaroman.FlareIR.flatpak
   ```
3. Launch from your app launcher or run:
   ```bash
   flatpak run com.joshuaroman.FlareIR
   ```

## Gestures

| Gesture | Action |
|---|---|
| Tap viewfinder | Pin or remove a spot probe (up to 3) |
| Long-press viewfinder | Clear all spot probes |
| Double-tap viewfinder | Hide or show controls |
| Tap colorbar | Toggle `°F` / `°C` |
| Tap PiP thumbnail | Swap thermal and visible views |

## Temperature Calibration

Compact USB thermal dongles often read several degrees warm because internal electronics heat the housing and protective IR window.

1. Open **Settings** and tap the **thermometer icon**.
2. Aim the yellow center box at a uniform matte surface with a known temperature (room wall, stirred ice water, or a thermometer-checked object — avoid bare shiny metal).
3. Enter the known temperature and emissivity (default `0.95` for matte surfaces), then tap **Match This Spot**.
4. Tap **Apply 1-Pt** immediately, or capture a second point at least `18°F` (`10°C`) away to account for window transmission as the camera warms up.

## Saved Files

| Platform | Photos (JPEG) | Videos (MP4) | Raw Bundles & Diagnostics |
|---|---|---|---|
| Android | `DCIM/FlareIR/` | `DCIM/FlareIR/` | App external files (`captures/`) |
| Linux | `~/Pictures/FlareIR/` | `~/Videos/FlareIR/` | `~/.local/share/flareir/` |

## Building from Source

### Prerequisites
- **Flutter** (stable, Linux desktop enabled)
- **Android:** JDK 21 and Android SDK/NDK
- **Linux:** `clang`, `cmake`, `ninja`, `gtk3-devel` (`libusb-1.0` and `ffmpeg` at runtime; `org.freedesktop.Platform.codecs-extra` for H.264 Flatpak recording)
- **Flatpak:** `flatpak-builder` (or `org.flatpak.Builder`), `org.freedesktop.Platform//25.08`, and `org.freedesktop.Sdk//25.08`

### Commands
```bash
flutter analyze
flutter test
flutter build apk --release
flutter build linux --release
./flatpak/build-flatpak.sh
```

## Independence & License

FlareIR is an independent, clean-room project and is not affiliated with, endorsed by, or sponsored by any camera manufacturer.

Licensed under the [MIT License](LICENSE).
