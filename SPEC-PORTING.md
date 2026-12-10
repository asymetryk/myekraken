# MyeKraken Cross-Platform Porting & Rust/`wgpu` Specification (`SPEC-PORTING.md`)

> **Audience:** Every section opens with a plain-English **Executive Summary** for product owners and less technical readers, followed by exact architectural contracts, crate selections, C FFI headers, OS API mappings, and verification checklists so an engineer or AI coding agent can build MyeKraken in Rust + `wgpu` for Windows, Linux, and macOS.

---

## Overall Executive Summary

MyeKraken's visual identity — its 4-pass heat-map GPU shaders, audio gain control, beat detection, wave physics, palettes, and presets — is completely independent of macOS. Only two small edges depend on the operating system: **capturing system/app audio** and **drawing the settings window**.

By placing the entire audio-analysis and GPU rendering engine into a shared **Rust + `wgpu`** core crate:
- One set of WGSL shaders runs natively on **Direct3D 12** (Windows), **Vulkan** (Linux), and **Metal** (macOS).
- You can choose between **one unified Rust app everywhere** (using `egui` for the inspector and HUD — lowest maintenance) or a **hybrid shell** where Windows & Linux use `egui` while macOS keeps its native SwiftUI settings window wired to the exact same Rust engine — avoiding the pain of ever duplicating shaders, palettes, or DSP math across two codebases.

---

## 1. Architecture & Maintenance Tradeoffs

### Executive Summary
Maintaining two completely separate visualizers (Swift on macOS, Rust on Windows) quickly creates drift — every new palette, wave mode, or audio tweak has to be written and debugged twice. A modular Rust workspace avoids that trap while letting you decide how much native macOS UI polish you want to preserve.

### Three Viable Deployment Topologies

| Option | Shared Code | macOS UI | Maintenance Effort | Best When… |
| --- | --- | --- | --- | --- |
| **A. Unified Rust + `wgpu` + `egui`** | ~90% (only OS loopback adapters differ) | `egui` dark translucent HUD | **Lowest** (one build, one UI) | You want Windows, Linux, and macOS from a single repo with zero UI duplication. |
| **B. Shared Rust Core + Native SwiftUI Shell on macOS** | ~85% (all DSP, `wgpu`/WGSL shaders, palettes, presets, tests) | **Native SwiftUI** (`.regularMaterial` / `.ultraThinMaterial`) | **Low–Medium** (one engine, thin FFI bridge) | You want to keep the native macOS look-and-feel without duplicating any audio/shader/preset code. |
| **C. Independent Swift macOS + Rust Windows** | Specs only (`SPEC-*.md`) | Native SwiftUI (existing v0.1.x) | **Highest** (features implemented twice) | You treat the macOS Swift app as stable/frozen and build a fresh Windows-first Rust app. |

### Recommended Cargo Workspace Layout
```text
myekraken-rs/
├── crates/
│   ├── myekraken-core/        # Pure Rust: AudioRingBuffer, Seqlock, AudioAnalyzer (realfft),
│   │                          # WaveSimulationState, VisualPreset/Palettes/Tables, Randomizer, AutoCycle
│   ├── myekraken-render/      # wgpu + WGSL 4-pass compute renderer (translate/feedback/wave/present),
│   │                          # waveform AGC, retro grid, headless GPU acceptance test harness
│   ├── myekraken-audio/       # Cross-platform AudioSource trait + cpal (mic/line) + symphonia (files)
│   │                          # + OS loopback modules (win_wasapi, linux_pipewire, macos_screencap)
│   ├── myekraken-app/         # Desktop executable (winit + egui-wgpu) for Windows, Linux, (and macOS)
│   └── myekraken-ffi/         # (Optional for Option B) C-ABI staticlib exposing core+render to SwiftUI
└── swift/
    └── MacScreenCapBridge/    # Thin Swift staticlib bridging ScreenCaptureKit -> C ABI for macOS
```

