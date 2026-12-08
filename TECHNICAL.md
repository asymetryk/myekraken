# MyeKraken Technical Overview

## Overall Summary

**MyeKraken** is a native macOS (15.0+) real-time audio visualizer inspired by the classic Cthugha aesthetic—built from scratch in **Swift 6** (`SWIFT_STRICT_CONCURRENCY: complete`), **SwiftUI**, **Core Audio**, **ScreenCaptureKit**, **Accelerate/vDSP**, and **Metal**.

Rather than mechanically porting legacy DOS routines or carrying dozens of near-duplicate variants, MyeKraken uses a **curated, orthogonal pipeline**: a small set of genuinely distinct composable stages (`12` waves, `10` feedback dynamics, `7` procedural translation warps, `9` centered display transforms, `6` seed-time intensity tables, and `12` pure-black-anchored color palettes) paired with continuous real-time parameters (`Animation Speed`, `Audio Influence`, `Intensity`, `Warp`, `Rotation`, `Diffusion`, `Decay`, `Symmetry`, and `Attractor Center X/Y`) plus **Classic Overwrite** seeding and an optional **Classic 320×200 Grid** nearest-neighbor simulation mode.

All algorithms, shaders, palettes, intensity curves, and translation maps are clean-room implementations derived from the behavioral contracts in `cthugha-clean-room-review.md` and `myekraken-conceptualization.md`. No original Cthugha source code or binary assets are included.

### End-to-End Runtime Architecture

```mermaid
flowchart LR
    A[Audio Source<br/>Mic / System / App / File] --> B[RealtimeAudioHub<br/>Lock-Free SPSC Ring +<br/>320-Sample Stereo Store]
    B --> C[AudioAnalyzer<br/>2048-pt vDSP FFT,<br/>Perceptual AGC & Onsets]
    B --> E[MetalRenderer<br/>60 FPS Display Loop +<br/>Waveform AGC + Wave Sim]
    C --> E
    E --> F[translateKernel<br/>Optional UV Warp]
    F --> G[feedbackKernel<br/>Advection, Diffusion, Decay]
    G --> H[waveKernel<br/>Audio Seed + Table Lookup]
    H --> I[presentKernel<br/>Display Fold + Palette]
    I --> J[MTKView Canvas +<br/>Diagnostics HUD & Inspector]
```

### Core Engineering Invariants
- **Real-time audio safety:** Core Audio input callbacks (`CoreAudioInputSource`), file mixer taps (`FileAudioSource`), `RealtimeAudioHub`, and `AudioRingBuffer` perform zero locks, zero heap allocations, zero logging, and zero UI/GPU work on the hot sample path. `ScreenCaptureAudioSource` delivers frames on a dedicated serial `DispatchQueue` (outside Core Audio RT IO threads) and checks its active sink under a brief `OSAllocatedUnfairLock`.
- **Strict single-writer concurrency:** Lock-free ring buffers and atomic snapshot stores separate producer and consumer ownership cleanly under Swift 6 complete concurrency checking.
- **Compiler-verified GPU ABI:** Shared C structs (`ShaderTypes.h`) are imported by both Swift and Metal, guaranteeing identical byte layouts without manual duplication or unsafe pointer aliasing.
- **Resolution-independent feedback & optional retro pixel grid:** Intermediate textures store single-channel `.r16Float` intensity values sampled relative to a virtual `320×200` grid so motion and diffusion feel consistent across 1× and Retina displays, with an optional **Classic 320×200 Grid** mode that runs the simulation on an aspect-matched `400×250`-class buffer with nearest-neighbor sampling and temporal sub-texel dithering for crisp DOS-era pixel stepping at any speed.
- **Time-scaled evolution:** A continuous `simTime` clock and exponential decay scaling allow the animation speed (`0.10×–2.00×`) to slow down to classic DOS pacing while still presenting smoothly at 60 FPS.

---

## 1. Audio Capture & Source Coordination

