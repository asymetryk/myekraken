# MyEkraken Handoff

## User result

Application launches and audio pipeline appears functional, but visual output is unsatisfactory:

- Expected visual effects are not visible.
- Preset changes do not produce meaningful visual differences.
- Wave, feedback, display-transform, color-table, and palette selections are mostly cosmetic or ineffective.
- Existing tests pass, but tests validate finite GPU output and basic energy changes—not recognizable visual behavior.

## Work completed

### Audio pipeline

Implemented:

- `AudioRingBuffer`: fixed-capacity SPSC ring, mono/stereo writes, drop and discontinuity tracking.
- `RealtimeSampleSink`.
- `RealtimeAudioHub`: analysis ring and stereo waveform snapshots.
- CoreAudio input source.
- ScreenCaptureKit system-audio source.
- File source integration.
- Audio source coordinator and lifecycle handling.
- Analyzer metrics and discontinuity propagation.

Relevant files:

- `MyEkraken/Audio/AudioRingBuffer.swift`
- `MyEkraken/Audio/RealtimeSampleSink.swift`
- `MyEkraken/Audio/RealtimeAudioHub.swift`
- `MyEkraken/Audio/CoreAudioInputSource.swift`
- `MyEkraken/Audio/ScreenCaptureAudioSource.swift`
- `MyEkraken/Audio/AudioCoordinator.swift`
- `MyEkraken/Analysis/AudioAnalyzer.swift`

### Preset model

Added:

- `WaveEffect`
- `FeedbackEffect`
- `DisplayTransform`
- `ColorTable`
- `Palette`
- `AudioMapping`
- `VisualParameters`
- Preset schema versioning and migration maps.
- Validation and clamping.
- Built-in presets.
- Palette stop generation.
- Inspector pickers.

Relevant files:

- `MyEkraken/Presets/VisualPreset.swift`
- `MyEkraken/App/ContentView.swift`
- `MyEkraken/App/MyEkrakenApp.swift`

Important: registry values exist, but shader implementation does not implement most registry values.

### Metal renderer

Added:

- Double-buffered private textures.
- Compute pipelines:
  - `feedbackKernel`
  - `waveKernel`
  - `presentKernel`
  - `clearKernel`
- Renderer metrics.
- Audio feature uniforms.
- Offscreen Metal tests.
- Basic frame loop and drawable presentation.

Relevant files:

- `MyEkraken/Rendering/MetalRenderer.swift`
- `MyEkraken/Rendering/MetalVisualizerView.swift`
- `MyEkraken/Rendering/RenderUniforms.swift`
- `MyEkraken/Rendering/IntensityTableLibrary.swift`
- `MyEkraken/Rendering/Shaders/Visualizer.metal`

### Controls and lifecycle

Added:

- Source picker.
- Preset picker.
- Wave picker.
- Feedback picker.
- Palette picker.
- Diagnostics display.
- Resume/stop flow.
- Inspector toggle.
- Automatic selection controller.
- Preset persistence scaffolding.

## Verification completed

Previously run successfully:

```text
xcodegen generate
make test
```

Final tests passed, including:

- Core preset validation.
- Registry coverage.
- Audio ring behavior.
- Analyzer discontinuity handling.
- Audio render mapping.
- Realtime audio hub behavior.
- Automatic selection controller.
- Metal pipeline availability.
- Offscreen feedback finite-value test.
- Renderer 120-frame finite-value test.

These tests do **not** establish visual correctness. They establish compilation, finite GPU values, basic energy response, and data-path behavior.

## Root cause: renderer is incomplete

`Visualizer.metal` implements only wave IDs 25–27. Most preset selections cannot change output.

- `feedbackID` is ignored.
- `displayID` is ignored.
- `tableID` is ignored.
- Most palette IDs collapse to the same fallback.
- `paletteStops` are generated but never uploaded to Metal.
- Waveform samples are stored but never uploaded to Metal.
- Most registered wave effects fall through to one generic pulse.

The renderer infrastructure is present, but visual effect implementation is incomplete. Preset registries currently overstate shader coverage.

## Primary renderer defects

### 1. Uniform ABI mismatch

`feedbackKernel` declares:

```metal
constant FeatureUniforms& u
```

But `MetalRenderer.draw` sends `RenderUniforms` through a generic encoder:

```swift
var u = RenderUniforms(...)
encode(commandBuffer, pipeline: feedbackPipeline, ..., uniforms: &u)
```