### Recommended Rust Crate Stack
| Layer | Crate(s) | Purpose |
| --- | --- | --- |
| GPU Compute & Presentation | `wgpu`, `bytemuck` | Native D3D12 / Vulkan / Metal compute shaders + compile-time safe uniform/storage byte layout |
| Windowing & UI | `winit`, `egui`, `egui-winit`, `egui-wgpu` | Full-window visualizer canvas + translucent inspector + floating Diagnostics HUD + 32-band RTA |
| Native Menus (optional) | `muda` | Native macOS / Windows menu bar shortcuts (`⌥⌘I` / `Ctrl+Alt+I`, etc.) |
| DSP / FFT | `realfft` (or `rustfft`) | Zero-allocation 2048-pt real-to-complex FFT (remember `2.0 / 2048.0` scale factor per `SPEC-DSP.md`) |
| Mic & File Audio | `cpal`, `symphonia` | Cross-platform input devices and looping MP3/WAV/FLAC/AAC/OGG file decode |
| Windows Loopback | `windows` (Win32 WASAPI) | System loopback + Windows 10 (20348+)/11 per-application Process Loopback |
| Linux Loopback | `pipewire` (or `libpulse-binding`) | System output monitor and per-application PipeWire capture streams |
| Persistence & Paths | `serde`, `serde_json`, `uuid`, `directories` | Schema v3 preset JSON + atomic temp-file-rename persistence (`tempfile::NamedTempFile::persist`) |

---

## 2. Cross-Platform Audio Source Mapping

### Executive Summary
MyeKraken lets the user choose from four kinds of audio: **Input Devices** (microphones/interfaces), **System Audio** (everything playing on the computer), **Individual Applications** (e.g., just Spotify or a browser), and **Local Audio Files**. Every operating system exposes these differently, so all backends sit behind one unified async `AudioSource` trait and push Float32 stereo frames into `RealtimeAudioHub`.

### Platform API Table
| Source Class | macOS (Reference) | Windows 10/11 | Linux |
| --- | --- | --- | --- |
| **Input Devices** | Core Audio (`AVAudioEngine` bound to `AudioDeviceID`) | WASAPI Capture (`cpal` or `IAudioCaptureClient`) | PipeWire / ALSA (`cpal`) |
| **System Audio** | ScreenCaptureKit (`SCStream`, `excludesCurrentProcessAudio = true`) | WASAPI Loopback (`AUDCLNT_STREAMFLAGS_LOOPBACK` on default render endpoint) | PipeWire / PulseAudio default sink `.monitor` stream |
| **Single Application** | ScreenCaptureKit (`SCContentFilter(desktopIndependentWindow:)` / app filter) | **Process Loopback** (`ActivateAudioInterfaceAsync` with `VIRTUAL_AUDIO_DEVICE_PROCESS_LOOPBACK` + `AUDIOCLIENT_PROCESS_LOOPBACK_PARAMS` targeting `dwProcessId`, Windows 10 build 20348+ / Windows 11) | PipeWire target node / stream linking by application PID/binary name |
| **Local Audio Files** | `AVAudioFile` + `AVAudioPlayerNode` (`scheduleSegment` `.dataPlayedBack`) | `symphonia` decode + `cpal` output stream (tapping decoded PCM directly into `RealtimeAudioHub` before/alongside playback) | Same `symphonia` + `cpal` backend |
| **Permissions** | Microphone prompt + Screen & System Audio Recording TCC grant | Microphone privacy setting only (WASAPI Loopback needs **no** screen-recording permission) | Standard user PipeWire session (no special permission prompt) |

> **Important Lifecycle Invariant (All Platforms):** Follow `AudioCoordinator`'s monotonic `generation` token pattern — re-checking `token == generation` after every async stop/start boundary, resetting both `AudioRingBuffer` and `StereoWaveformSnapshotStore` (via CAS-max `minValidDiscontinuity`) on source change and Stop, and draining any audio callback queue before freeing capture resources.

---

## 3. macOS ScreenCaptureKit Swift-to-Rust FFI Bridge Specification

### Executive Summary
Apple's **ScreenCaptureKit** (the only modern, sanctioned way to capture macOS System Audio and individual app audio without installing virtual audio drivers like BlackHole) is a Swift/Objective-C framework with no official Rust API. Rather than fighting brittle auto-generated Objective-C bindings, the cleanest and most reliable design is a **tiny (~180-line) Swift static library** exposing a flat C API that Rust links directly via `build.rs`. Swift handles Apple's async ScreenCaptureKit APIs and permission checks natively, then hands raw Float32 PCM pointers straight into Rust's lock-free `RealtimeAudioHub`.