### Executive Summary
MyeKraken supports four native macOS audio input classes—physical Core Audio input devices, full system audio, individual running applications, and local audio files—behind a unified asynchronous lifecycle manager that safely handles hot-plugging, device disconnects, permissions, and source switching without restarting the app.

### Purpose
Decouple OS-specific capture APIs and permission flows from audio analysis and rendering, ensuring stale start/stop tasks or disconnected hardware never corrupt active capture state.

### Technical Overview
- **Source Coordination (`MyeKraken/Audio/AudioCoordinator.swift`):**
  - Implemented as a Swift `actor` (`AudioCoordinator`) owning the active `AudioSource` and `AppStatus` (`.idle`, `.requestingPermission`, `.running`, `.failed(message:)`).
  - Uses a monotonic `generation` token on `select(_:sink:)` and `stop()` so slow or delayed asynchronous source startup calls cannot overwrite a newer selection.
  - Resets downstream buffers via `AudioDiscontinuitySink` on every source transition.
  - Includes a thread-safe `BookmarkStore` (synchronized with `OSAllocatedUnfairLock`) that creates and persists security-scoped bookmarks in `~/Library/Application Support/MyeKraken/bookmarks.json`.
- **Source Discovery (`MyeKraken/Audio/AudioSourceDiscovery.swift`):**
  - Enumerates Core Audio hardware input devices (`kAudioHardwarePropertyDevices`) using `takeRetainedValue()` on Core Audio `CFString` properties to avoid CF leaks.
  - Enumerates ScreenCaptureKit displays (system audio) and running applications (`SCShareableContent`), plus saved audio file bookmarks.
  - Exposes `CGPreflightScreenCaptureAccess()` / `CGRequestScreenCaptureAccess()` helpers for explicit macOS permission checks.
- **Capture Backends:**
  - **Physical Inputs (`CoreAudioInputSource.swift`):** Binds a specific Core Audio `AudioDeviceID` to `AVAudioEngine.inputNode` (never silently substituting the system default if unavailable), installs a tap on `outputFormat(forBus: 0)`, synchronizes lifecycle state via `OSAllocatedUnfairLock`, and listens on `kAudioHardwarePropertyDevices` to detect disconnects.
  - **System & Application Audio (`ScreenCaptureAudioSource.swift`):** Configures an audio-focused `SCStream` (`capturesAudio = true`, `excludesCurrentProcessAudio = true`, minimal 2×2 video config) on a dedicated `DispatchQueue`. Validates Float32 PCM format, bounds-checks `mDataByteSize` on both interleaved and non-interleaved buffers, and chunks callbacks larger than `8192` frames instead of dropping samples.
  - **Audio Files (`FileAudioSource.swift`):** Decodes local audio via `AVAudioFile` + `AVAudioPlayerNode` on `AVAudioEngine`, looping cleanly via `scheduleSegment(_:startingFrame:frameCount:at:completionCallbackType: .dataPlayedBack)` on a dedicated serial loop queue, delivering mixer tap samples lock-free via an `Atomic<Bool>` active flag, and falling back from security-scoped to plain bookmark resolution with balanced `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()` cleanup across both normal stop and error paths.

---

## 2. Lock-Free Real-Time Audio Transport

### Executive Summary
Captured audio streams pass from OS audio threads to the spectral analyzer and Metal renderer through lock-free, preallocated shared buffers—delivering both continuous mono PCM for FFT analysis and 320-sample stereo frames for direct waveform visualization.

### Purpose
Isolate real-time audio callbacks from downstream CPU/GPU jitter while guaranteeing zero data races, zero heap allocations, and clean recovery from overflows or sample-rate changes.

