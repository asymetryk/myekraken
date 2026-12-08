# MyeKraken Handoff

## Current Status

**MyeKraken** is a native macOS 15+ (Swift 6, `SWIFT_STRICT_CONCURRENCY: complete`, SwiftUI, Core Audio, ScreenCaptureKit, Accelerate/vDSP, Metal) Cthugha-inspired real-time audio visualizer built cleanly from behavioral contracts (`cthugha-clean-room-review.md` and `myekraken-conceptualization.md`).

All five implementation phases are complete and verified via `xcodegen generate && make build && make test`.

---

## Architecture Overview

### 1. Real-Time Audio Pipeline (`MyeKraken/Audio/`, `MyeKraken/Analysis/`)
- **Sources:**
  - `CoreAudioInputSource`: Physical microphones / line inputs / aggregate devices via `AVAudioEngine` (`outputFormat(forBus: 0)` tap), `OSAllocatedUnfairLock`-synchronized lifecycle, disconnect detection, and retained `CFString` memory management (`takeRetainedValue()`).
  - `ScreenCaptureAudioSource`: System audio (per display) and individual running application audio via `ScreenCaptureKit`, synchronized callback state, `mDataByteSize` bounds checking, and chunked writes for callbacks `> 8192` frames.
  - `FileAudioSource`: Non-blocking looping playback (`scheduleFile(_:at:completionHandler:)` before `player.play()`) with balanced security-scoped resource access and persistent bookmarks in `BookmarkStore` (`AudioCoordinator.swift`).
  - `AudioSourceDiscovery`: Discovers input devices, ScreenCaptureKit displays, running applications, and saved audio files.
- **Lock-Free Transport:**
  - `AudioRingBuffer`: Single-producer/single-consumer ring enforcing strict single-writer ownership (`writeCounter` producer-only, `readCounter` consumer-only), drop-newest overflow handling, and monotonic atomic `discardFloor` for sample-rate changes and resets.
  - `RealtimeAudioHub`: Feeds mono downmix into `analysisRing` and stereo 320-sample blocks into `StereoWaveformSnapshotStore`, synchronizing `reset()` with `writeStereo()` via an atomic `resetGeneration`.
- **Spectral & Onset Analysis (`AudioAnalyzer.swift`):**
  - 2048-point Hann-windowed vDSP FFT (`hopSize = 1024`) driven by non-deadlocking `Atomic<Bool>` + generation-gated polling on `workerQueue`.
  - Separate `readBuffer` and `windowedBuffer` plus preallocated `magnitudes` and `bands` arrays eliminate buffer aliasing and per-hop allocations.
  - Unwindowed RMS/peak via `vDSP_rmsqv` / `vDSP_maxmgv`, positive spectral flux above an 8-hop moving baseline for onset/transient detection, and hop-duration-derived attack/release smoothing.

### 2. Shared Swift/Metal ABI & Rendering Pipeline (`MyeKraken/Rendering/`)
- **Compiler-Verified C ABI (`MyeKraken/Rendering/Shaders/ShaderTypes.h` + `module.modulemap`):**
  - `ShaderRenderUniforms`, `ShaderWaveformBuffer` (`float left[320]; float right[320];`), and `ShaderWaveState` are imported directly in Swift (`import ShaderTypes`) and Metal (`#include "ShaderTypes.h"`), eliminating manual layout duplication and Swift pointer UB.
- **Cthugha-Ordered Compute Pipeline (`MetalRenderer.swift`, `Visualizer.metal`):**
  - Triple-buffered `inFlight` semaphore (`3`) with 3 rotating GPU buffers (`waveform`, `palette`, `table`, `waveState`) and 3 `.r16Float` private intermediate textures.
  - Alias-free stage sequence:
    `retained → [optional translateKernel] → feedbackKernel → waveKernel → presentKernel`
  - Resolution-independent bilinear sampling (`linearSampler`) scaled to a virtual `320×200` grid.
  - Canonical 256-entry seed-time intensity tables (`IntensityTableLibrary.swift`) applied inside `waveKernel` so unseeded background stays pure black (`0.0`).
  - All 8 palettes (`PaletteLibrary`) guarantee pure black `(0, 0, 0, 1)` at index `0` and smooth dark-to-bright ramps with corrected HSV sextant math. Optional audio-reactive palette cycling (`paletteModulation`) shifts indices `1...255` while preserving black index `0`.
  - CPU-driven `WaveSimulationState` updates persistent walkers, gravity/wall-bouncing fireworks, and expanding rotating rings once per frame.

### 3. Curated Orthogonal Effect Registries (`MyeKraken/Presets/VisualPreset.swift`)
Schema version **3** with automatic migration from legacy v1 and v2 raw values during `init(from:)` decoding:

| Registry | Count | Curated Cases |
|---|---:|---|
| `WaveEffect` | 11 | `waveform`, `dots`, `spikes`, `lissajous`, `scanSweep`, `lightning`, `fireFlies`, `zippy`, `spiral`, `pyro`, `warp` |
| `FeedbackEffect` | 7 | `flameUp`, `flameSide`, `water`, `skyline`, `weird`, `rippleShear`, `fade` |
| `TranslationMap` | 7 | `none` (bypass), `swirl`, `zoomOut`, `zoomIn`, `orbit`, `tunnel`, `ripple` |
| `DisplayTransform` | 8 | `upwards`, `downwards`, `horizontalSplitOut`, `horizontalSplitIn`, `kaleidoscope`, `rotate90Mirror`, `rotate90MirrorReversed`, `kaleidoscope90` |
| `ColorTable` | 6 | `identity`, `inverse`, `centerPeak`, `centerValley`, `threshold`, `harmonicPulse` |
| `Palette` | 8 | `fire`, `ice`, `electric`, `psychedelic`, `ember`, `ocean`, `neon`, `monochrome` |

Seven curated built-in presets with deterministic UUIDs (`Classic Fire`, `Orbital Vortex`, `Lissajous Kaleidoscope`, `Pyro Burst`, `Warp Tunnel`, `Zippy Plasma`, `Skyline Lightning`) are protected from deletion in `PresetStore`.

### 4. Product Surface, Diagnostics & Keyboard Controls (`MyeKraken/App/`)
- **Inspector (`ContentView.swift`, `MyeKrakenApp.swift`):**
  - Grouped audio source picker (Input Devices, System Audio, Applications, Audio Files), Start/Restart/Stop transport, Refresh, and Audio File importer.
  - Preset selector, inline name editor (user presets), Save / Duplicate / Delete.
  - Auto-selection (`AutomaticSelectionController` + `PresetRandomizer`): Auto-Cycle toggle, Lock toggle (unlocking triggers immediate randomization), Randomize button, and per-field lock buttons on every effect and parameter.
  - Continuous sliders for `intensity`, `warp`, `rotation`, `diffusion`, `decay`, `symmetry`.
  - Live Diagnostics: source/status, RMS/peak, 32-band `BandSpectrum` mini-visualizer, analyzer latency/rate/drops/discontinuities/backlog, renderer FPS, drawable size, frame count, GPU failures, and `rendererError`.
- **Shortcuts:**
  - Global menu: `⌥⌘I` Toggle Inspector, `⌘F` Toggle Full Screen, `⌘R` Randomize Preset.
  - Focused canvas (`VisualizerMTKView`): `w` wave, `f` feedback, `!` translation, `p` palette, `t` table, `d` display, `s` palette modulation, `L` lock toggle, `Space` randomize.
- **Entitlements (`Config/MyeKraken.entitlements`):** Includes `com.apple.security.device.audio-input = true` for Hardened Runtime microphone capture.

---

## Verification

Verified via:
- `xcodegen generate`
- `make build` (`BUILD SUCCEEDED`, Swift 6 strict concurrency `complete`)
- `make test` (`31` tests executed, `0` failures):
  - `MetalAcceptanceTests`: Exhaustive pairwise Metal GPU acceptance checks across all 7 feedbacks, all 11 waves, all 7 translation maps (plus `.none` identity), all 8 centered/symmetric display transforms, all 6 seed-time color tables (preserving black background), all 8 palettes (black index `0`, smooth HSV transitions, `paletteModulation` preserving black), and 120-frame finite stability.
  - `FocusedTests` & `CoreTests`: Curated registry counts/IDs, shared `ShaderTypes` layout alignment, `AudioAnalyzer` stop/no-deadlock and onset/band/decay tests, `AudioRingBuffer` single-writer wraparound and concurrent stress test, `RealtimeAudioHub` stereo/reset handshake, `AudioCoordinator` source-loss/race tests, `FileAudioSource` non-hanging WAV playback test, `PresetStore` CRUD & built-in protection, and v1/v2 → v3 preset migration decoding.

---

## Known Limitations & Follow-Up Opportunities
- **Permissions in unsigned Debug runs:** macOS Microphone and Screen & System Audio Recording permissions require signing identity stability across launches; `Scripts/archive.sh` supports signed/notarized Release builds with the audio-input entitlement already configured.
- **Multi-display selector:** Full-screen toggles the active window's display via `⌘F`; an explicit target-display switcher can be added later if desired.
- **External assets:** External Fractint `.MAP` palette files and `.TAB` binary maps are intentionally omitted in favor of clean-room procedural palettes and translation shaders.