### 3.1 C ABI Header (`myekraken_screencap_ffi.h`)
```c
#ifndef MYEKRAKEN_SCREENCAP_FFI_H
#define MYEKRAKEN_SCREENCAP_FFI_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct MkScStream MkScStream;

typedef enum {
    MK_SC_KIND_DISPLAY = 1,
    MK_SC_KIND_APPLICATION = 2
} MkScSourceKind;

typedef struct {
    MkScSourceKind kind;
    uint32_t display_id;     /* valid when kind == MK_SC_KIND_DISPLAY */
    int32_t process_id;      /* valid when kind == MK_SC_KIND_APPLICATION */
    const char *id_utf8;     /* stable identifier (display ID string or bundle ID) */
    const char *name_utf8;   /* user-facing display/application name */
} MkScSourceInfo;

typedef struct {
    const MkScSourceInfo *items;
    uint32_t count;
} MkScSourceList;

/* Status / error codes for synchronous calls and async stream failure events */
typedef enum {
    MK_SC_OK = 0,
    MK_SC_ERR_PERMISSION_DENIED = 1,
    MK_SC_ERR_SOURCE_UNAVAILABLE = 2,
    MK_SC_ERR_UNSUPPORTED_FORMAT = 3,
    MK_SC_ERR_STREAM_FAILED = 4,
    MK_SC_ERR_INVALID_ARG = 5
} MkScStatus;

/*
 * Hot-path PCM callback invoked on a dedicated serial DispatchQueue.
 * - left: non-null pointer to `frame_count` Float32 samples (planar)
 * - right: nullable pointer to `frame_count` Float32 samples (NULL => mono)
 * - Guaranteed frame_count <= 8192 per call (larger CMSampleBuffers are chunked).
 * - Pointers are valid ONLY for the duration of this callback.
 */
typedef void (*MkScAudioCallback)(
    void *user_data,
    const float *left,
    const float *right,
    uint32_t frame_count,
    double sample_rate,
    uint64_t host_time
);

/*
 * Async error/stop notification callback (called at most once per stream).
 * `message_utf8` is valid ONLY for the duration of this callback.
 */
typedef void (*MkScEventCallback)(
    void *user_data,
    MkScStatus status,
    const char *message_utf8
);

/* Permission helpers (non-blocking preflight + explicit macOS TCC registration request) */
bool mk_sc_has_permission(void);
bool mk_sc_request_permission(void);

/*
 * Enumerate available displays and running applications via SCShareableContent.
 * Blocks on a semaphore/continuation internally (call from a background thread, NOT UI/audio thread).
 * Caller MUST free `out_list` with `mk_sc_free_source_list`.
 */
MkScStatus mk_sc_list_sources(MkScSourceList *out_list);
void mk_sc_free_source_list(MkScSourceList list);

/*
 * Start capturing system audio for `display_id` (0 = primary display) or app audio for `bundle_id_utf8`.
 * On success, writes a non-null opaque handle to `*out_stream` and returns MK_SC_OK.
 * On error, writes NULL to `*out_stream`, optionally copies an error string into `err_buf`, and returns != MK_SC_OK.
 */
MkScStatus mk_sc_start_system(
    uint32_t display_id,
    MkScAudioCallback on_audio,
    MkScEventCallback on_event,
    void *user_data,
    MkScStream **out_stream,
    char *err_buf,
    uint32_t err_buf_len
);

MkScStatus mk_sc_start_application(
    const char *bundle_id_utf8,
    MkScAudioCallback on_audio,
    MkScEventCallback on_event,
    void *user_data,
    MkScStream **out_stream,
    char *err_buf,
    uint32_t err_buf_len
);

/*
 * Stops capture, drains the serial sample DispatchQueue, and destroys the handle.
 * CRITICAL GUARANTEE: After `mk_sc_stop` returns, neither `on_audio` nor `on_event`
 * will EVER be invoked again with `user_data`, making it safe for Rust to drop `Arc<Context>`.
 */
void mk_sc_stop(MkScStream *stream);

#ifdef __cplusplus
}
#endif

#endif
```