### Technical Overview
- **Single-Producer/Single-Consumer Ring (`MyeKraken/Audio/AudioRingBuffer.swift`):**
  - Fixed-capacity `UnsafeMutablePointer<Float>` ring buffer enforcing strict single-writer ownership: `writeCounter` is written only by the producer (`writeMono`), and `readCounter` is written only by the consumer (`read`).
  - Overflow uses **drop-newest** semantics (writing only up to `capacity - unread`, incrementing atomic `droppedCounter` and `discontinuityCounter`) so the producer never overwrites unread slots or races `readCounter`.
  - Sample-rate changes and `reset()` advance a monotonic atomic `discardFloor` index via compare-and-swap; `availableCount` drops immediately to `0` and the consumer adopts `discardFloor` on its next read.
- **Audio Hub & Stereo Waveform Store (`MyeKraken/Audio/RealtimeAudioHub.swift`):**
  - Implements `RealtimeSampleSink` and `AudioDiscontinuitySink`.
  - Downmixes incoming stereo (or duplicates mono) into preallocated `analysisScratch` chunks (sanitizing non-finite values to `0`) and pushes them into `analysisRing`.
  - Simultaneously assembles exact **320-sample stereo frames** into `StereoWaveformSnapshotStore`—a lock-free double-buffered seqlock backed by `Atomic<UInt64>` word slots with explicit ARM64 acquire/release memory fences (`myekraken_fence_acquire` / `myekraken_fence_release`) that unpacks into a `ShaderWaveformBuffer` during `copy()`.
  - Synchronizes `reset()` with `writeStereo()` using an atomic `resetGeneration` counter and invalidates stale snapshots immediately via an atomic `minValidDiscontinuity` floor so partial assembly state is never mutated across threads and stopping audio never leaves stale loud waveforms frozen on screen.

---

## 3. Spectral, Onset & AGC Analysis Engine

### Executive Summary
A background Accelerate/vDSP worker transforms incoming PCM audio into smoothed broadband levels (`rms`, `peak`), perceptually weighted frequency bands (`bass`, `mid`, `treble`), a 32-band logarithmic spectrum, spectral `flux`, and beat/onset `transient` impulses—with built-in Automatic Gain Control (AGC) so quiet room mics and loud tracks alike drive full visual range.

### Purpose
Convert raw PCM waveforms into stable, musically responsive control signals at ~20–45 ms latency without blocking either audio capture or 60 FPS GPU rendering.

### Technical Overview (`MyeKraken/Analysis/AudioAnalyzer.swift`)
- **Non-Deadlocking Worker Loop:** Uses `Atomic<Bool>` (`isRunningFlag`) and an atomic `loopGeneration` counter to schedule bounded drain steps on a serial `DispatchQueue` (`com.myekraken.audio-analyzer`). Stopping, resetting, or appending test frames never deadlocks behind an infinite blocking loop.
- **Zero-Allocation Hop Processing:** Separates `readBuffer` (ring-buffer destination) from `windowedBuffer` (Hann-windowed FFT input) and preallocates `magnitudes` (`1024`), `bands` (`32`), and `smoothedBands` (`32`). Runs a 2048-point radix-2 `vDSP.FFT` with `1024`-sample hop (50% overlap).
- **Unwindowed Level Tracking & AGC:** Computes time-domain `rms` (`vDSP_rmsqv`) and `peak` (`vDSP_maxmgv`) before Hann windowing. Applies a `-54 dBFS` (`0.002`) noise gate and a fast-attack / slow-release (`2.2 s`) peak envelope (`agcEnvelope`) to derive a smooth `agcGain` (capped at `14×`), keeping silence cleanly at `0.0` while lifting typical `-26` to `-6 dBFS` music/speech into `0.2–1.0`.
- **Perceptual Band Energy & 32-Band Spectrum:** Computes L2 / Parseval band magnitude (`sqrt(sum(m²))`) rather than single-bin maxima across `bass` (`30–250 Hz`), `mid` (`250–4000 Hz`), `treble` (`4000–18000 Hz`), and 32 logarithmic RTA bands (`30 Hz–18 kHz`) with perceptual high-frequency tilt and a `pow(..., 0.65)` display curve.
- **Ratio Onset / Transient Detection:** Measures positive spectral flux above an 8-hop moving baseline (`onsetFlux = max(0, flux - baseline * 1.25)`) and normalizes relative to the moving baseline so percussive hits trigger crisp `transient` spikes at any listening volume.
- **Hop-Duration Smoothing & Snapshot Publishing:** Attack/release smoothing alphas are computed from actual hop duration (`hopSize / sampleRate`). Output frames (`AudioFeatureFrame`) are published to a double-buffered `AudioFeatureSnapshotStore` alongside thread-safe `AudioAnalyzerMetrics` (latency, backlog, drops, discontinuities, sample rate).