`feedbackKernel` interprets unrelated `RenderUniforms` fields as `seed`, `warp`, `diffusion`, `decay`, and `audioLevel`.

Fix by using one shared Metal-compatible uniform struct for all kernels, or separate typed encode functions with matching structs.

### 2. Wave kernel reads and writes same texture

Current sequence:

```swift
encode(feedback, input: textures[index], output: textures[index ^ 1])
encode(wave, input: textures[index ^ 1], output: textures[index ^ 1])
```

`waveKernel` receives identical input and output textures. Reading and writing the same texture in one compute pass is undefined/non-portable and can destroy or suppress output.

Fix with a third intermediate texture, or combine feedback and wave processing into one kernel. With two textures, use a safe pass structure that never aliases input and output.

### 3. Feedback effect selection ignored

`feedbackID` is uploaded but `feedbackKernel` does not branch on it. All feedback selections currently behave identically.

### 4. Display transform selection ignored

`displayID` is uploaded but `presentKernel` never uses it. These cases have no visual implementation:

- `upwards`
- `downwards`
- `horizontalSplitOut`
- `horizontalSplitIn`
- `kaleidoscope`
- `rotate90Mirror`
- `rotate90MirrorReversed`
- `kaleidoscope90`

### 5. Color table selection ignored

`tableID` is uploaded but `presentKernel` never uses it. All color-table selections behave identically.

### 6. Palette selection mostly ignored

`presentKernel` only distinguishes palette IDs 1 and 2. IDs 3–8 use the same default mapping. Generated `paletteStops` are never uploaded.

### 7. Most wave effects are unimplemented

`waveKernel` has special branches only for IDs 25–27:

- `lineageSpiral`
- `lineagePyro`
- `lineageWarp`

All other wave values use the same generic pulse behavior. Names such as `dotHS`, `lineVW`, `lightning1`, `fireFlies`, and `lissa` do not currently represent their intended effects.

### 8. Waveform data is not used by shaders

`waveformSequence` is passed in `RenderUniforms`, but actual left/right waveform samples are not uploaded. The renderer cannot draw an actual waveform from `StereoWaveformSnapshotStore`.

### 9. Render parameters are mostly unused

These fields exist but are not meaningfully applied:

- `intensity`
- `warp`
- `rotation`
- `diffusion`
- `decay`
- `symmetry`
- `bass`
- `mid`
- `treble`
- `flux`
- `transient`

### 10. Pipeline failures are hidden

Renderer setup catches all errors and silently clears textures. This can leave a blank surface with no useful error state. Store renderer errors in metrics/state and expose them in diagnostics.

## Recommended next-session plan

### Phase 1: Correct renderer contracts

1. Define one shared Swift/Metal-compatible `RenderUniforms` layout.
2. Pass matching uniform types to every kernel.
3. Use separate typed encoders where layouts differ.
4. Remove same-texture read/write aliasing.
5. Add renderer error reporting.

### Phase 2: Make one visible effect work

Implement one unmistakable audio-reactive effect first:

- Radial waveform or spiral.
- RMS, bass, transient, and waveform sample input.
- Bright palette.
- Visible output for silence, constant tone, and changing audio.

Do not expand the registry until this path is visibly working.

### Phase 3: Implement effect registries

Implement shader branches for every retained:

- `WaveEffect`
- `FeedbackEffect`
- `DisplayTransform`
- `ColorTable`
- `Palette`

Alternatively reduce registries to effects that are genuinely implemented. Do not retain names that silently map to generic fallback behavior.

### Phase 4: Upload actual palette and waveform data

- Create Metal buffer for palette stops.
- Create Metal buffer for left/right waveform samples.
- Bind buffers to kernels.
- Draw waveform geometry or use waveform samples for texture coordinates.
- Make palette selection use uploaded stops.

### Phase 5: Add visual acceptance checks

Use deterministic 64×64 textures and uniforms to verify:

- Different wave effects produce materially different pixel distributions.
- Different palettes produce different RGB channels.
- Display transforms move or mirror known test patterns.
- Feedback modes produce distinguishable frame evolution.
- Nonzero waveform input changes rendered pixels.
- Silent input still produces a visible baseline pattern.
- Loud/transient input changes amplitude and/or motion.

## First debugging priority

Fix uniform mismatch and texture aliasing before changing visual formulas. Current shader output cannot be trusted until both contracts are corrected.
