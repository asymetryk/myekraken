# MyEkraken Conceptualization

## Executive summary

Build a Cthugha-inspired visualizer as a native **macOS** application using **Swift/SwiftUI, Core Audio, Accelerate, and Metal**.

Core pipeline:

```mermaid
flowchart LR
    A[Selected audio source] --> B[Core Audio capture]
    B --> C[Lock-free sample buffer]
    C --> D[Accelerate FFT and analysis]
    D --> E[Smoothed audio features]
    E --> F[Effect parameter mapping]
    F --> G[Metal feedback renderer]
    G --> H[macOS window or full screen]
```

### Product goal

Reproduce Cthugha’s experience rather than mechanically port DOS code:

- Immediate audio-reactive visuals
- Fire, plasma, trails, mirroring, warping, and feedback
- Switchable waves, palettes, color tables, and display transforms
- Locked presets and controlled randomization
- Full-screen operation at display refresh rate
- User-selectable audio input and output sources

### Native technology stack

| Area | Recommended API |
|---|---|
| Application UI | SwiftUI with AppKit where lower-level control is needed |
| Microphone and line input | Core Audio / `AVAudioEngine` |
| Audio-device discovery | Core Audio Hardware API |
| System or application output capture | ScreenCaptureKit audio capture |
| Audio analysis | Accelerate/vDSP |
| Rendering | Metal and Metal Shading Language |
| Display timing | `MTKView` |
| Settings and presets | Codable property-list or JSON models |

### Audio sources

Support three source classes:

1. **Physical inputs**  
   Microphone, line input, USB interfaces, and aggregate Core Audio devices.

2. **System or application output**  
   Capture through ScreenCaptureKit, subject to macOS Screen & System Audio Recording permission. Let the user select entire system audio or, where supported, one application.

3. **Audio files or internal playback**  
   Optional source useful for deterministic playback, development, and preset authoring.

“Output capture” needs careful product wording. Core Audio does not universally expose arbitrary hardware output as a readable input stream. ScreenCaptureKit is the current native route for system/application audio; virtual loopback devices can remain an optional advanced route, not a required dependency.

### Analysis engine

Process captured PCM independently from rendering:

- Convert to a stable internal format, likely mono `Float32`
- Apply windowing and FFT through vDSP
- Derive logarithmic frequency bands
- Track broadband energy, bass/mid/treble energy, spectral flux, and transients
- Apply attack/release smoothing and automatic gain normalization
- Publish a compact feature frame to the renderer without blocking or allocating in the audio callback

Frequency analysis should enhance Cthugha’s behavior, not dominate it. The original aesthetic came largely from audio-seeded image processing. Preserve that character by combining spectral bands with waveform amplitude, impulses, and evolving feedback state.

### Visual engine

Use ping-pong Metal textures:

1. Read the previous frame.
2. Warp, translate, rotate, mirror, or diffuse it.
3. Inject audio-driven waves, sparks, flames, or geometric seeds.
4. Map intensity through the selected color table and palette.
5. Write the next frame.
6. Present it and swap textures.

This architecture efficiently recreates persistent trails and fluid feedback while keeping CPU audio work separate from GPU image processing.

Effects should be composable modules rather than monolithic presets:

- **Seed/wave generator**
- **Feedback or flame transform**
- **Display transform**
- **Color table**
- **Palette**
- **Audio-to-parameter mapping**

That mirrors Cthugha’s interchangeable controls and allows new effects without changing capture or analysis code.

### Runtime constraints

- Audio callback: no locks, heap allocation, UI work, or GPU calls
- Renderer: normally 60–120 FPS, independent of audio callback cadence
- Analysis: fixed windows with overlap; latency target roughly 20–50 ms
- Source changes: cleanly rebuild capture graph without restarting the application
- Silence and overload: stable visuals, gradual decay, no divide-by-zero or violent gain pumping
- Device loss and sample-rate changes: handled as normal runtime events

### macOS integration

First launch should explain and request only the permissions needed by the selected source:

- Microphone permission for physical input
- Screen & System Audio Recording permission for output capture

The app should provide:

- Audio-source picker
- Live input-level and capture-status indicators
- Preset browser
- Lock/random mode
- Randomization interval
- Palette cycling
- Full-screen and multi-display selection
- Optional diagnostics showing FFT bands, latency, FPS, and dropped buffers

### Delivery sequence

1. **Technical prototype:** one input source, FFT bands, and one Metal feedback effect.
2. **Capture foundation:** device selection plus ScreenCaptureKit output capture.
3. **Cthugha effect model:** modular wave, flame, display, color-table, and palette stages.
4. **Preset and randomization system:** deterministic serialization and weighted mutation.
5. **Native product surface:** permissions, source switching, full screen, and diagnostics.
6. **Performance and fidelity pass:** profile audio callback, GPU frame time, latency, and behavior across Apple Silicon Macs.

Primary risk is output-audio capture behavior across macOS releases and permission states. Validate that in the prototype before investing heavily in effect breadth. Metal feedback rendering and vDSP analysis are otherwise mature, low-risk foundations.