---

## 4. Shared Swift/Metal ABI Contract

### Executive Summary
All data structures crossing the CPU-to-GPU boundary are declared once in a shared C header imported directly by Swift, unit tests, and Metal shaders.

### Purpose
Eliminate silent field-offset mismatches and Swift struct-layout undefined behavior when uploading uniforms, stereo waveforms, and persistent simulation state to Metal buffers.

### Technical Overview (`MyeKraken/Rendering/Shaders/ShaderTypes.h`, `module.modulemap`, `RenderUniforms.swift`)
- Exposed to Swift via Clang module `ShaderTypes` (`SWIFT_INCLUDE_PATHS` / `HEADER_SEARCH_PATHS` / `MTL_HEADER_SEARCH_PATHS` in `project.yml`) and included in Metal via `#include "ShaderTypes.h"`.
- Defines three C structs imported cleanly across Swift and Metal (plus inline `__atomic_thread_fence` acquire/release helpers under `#ifndef __METAL_VERSION__`):
  - `ShaderRenderUniforms` (typealiased as `RenderUniforms` in Swift; 8-byte naturally aligned, 128 bytes): frame counters, viewport size, effect/table/palette IDs, `paletteModulation`, `renderFlags` (`SHADER_FLAG_OVERWRITE_SEED`, `SHADER_FLAG_RETRO_GRID`), all visual parameters (`intensity`, `warp`, `rotation`, `diffusion`, `decay`, `symmetry`, `centerX`, `centerY`, `audioInfluence`, `speed`, `simTime`), and audio-influence-scaled features (`rms`, `peak`, `bass`, `mid`, `treble`, `flux`, `transient`).
  - `ShaderWaveformBuffer` (4-byte aligned, 2,560 bytes): contiguous `float left[320]` and `float right[320]` arrays.
  - `ShaderWaveState` (16-byte aligned with explicit `reserved0` padding): persistent state arrays for stateful wave modes (`scanPhase`, `lightningPoints[16]`, `fireFlies[2]` + `fireFlyTrail[16]`, `zippy[2]` + `zippyTrail[16]`, `pyroParticles[32]` + `pyroMeta[32]`, `warpRings[8]` + `warpMeta[8]`).

---

## 5. Metal Rendering Pipeline & Shaders

### Executive Summary
The visual engine evolves a persistent single-channel floating-point intensity field (`.r16Float`) at 60 FPS through up to four alias-free Metal compute passes—applying optional pre-flame UV warping, neighborhood feedback/decay, audio wave seeding with seed-time intensity tables, and centered display folding with 256-stop palette colorization.

### Purpose
Recreate Cthugha's fluid, trailing, feedback-driven visual identity natively on Apple Silicon GPUs with smooth resolution independence, responsive audio reactivity, and tunable animation pacing.

