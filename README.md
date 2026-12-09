# MyeKraken

**MyeKraken** is a cross-platform real-time audio visualizer inspired by the classic Cthugha aesthetic, built cleanly from scratch in **Rust**, **wgpu (WGSL)**, **egui/eframe**, **cpal**, **symphonia**, **realfft**, and a small **Swift ScreenCaptureKit FFI bridge** on macOS.

*(On this `rust-wgpu` branch, the primary application is the portable Rust + `wgpu` + `egui` implementation targeting macOS, Windows, and Linux; the original Swift/Metal macOS project remains intact on `main` and via `make swift-*` targets.)*

## Executive Summary

MyeKraken transforms live microphone input, system/application audio, or local audio files (`WAV`, `MP3`, `FLAC`, `AAC`, `OGG`, `M4A`, `AIFF`) into fluid, persistent real-time visuals at 60+ FPS. Rather than dozens of redundant variants, it pairs a curated set of orthogonal composable stages—**12 wave generators**, **10 feedback dynamics**, **7 procedural translation warps**, **9 centered display transforms**, **6 seed-time intensity tables**, and **12 pure-black-anchored color palettes** (including classic Cthugha-inspired **Blue Fire**, **Solar**, **Metallic Chrome**, and **Oil Slick** ramps)—with continuous real-time controls for **Animation Speed**, **Audio Influence**, **Attractor Center (X/Y)**, **Intensity**, **Warp**, **Rotation**, **Diffusion**, **Decay**, and **Symmetry**, plus **Classic Overwrite** seeding and a **Classic 320×200 Grid** retro pixel mode. Built-in perceptual Automatic Gain Control (AGC), a floating 32-band spectrum Diagnostics HUD, 11 curated built-in presets, and live single-key Cthugha controls make it responsive across everything from quiet room microphones to full-volume music playback.

For a full architectural and facility-by-facility breakdown, see [TECHNICAL.md](TECHNICAL.md) and the three portable specification documents (`SPEC-DSP.md`, `SPEC-RENDERING.md`, `SPEC-PORTING.md`).

---

## Requirements

- **Rust 1.85+** (Edition 2024) and Cargo
- **macOS 15.0+** (Metal via `wgpu`): Xcode Command Line Tools (`xcode-select --install`) for compiling the Swift ScreenCaptureKit FFI static library and assembling `build/MyeKraken.app`
- **Windows 10/11** (Direct3D 12 or Vulkan via `wgpu`): MSVC build tools
- **Linux** (Vulkan via `wgpu`): standard C toolchain + ALSA/PipeWire dev headers (`libasound2-dev`)

---

## How to Build & Run

### macOS (Signed `.app` Bundle — Recommended for System Audio & Dock Icon)

Building the `.app` bundle packages the release binary with `Info.plist`, the compiled Blue Fire Kraken `AppIcon.icns`, and a stable designated-requirement ad-hoc signature so macOS Microphone and Screen & System Audio Recording permissions stick across rebuilds:

1. Build and sign `build/MyeKraken.app`:
   - Run `make build` (or `./Scripts/bundle-macos-rust.sh`)
2. Launch **MyeKraken**:
   - Run `open build/MyeKraken.app` (or `make run`)
3. Run the automated workspace test suite (core DSP/presets, audio file/coordinator, and headless `wgpu` GPU acceptance tests):
   - Run `make test` (or `cargo test --workspace`)
4. Clean build artifacts:
   - Run `make clean`

### Windows, Linux, or Quick Local Dev Run

- Build and launch directly via Cargo: `cargo run --release -p myekraken-app`
- Run all unit and headless GPU tests: `cargo test --workspace`

---

## Audio Sources & Permissions

MyeKraken supports four audio sources from the **Audio Source** panel in the inspector:

- **Input Devices:** Microphones, line inputs, USB interfaces, and loopback/virtual devices via `cpal` (prompts for **Microphone** access on macOS on first use).
- **System Audio & Applications (macOS):** Captures full system output or a single running app via ScreenCaptureKit through `swift/MacScreenCapBridge`. Click **Enable System Audio…** in the inspector and enable **MyeKraken** under **System Settings → Privacy & Security → Screen & System Audio Recording** (top list), then switch back to MyeKraken (sources auto-refresh on focus).
- **Audio Files:** Click **Add File…** in the Audio Source section to open any local audio file and loop it with real-time speaker playback and audio tapping via `symphonia` + `cpal`.

---

## Controls & Keyboard Shortcuts

### Global Shortcuts
| Shortcut | Action |
|---|---|
| `⌘I` / `Ctrl+I` (or `⌥⌘I`) | Toggle Inspector Controls |
| `⌘D` / `Ctrl+D` (or `⌥⌘D`) | Toggle Floating Diagnostics HUD |
| `⌘F` / `Ctrl+F` | Toggle Full Screen |
| `⌘R` / `Ctrl+R` | Randomize Unlocked Fields |

### Live Canvas Shortcuts (When not editing text)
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
- [SPEC-DSP.md](SPEC-DSP.md) — Lock-free audio transport, FFT, perceptual AGC, and onset detection specification
- [SPEC-RENDERING.md](SPEC-RENDERING.md) — 4-pass GPU compute pipeline, shaders, wave physics, palettes, and presets specification
- [SPEC-PORTING.md](SPEC-PORTING.md) — Cross-platform Rust/`wgpu` porting architecture, OS audio mapping, and macOS ScreenCaptureKit Swift FFI bridge spec
- [cthugha-clean-room-review.md](cthugha-clean-room-review.md) — Clean-room behavioral specification
- [myekraken-conceptualization.md](myekraken-conceptualization.md) — Original product conceptualization