### 3.2 Swift Bridge Implementation Requirements (`MacScreenCapBridge.swift`)
1. **Exporting C symbols:** Annotate every public C entry point with `@_cdecl("mk_sc_...")` and compile as a static library (`swiftc -emit-library -static` or SwiftPM `.static` library product linked from Cargo's `build.rs`).
2. **Opaque handle management:** Wrap the Swift bridge class instance via `Unmanaged.passRetained(box).toOpaque()` on start and release via `Unmanaged<BridgeBox>.fromOpaque(ptr).takeRetainedValue()` inside `mk_sc_stop`.
3. **SCStream configuration (matching `ScreenCaptureAudioSource.swift`):**
   - `config.capturesAudio = true`
   - `config.excludesCurrentProcessAudio = true`
   - `config.channelCount = 2`
   - `config.width = 2; config.height = 2; config.minimumFrameInterval = CMTime(value: 1, timescale: 2)` (minimal video overhead; ignore non-`.audio` buffers)
   - Dedicated serial queue: `DispatchQueue(label: "com.myekraken.screencap.audio", qos: .userInteractive)`
4. **Zero-allocation sample extraction:**
   - Preallocate `audioListStorage` (`16_384` bytes), `interleavedLeft[8192]`, and `interleavedRight[8192]` inside `BridgeBox`.
   - Validate `mFormatID == kAudioFormatLinearPCM`, `kAudioFormatFlagIsFloat`, `mBitsPerChannel == 32`.
   - Bounds-check `mDataByteSize` on both interleaved and non-interleaved `AudioBufferList` paths; chunk callbacks larger than `8192` frames instead of dropping samples.
   - Invoke `on_audio(user_data, leftPtr, rightPtr, chunkFrames, sampleRate, hostTime)` directly with zero heap allocations.
5. **Drain-before-return teardown (`mk_sc_stop`):**
   - Atomically set `isActive = false` (`Atomic<Bool>`).
   - Call `stopCapture()` synchronously/blocking on a background helper.
   - Call `sampleQueue.sync {}` so any in-flight `didOutputSampleBuffer` finishes completely before `mk_sc_stop` returns to Rust.
   - Call `Unmanaged.takeRetainedValue()` to release Swift memory cleanly.
6. **Rust Side Ownership Safety:**
   - Allocate `let ctx = Box::into_raw(Box::new(CallbackCtx { hub, event_tx }));`.
   - Inside `extern "C" fn on_audio(...)`, wrap the body in `std::panic::catch_unwind` (never unwind across C FFI!).
   - Inside `Drop` / `stop()`, call `mk_sc_stop(handle)` **first**, and **only after it returns** reclaim `unsafe { drop(Box::from_raw(ctx)); }`.
7. **Cargo `build.rs` & macOS Bundle Requirements:**
   - On `target_os = "macos"`, `build.rs` compiles `MacScreenCapBridge` (via `swift build -c release` or `swiftc`) and emits:
     - `cargo:rustc-link-lib=static=MacScreenCapBridge`
     - `cargo:rustc-link-lib=framework=ScreenCaptureKit`
     - `cargo:rustc-link-lib=framework=CoreGraphics`
     - `cargo:rustc-link-lib=framework=CoreMedia`
     - `cargo:rustc-link-lib=framework=CoreAudio`
     - `cargo:rustc-link-lib=framework=Foundation`
   - Because Cargo scopes `cargo:rustc-link-arg` to the crate whose `build.rs` emits it, the macOS **binary crate** (`crates/myekraken-app/build.rs`) MUST also emit `cargo:rustc-link-arg=-Wl,-rpath,/usr/lib/swift` so `@rpath/libswift_Concurrency.dylib` resolves at launch.
   - Packaged `.app` MUST include `Config/Info.plist` (`NSMicrophoneUsageDescription`, `NSAudioCaptureUsageDescription`, `NSScreenCaptureUsageDescription`), `com.apple.security.device.audio-input = true` entitlement, and code signing with a stable designated requirement (`designated => identifier "com.myekraken.MyeKraken"`) so macOS TCC permissions persist across rebuilds.

---

## 4. UI, Shortcuts, Persistence & Packaging Conventions

### Executive Summary
Users switching between macOS, Windows, and Linux should find every slider, toggle, preset, and single-key canvas shortcut in the exact same place — with only standard OS modifier conventions (`⌘`/`⌥` on macOS vs. `Ctrl`/`Alt` on Windows/Linux) and native storage folders adapted per platform.

### Platform Mapping
| Concern | macOS | Windows | Linux |
| --- | --- | --- | --- |
| **Presets & Bookmarks Dir** | `~/Library/Application Support/MyeKraken/` | `%APPDATA%\MyeKraken\` | `$XDG_CONFIG_HOME/myekraken/` (`~/.config/myekraken/`) |
| **Atomic Persistence** | `Data.write(to:options:.atomic)` | Write temp file in same dir + `ReplaceFileW` / `tempfile::NamedTempFile::persist` | Write temp file in same dir + atomic `rename(2)` |
| **Toggle Inspector** | `⌥⌘I` | `Ctrl+Alt+I` | `Ctrl+Alt+I` |
| **Toggle Diagnostics HUD** | `⌥⌘D` | `Ctrl+Alt+D` | `Ctrl+Alt+D` |
| **Full Screen** | `⌘F` | `F11` or `Alt+Enter` | `F11` or `Alt+Enter` |
| **Randomize Preset** | `⌘R` | `Ctrl+R` | `Ctrl+R` |
| **Live Canvas Keys (All OSes)** | `w` wave · `f` feedback · `!` translate · `p` palette · `t` table · `d` display · `s` palette cycle · `L` lock/unlock · `Space` randomize | Identical | Identical |
| **App Icon** | `AppIcon.icns` + `Assets.car` (HIG squircle) | Multi-size `.ico` (`16, 24, 32, 48, 64, 128, 256` px) embedded via `winres` | `256×256` & `512×512` PNG + `.desktop` entry |
| **High-Refresh Displays** | 60–120 Hz ProMotion (`dt`-scaled) | 60–240 Hz (`PresentMode::AutoVsync` + `dt`-scaled shader `speed`) | 60–240 Hz (`dt`-scaled) |

---

## 5. Cross-Platform Verification Matrix (34-Test Parity)

### Executive Summary
Before declaring any port complete, run an automated test suite matching all **34** verified tests from the macOS reference implementation. On Windows and Linux CI runners without a physical GPU, `wgpu` runs the exact same GPU compute acceptance tests headlessly on **WARP** (Windows Direct3D 12 software adapter) or **Lavapipe** (Linux Vulkan software adapter).

### Required Test Suites
1. **Registry & Preset Integrity (`CoreTests` + `PresetTests`):**
   - Exact curated counts and IDs: `12` waves (`1..12`), `10` feedbacks (`1..10`), `7` translations (`0..6`, `.none == 0`), `9` displays (`1..9`), `6` tables (`1..6`), `12` palettes (`1..12`), `11` built-in presets with fixed deterministic UUIDs protected from deletion.
   - Schema v3 JSON round-trip, v1/v2 legacy migration (including v1 `"kaleidoscope" → .kaleidoscope90`), future schema rejection, atomic persistence CRUD, and deterministic `SplitMix64` randomization honoring `lockedFields`.
2. **Lock-Free Transport & Concurrency (`AudioRingBufferTests` + `RealtimeAudioHubTests` + `AudioCoordinatorTests`):**
   - SPSC ring wraparound, drop-newest overflow, sample-rate discontinuity counters, and multi-threaded concurrent overflow + reset stress (0 non-finite outputs).
   - Stereo preservation, mono duplication, oversized callback multi-block publish (`700` frames → 2 blocks + `60` remainder), non-finite clamp, atomic reset discarding partial blocks AND invalidating previously published loud waveforms (`sequence == 0`).
   - Coordinator generation guards against stale delayed `start()`, source disconnect, and rapid `stop()`/`resume()` races.
3. **DSP & Audio File Playback (`AudioAnalyzerTests` + `FileAudioSourceTests`):**
   - Silence decays `< 0.05` over 3 s; pure sine isolation for `100 Hz` (`bass`), `1 kHz` (`mid`), `10 kHz` (`treble`) at both `44.1 kHz` and `48 kHz`; impulse onset (`flux > 0`, `transient > 0`); clipping stays finite in `[0, 1]`.
   - Realistic `-20 dBFS` multi-band music drives `rms > 0.30`, `bass/mid/treble > 0.25`, and 32-band max bar `> 0.50` via AGC.
   - Rapid `stop()` + `start()` does not stall analyzer; file playback starts non-blocking, delivers `> 0` PCM samples with zero decoder errors, and stops cleanly.
4. **Headless GPU Compute Acceptance (`MetalAcceptanceTests` → `wgpu`):**
   - Intra-stage pairwise distinctness (`MAD` thresholds) and finiteness across all `10` feedbacks, `12` waves, `7` translations (plus `.none` identity `< 0.002`), `9` displays (plus horizontal & vertical mirror symmetry `< 0.01`), `6` color tables (confirming pure-black unseeded background), and `12` palettes (confirming index `0` pure black, smooth `< 0.08` step on monotonic palettes, and black-preserving `paletteModulation`).
   - Classic Overwrite (`spikes` + `inverse` carves `< 0.70` into `0.95` field), Retro Grid nearest-neighbor upscaling (`16×16 → 64×64` differs from linear `MAD > 0.01`), sub-texel retro advection (`oilShimmer` at quiet `speed = 0.42` rises cleanly with zero stall), `simulationDimensions(2560×1600, retro: true) == (400, 250)`, `centerX/Y` shift, `audioInfluence` attenuation, `speed` scaling, and 120-frame continuous finite stability.