### Technical Overview
- **Renderer Lifecycle (`MyeKraken/Rendering/MetalRenderer.swift`):**
  - Runs as `MTKViewDelegate` with a triple-buffered `inFlight` semaphore (`3`) and three rotating `.storageModeShared` buffer sets (`waveform`, `palette`, `intensityTable`, `waveState`) plus three `.private` `.r16Float` intermediate textures.
  - Executes alias-free Cthugha stage order each frame:
    - With translation: `A → translateKernel → B → feedbackKernel → scratch → waveKernel → B → presentKernel → drawable`
    - Without translation (`TranslationMap.none`): `A → feedbackKernel → scratch → waveKernel → B → presentKernel → drawable`
    - Swaps retained index `A ↔ B` after commit.
  - **Dynamic Retro Simulation Grid:** When `retroGrid` is enabled, `MetalRenderer` dynamically reallocates the three `.private` `.r16Float` simulation textures to `simWidth = 400` and `simHeight` clamped to `180...320` (preserving circular proportions for aspect ratios between `1.25:1` and `2.22:1`, including `16:10` → `400×250`), while `presentKernel` renders to the full Retina drawable using `nearestSampler`.
  - **Waveform AGC:** Before uploading the 320-sample stereo buffer (and feeding `WaveSimulationState`), `autoGainNormalize` tracks a smooth peak envelope with a `-55 dBFS` noise gate and soft `tanh` saturation (up to `14×` boost) so normal music and mic audio sweep cleanly across the canvas.
  - **Continuous Animation Speed:** Multiplies frame `dt` by `VisualParameters.speedMultiplier` (`0.10×–2.00×`) to advance `simulationTime` (virtual 60 Hz frame units) and scaled `dt` for `WaveSimulationState`.
  - Publishes throttled `MetricsSnapshot` updates (~10 Hz) back to `AppModel` and captures the in-flight `DispatchSemaphore` directly in Metal completion handlers to remain safe across view teardown.
- **Persistent Wave Simulation (`MyeKraken/Rendering/WaveSimulationState.swift`):**
  - Pure Swift value-type simulation stepped once per frame with scaled `dt` and `audioInfluence`-weighted audio drives:
    - `scanSweep`: continuous wrapped sweeping axis.
    - `lightning`: 16-vertex differential bolt with stereo sample-delta kicks and smooth `dt`-scaled interpolation.
    - `fireFlies`: two independent wrapped center walkers with 8-node trails driven primarily by instantaneous stereo waveform samples as position steps.
    - `zippy`: two wrapped differential walkers with opposite handedness driven by successive L/R sample differences.
    - `pyro`: 32-particle firework bursts launched on transients/beats with vertical gravity and horizontal side-wall bounce.
    - `warp`: 8 expanding, rotating spoke-modulated rings triggered on beats with radial deceleration.
- **Compute Kernels (`MyeKraken/Rendering/Shaders/Visualizer.metal`):**
  - Uses normalized bilinear sampling (`linearSampler`) in smooth mode or `nearestSampler` with unbiased golden-ratio temporal dithering (`resolveAdvectedUV`) when `SHADER_FLAG_RETRO_GRID` is set so sub-texel retro motion never stalls at low speeds, with virtual `320×200` texel units (`kVirtualGrid`) for resolution-independent motion.
  - `translateKernel`: Anchors `swirl`, `zoomOut`, `zoomIn`, `orbit`, `tunnel`, and `ripple` around `(u.centerX, u.centerY)` with audio-surged (`bass`/`flux`/`transient`) and `u.speed`-scaled warp strength.
  - `feedbackKernel`: Implements `flameUp`, `flameSide` (steered by `rotation`), `water`, `skyline`, `weird` (quantized bitwise-OR/max mix), `rippleShear`, `fade`, `solarFlame` (organic lateral curl, column-varying lift, and uneven ember cooling), `oilShimmer` (upward-rising anisotropic horizontal smear with scanline jitter), and `chromeCell` (crisp nearest-neighbor cellular bevel extrusion with junction speckling and hard black cutoff). Applies exponential speed-compensated decay (`pow(baseDecay, speed)`) and diffusion scaling (`1 - pow(1 - rawDiffusion, speed)`) so slower speeds keep full trail height without over-blurring.
  - `waveKernel`: Renders all 12 wave archetypes (including `filledRibbon`, a solid filled-to-baseline waveform with a hot core centerline) anchored around `(u.centerX, u.centerY)` with `rotation`, `symmetry`, dynamic audio-scaled stroke thickness, and `audioInfluence`-scaled waveform displacement. Applies the canonical 256-entry intensity table (`IntensityTableLibrary.swift`) **at seed time** so unseeded background pixels stay `0.0` (pure black). Supports both additive (`max(retained, seed * gain)`) and **Classic Overwrite** (`mix(retained, tableMapped * gain, coverage)`) compositing so waves paired with tables like `inverse` can carve dark contrasting spikes directly through bright embers.
  - `presentKernel`: Applies all 9 centered `DisplayTransform` UV folds around `(0.5, 0.5)`—with `kaleidoscope`, `kaleidoscope90`, and `verticalSplitOut` mirroring the upper active flame half (`0.5 - abs(d.y)`) so upward flames radiate symmetrically both up and down—maps intensity `0..1` to the 256-stop RGBA palette, and optionally shifts non-zero indices `1...255` when `paletteModulation` is active while always preserving index `0` as pure black.

