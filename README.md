# MyeKraken

**MyeKraken** is a native macOS audio visualizer inspired by the classic Cthugha aesthetic, built cleanly from scratch with **Swift 6**, **SwiftUI**, **Core Audio**, **ScreenCaptureKit**, **Accelerate/vDSP**, and **Metal**.

## Executive Summary

MyeKraken transforms live microphone input, macOS system audio, individual application audio, or local audio files into fluid, persistent real-time visuals at 60 FPS. Instead of dozens of redundant variants, it pairs a curated set of orthogonal composable stages—**12 wave generators**, **10 feedback dynamics**, **7 procedural translation warps**, **9 centered display transforms**, **6 seed-time intensity tables**, and **12 pure-black-anchored color palettes** (including classic Cthugha-inspired **Blue Fire**, **Solar**, **Metallic Chrome**, and **Oil Slick** ramps)—with continuous real-time controls for **Animation Speed**, **Audio Influence**, **Attractor Center (X/Y)**, **Intensity**, **Warp**, **Rotation**, **Diffusion**, **Decay**, and **Symmetry**, plus **Classic Overwrite** seeding and a **Classic 320×200 Grid** retro pixel mode. Built-in perceptual Automatic Gain Control (AGC), a floating 32-band spectrum Diagnostics HUD, 11 curated built-in presets, and live single-key Cthugha controls make it responsive across everything from quiet room microphones to full-volume music playback.

For a full architectural and facility-by-facility breakdown, see [TECHNICAL.md](TECHNICAL.md).

---

## Requirements

- **macOS 15.0** or later (Apple Silicon or Intel with Metal support)
- **Xcode** (with macOS SDK and Metal toolchain)
- **XcodeGen** (only needed if regenerating `MyeKraken.xcodeproj` from `project.yml`):
  ```bash
  brew install xcodegen
  ```

---

## How to Build & Run

### Option 1: Build and Launch from the Command Line

1. *(Optional, if `project.yml` changed)* Generate the Xcode project:
   ```bash
   make generate
   ```
2. Build the Debug app bundle:
   ```bash
   make build
   ```
3. Launch **MyeKraken**:
   ```bash
   open ~/Library/Developer/Xcode/DerivedData/MyeKraken-*/Build/Products/Debug/MyeKraken.app
   ```
4. Run the automated unit and Metal GPU acceptance test suite (`34` tests):
   ```bash
   make test
   ```

### Option 2: Run from Xcode (Recommended for Sticky macOS Permissions)

1. Open `MyeKraken.xcodeproj` in Xcode.
2. Select the **MyeKraken** target → **Signing & Capabilities** and choose your Apple ID / Personal Team (signing with a real development identity lets macOS retain Microphone and Screen & System Audio Recording permissions reliably across rebuilds).
3. Press **⌘R** to build and run.

---

## Audio Sources & Permissions

MyeKraken supports four audio sources from the **Audio Source** picker in the inspector:

- **Input Devices:** Microphones, line inputs, USB interfaces, and aggregate Core Audio devices (prompts for **Microphone** access on first use).
- **System Audio & Applications:** Captures full system output or a single running app via ScreenCaptureKit. Click **Enable System Audio…** in the inspector and enable **MyeKraken** under **System Settings → Privacy & Security → Screen & System Audio Recording** (top list), then relaunch or switch back to MyeKraken.
- **Audio Files:** Click the file import button (`+`) in the Audio Source section to play any local audio file on a loop.

---

## Controls & Keyboard Shortcuts

### Menu Shortcuts
| Shortcut | Action |
|---|---|
| `⌥⌘I` | Toggle Inspector Controls |
| `⌥⌘D` | Toggle Floating Diagnostics HUD |
| `⌘F` | Toggle Full Screen |
| `⌘R` | Randomize Preset |

### Live Canvas Shortcuts (Click the visualizer canvas to focus)
| Key | Action |
|---|---|
| `w` | Next Wave effect |
| `f` | Next Feedback dynamic |
| `!` | Next Translation warp |
| `p` | Next Palette |
| `t` | Next Intensity Table |
| `d` | Next Display Transform |
| `s` | Toggle Palette Modulation |
| `L` | Toggle Lock (unlocking triggers a fresh random combination) |
| `Space` | Randomize unlocked fields |

---

## Documentation

- [TECHNICAL.md](TECHNICAL.md) — Architecture and facility-by-facility technical reference
- [cthugha-clean-room-review.md](cthugha-clean-room-review.md) — Clean-room behavioral specification
- [myekraken-conceptualization.md](myekraken-conceptualization.md) — Original product conceptualization