---

## 6. Curated Effect Registries, Palettes & Presets

### Executive Summary
Effects are organized into six compact, non-redundant registries with deterministic IDs, pure-black-anchored palettes (spanning smooth gradients, backlit fire, sculpted chrome bevels, and multi-cycle iridescent ramps), eleven curated built-in presets, and versioned JSON persistence that automatically migrates legacy v1 and v2 presets to schema v3.

### Purpose
Ensure every user-facing choice creates an unmistakable visual change, preserve user presets across upgrades, and prevent accidental deletion of built-in presets.

### Technical Overview (`MyeKraken/Presets/VisualPreset.swift`, `PresetStore.swift`, `PresetRandomizer.swift`, `IntensityTableLibrary.swift`)
- **Curated Registries (Zero Stubs):**
  - **`WaveEffect` (12):** `waveform`, `dots`, `spikes`, `lissajous`, `scanSweep`, `lightning`, `fireFlies`, `zippy`, `spiral`, `pyro`, `warp`, `filledRibbon`
  - **`FeedbackEffect` (10):** `flameUp`, `flameSide`, `water`, `skyline`, `weird`, `rippleShear`, `fade`, `solarFlame`, `oilShimmer`, `chromeCell`
  - **`TranslationMap` (7):** `none` (`0`, bypass), `swirl`, `zoomOut`, `zoomIn`, `orbit`, `tunnel`, `ripple`
  - **`DisplayTransform` (9):** `upwards`, `downwards`, `horizontalSplitOut`, `horizontalSplitIn`, `kaleidoscope`, `rotate90Mirror`, `rotate90MirrorReversed`, `kaleidoscope90`, `verticalSplitOut`
  - **`ColorTable` (6):** `identity`, `inverse`, `centerPeak`, `centerValley`, `threshold`, `harmonicPulse`
  - **`Palette` (12):** `fire`, `ice`, `electric`, `psychedelic`, `ember`, `ocean`, `neon`, `monochrome`, `blueFire`, `solar`, `metallic`, `oilSlick`
- **Palettes (`PaletteLibrary`):** Every palette guarantees exact pure black `(0, 0, 0, 1)` at index `0`. Smooth palettes use continuous ramps (with corrected HSV sextant math for `electric` and `psychedelic`), while classic Cthugha-inspired palettes add backlit cyan-core fire (`blueFire`), smoky-tail thermal plasma (`solar`), beveled silver with iridescent accent bands (`metallic`), and multi-cycle rainbow stratification (`oilSlick`).
- **Schema v3 & Persistence (`PresetStore`):**
  - `VisualPreset.init(from:)` migrates legacy v1 and v2 raw values cleanly into v3 enums and defaults newer fields (`centerX = 0.5`, `centerY = 0.5`, `audioInfluence = 1.0`, `speed = 0.5`, `translationMap = .none`, `paletteModulation = false`, `overwriteSeeding = false`, `retroGrid = false`) when loading older JSON.
  - Eleven built-in presets (`Classic Fire`, `Orbital Vortex`, `Lissajous Kaleidoscope`, `Pyro Burst`, `Warp Tunnel`, `Zippy Plasma`, `Skyline Lightning`, plus classic-style `Blue Fire`, `Metallic Lightning`, `Solar Flare`, and `Oil Shimmer`) use fixed deterministic UUIDs protected from deletion; user presets persist atomically to `~/Library/Application Support/MyeKraken/presets.json`.
- **Deterministic Randomization (`PresetRandomizer`):** Uses `SplitMix64` to mutate unlocked effect and parameter fields deterministically while respecting `VisualPreset.lockedFields`.

---

## 7. Auto-Selection & Performance Control

### Executive Summary
MyeKraken implements Cthugha's signature performance workflow—supporting automatic beat- and silence-aware preset cycling, global lock/unlock transitions, per-field locking, and single-key live switching directly on the visualizer canvas.

### Purpose
Let the visualizer evolve hands-free during long playback sessions or be "played" live like an instrument from the keyboard.

### Technical Overview (`MyeKraken/Control/AutomaticSelectionController.swift`, `MyeKrakenApp.swift`, `MetalVisualizerView.swift`)
- **Automatic Cycling (`AutomaticSelectionController`):** Driven from render frame ticks when `Auto-Cycle` is enabled and unlocked. Schedules run lengths of `200 + (seed % 750)` frames and shortens the active run after debounced beat transients (`>= 0.65`) or sustained silence (`180` quiet frames).
- **Lock Behavior:** Toggling Lock on freezes automatic transitions while still allowing explicit keyboard/UI changes; unlocking immediately triggers a fresh randomized mutation (`PresetRandomizer.mutate`), matching Cthugha's `L` behavior.
- **Focused Canvas Key Handling (`VisualizerMTKView`):** An `MTKView` subclass that accepts first responder on click/window mount, passes through modifier chords (`⌘`, `⌥`, `⌃`), and dispatches single-key Cthugha shortcuts (`w`, `f`, `!`, `p`, `t`, `d`, `s`, `L`, `Space`) without interfering with text fields in the inspector.

---

## 8. Native macOS UI, Floating Diagnostics HUD & Permissions

### Executive Summary
The interface pairs an edge-to-edge Metal canvas with a collapsible scrollable inspector, a persistent top-left floating Diagnostics HUD (with a live 32-band RTA spectrum), explicit Screen & System Audio permission flows, and full-screen support.

### Purpose
Keep controls unobtrusive during playback while surfacing full audio and GPU telemetry whenever debugging capture, levels, or performance.

### Technical Overview (`MyeKraken/App/MyeKrakenApp.swift`, `ContentView.swift`, `Config/Info.plist`, `Config/MyeKraken.entitlements`)
- **App State (`AppModel`):** `@MainActor @Observable` coordinator wiring `AudioCoordinator`, `RealtimeAudioHub`, `AudioAnalyzer`, `PresetStore`, `AutomaticSelectionController`, ~15 Hz (`66 ms`) analyzer feature/metrics polling while running, and ~10 Hz (`0.1 s`) renderer metrics pushed from `MetalRenderer`.
- **Inspector & Parameters (`InspectorView`):**
  - Grouped audio source picker (Input Devices, System Audio, Applications, Audio Files), Start/Stop/Refresh/Choose Audio File controls, and **Enable System Audio…** / **Settings** buttons when Screen & System Audio permission isn't granted.
  - Preset selector, Save/Duplicate/Delete, Lock/Auto-Cycle/Randomize, per-field lockable pickers/sliders for the 13 randomized fields, non-randomized **Classic Overwrite** and **Classic 320×200 Grid** toggles, and sliders for **Animation Speed** (`0.10×–2.00×`), **Audio Influence** (`0%–100%`), `Intensity`, `Warp`, `Rotation`, `Diffusion`, `Decay`, `Symmetry`, plus **Attractor Center X / Y** (`-0.50` to `+0.50`) with one-click **Reset**.
- **Floating Diagnostics HUD (`DiagnosticsOverlayView`):** Top-left `.ultraThinMaterial` overlay toggleable via the bottom-left bar or `⌥⌘D` (stays visible even when controls are hidden). Displays active source, FPS, audio sequence, RMS/Peak, live 32-band `BandSpectrumMiniView`, `B / M / T / F / Beat` feature levels, analyzer latency/sample rate/drops/discontinuities/backlog, canvas resolution, frame count, and GPU errors.
- **Permissions & Entitlements:**
  - `Config/Info.plist` declares `NSMicrophoneUsageDescription`, `NSAudioCaptureUsageDescription`, and `NSScreenCaptureUsageDescription`.
  - `Config/MyeKraken.entitlements` (maintained via `project.yml`) enables `com.apple.security.device.audio-input = true` for `Release` Hardened Runtime (`ENABLE_HARDENED_RUNTIME: YES`) microphone access.
  - Returns-to-foreground (`NSApplication.didBecomeActiveNotification`, mounted on root `ContentView`) automatically refresh available audio sources even when the inspector is hidden.

---

## 9. Build System, Packaging & Automated Verification

### Executive Summary
Project generation is declarative via XcodeGen (`project.yml`), local builds use ad-hoc signing with a stable designated requirement for macOS TCC compatibility, and a 34-test suite validates concurrency safety, audio analysis, preset migration, and exhaustive pairwise GPU output across every curated effect.

### Purpose
Keep builds reproducible without hand-editing `.pbxproj` files and verify both engine safety and visual distinctness automatically on every change.

### Technical Overview (`project.yml`, `Makefile`, `Scripts/archive.sh`, `MyeKrakenTests/`)
- **Project Generation & Signing:** `project.yml` generates `MyeKraken.xcodeproj` with Swift 6 (`SWIFT_STRICT_CONCURRENCY: complete`) and macOS 15.0 deployment target. `Makefile` builds with `CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-"` and an explicit designated requirement (`designated => identifier "com.myekraken.MyeKraken"`) so macOS TCC matches rebuilds cleanly; `Scripts/archive.sh` handles signed Developer ID archive, export, notarization, and stapling.
- **Automated Test Suite (`34` XCTest cases across 3 files):**
  - `MyeKrakenTests/CoreTests.swift`: Validates built-in presets, deterministic IDs, and curated registry counts/unique `shaderID` ranges (`RegistryMatrixTests`).
  - `MyeKrakenTests/FocusedTests.swift`: Covers `AudioRingBuffer` wraparound/drop-newest and multi-threaded concurrent overflow/reset stress; `AudioCoordinator` source-loss and stale-start race protection; `AudioAnalyzer` stop/no-deadlock, silence decay, sine band isolation, impulse finiteness, and `-20 dBFS` AGC + 32-band spectrum height; `FileAudioSource` non-hanging WAV playback; `RealtimeAudioHub` stereo assembly and atomic reset; `PresetStore` CRUD and built-in protection; v1/v2 → v3 preset migration; and `ShaderTypes` layout alignment.
  - `MyeKrakenTests/MetalAcceptanceTests.swift`: Executes live offscreen Metal compute passes verifying **intra-stage pairwise distinctness** within each curated enum (all 10 feedbacks, 12 waves, 7 translation maps plus `.none` identity, 9 centered/symmetric display transforms, 6 seed-time color tables confirming pure-black unseeded backgrounds, and 12 palettes confirming black index `0`, smooth ramps on monotonic palettes, and `paletteModulation` preserving black), plus classic overwrite carving, retro-grid nearest upscaling vs. bilinear blending, sub-texel retro advection, `MetalRenderer.simulationDimensions`, attractor center offset, audio influence, animation speed scaling, and 120-frame finite stability.
