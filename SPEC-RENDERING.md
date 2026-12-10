# MyeKraken Rendering, Shader & Preset Specification (`SPEC-RENDERING.md`)

> **Audience:** Every section starts with a plain-English **Executive Summary** explaining what the visual effect looks like and why it works that way, followed by exact, language-agnostic mathematical definitions, byte layouts, RGB tables, and JSON presets suitable for a faithful WGSL (`wgpu`) or HLSL (`D3D12`) port.

---

## Overall Executive Summary

Classic Cthugha visuals do not redraw the whole scene from scratch each frame. Instead, the visualizer maintains a **persistent monochrome "heat map"** (a single floating-point number from `0.0` to `1.0` per pixel). Every frame runs up to four fast GPU passes in strict order:

1. **Translate (Optional Warp):** Swirls, zooms, orbits, or ripples the previous frame's heat map.
2. **Feedback (Flames & Trails):** Moves the heat map slightly (rising flames, curling plumes, oil shimmer, or sharp chrome cells), blurs/diffuses neighbors, and cools it down via decay.
3. **Wave Seed:** Draws the live audio waveform, spikes, lightning bolt, fireworks, or rings directly onto the heat map, shaping its brightness through a 256-entry intensity curve.
4. **Present (Mirrors & Color):** Optionally folds the screen symmetrically (splits, 4-way/8-fold kaleidoscopes) and maps each pixel's `0.0–1.0` heat value through a 256-color palette — guaranteeing that `0.0` is always pure black.

Because color is applied **last**, changing palettes recolors every living flame trail instantaneously without muddying the physics, and because the heat map is a single channel (`R16Float`), the entire 4-pass loop runs effortlessly at 60–144+ FPS.

---

## 1. Pipeline Topology, Timing & Retro Grid

### Executive Summary
To look identical across standard 1080p screens, high-DPI Retina displays, and 120–240 Hz gaming monitors, all movement is expressed relative to a virtual `320×200` coordinate grid and scaled smoothly by real frame delta time (`dt`) and the user's **Animation Speed** slider (`0.10×–2.00×`). When the user enables **Classic 320×200 Grid**, the simulation switches to a crisp `400×250`-class pixel buffer with nearest-neighbor sampling and subtle temporal dithering so slow flames still creep smoothly pixel-by-pixel instead of freezing.

### Engineering Contract
- **Intermediate textures:** Three GPU-private `R16Float` textures (`A`, `B`, `scratch`), zero-cleared at startup and on resize/mode switch.
- **Alias-free pass order per frame** (never read and write the same texture in one pass):
  - If `translation_id != 0`: `A → translate → B → feedback → scratch → wave → B → present → swapchain`
  - If `translation_id == 0`: `A → feedback → scratch → wave → B → present → swapchain`
  - Swap `A ↔ B` after commit.
- **Coordinates:** Top-left origin `(0, 0)` to bottom-right `(1, 1)` (`uv = (p + 0.5) / vec2(width, height)`). Note: `+y` is **downward**, so upward flames sample from `uv.y + offset`.
- **Virtual grid unit:** `kVirtualGrid = (320.0, 200.0)`, `texel = 1.0 / kVirtualGrid`.
- **Animation Speed & Time Scaling:**
  - `clamped_dt = clamp(dt, 1.0 / 240.0, 0.05)`
  - `speed_multiplier(s) = 0.10 + 1.90 * s * s` for normalized `s ∈ [0, 1]` (gives fine control in `0.10×–0.60×` DOS range, `~1.0×` at `s = 0.69`, `2.0×` at `s = 1.0`).
  - `scaled_dt = clamped_dt * speed_multiplier`
  - `sim_time += scaled_dt * 60.0` (virtual 60 Hz frame units).
  - **High-refresh-rate porting note (Windows 120/144/240 Hz):** Multiply the shader's `u.speed` uniform by `speed_multiplier * (clamped_dt * 60.0)` so visual speed at 144 Hz matches 60 Hz exactly! (On 60 Hz displays `clamped_dt * 60.0 ≈ 1.0`.)
- **Dynamic Retro Simulation Grid (`retroGrid` flag):**
  - When `retroGrid == false`: simulation texture size = drawable `(width, height)`, sampled with `linearSampler` (`clamp_to_edge`).
  - When `retroGrid == true`: `sim_width = 400`, `sim_height = clamp(round(400.0 * drawable_height / drawable_width), 180, 320)` (gives exact `400×250` on `16:10` displays and preserves circular proportions across `1.25:1–2.22:1` aspect ratios). Sampled with `nearestSampler` (`clamp_to_edge`) in `translate`, `feedback`, and `present` (which still renders at full native swapchain resolution).
- **Sub-Texel Retro Temporal Dithering (`resolveAdvectedUV`):**
  - When `retro == false`: return `srcUV`.
  - When `retro == true`:
    ```text
    deltaPx = (srcUV - baseUV) * texSize
    phaseX  = fract((frame & 1023) * 0.61803399 + fract(baseUV.y * 17.0) * 0.25)
    phaseY  = fract((frame & 1023) * 0.75487767 + fract(baseUV.x * 19.0) * 0.25)
    stepX   = sign(deltaPx.x) * floor(abs(deltaPx.x) + phaseX)
    stepY   = sign(deltaPx.y) * floor(abs(deltaPx.y) + phaseY)
    return baseUV + vec2(stepX, stepY) / texSize
    ```

---

## 2. Shared GPU ABI (`ShaderTypes.h`)

### Executive Summary
All numbers sent from the CPU to the GPU live in three flat, fixed-size binary structs (uniforms, 320-sample stereo waveform, and stateful wave simulation arrays). In Rust (`wgpu`), declare matching `#[repr(C)]` structs with `bytemuck::Pod` / `Zeroable` and keep all array sizes identical.

### Exact Struct Layouts
- Constants: `SHADER_WAVEFORM_SAMPLES = 320`, `SHADER_LIGHTNING_POINTS = 16`, `SHADER_TRAIL_POINTS = 16`, `SHADER_PYRO_PARTICLES = 32`, `SHADER_WARP_RINGS = 8`.
- `renderFlags` bitmask: `SHADER_FLAG_OVERWRITE_SEED = 1 << 0`, `SHADER_FLAG_RETRO_GRID = 1 << 1`.

1. **`ShaderRenderUniforms` (144 bytes, 16-byte aligned; note WGSL uniform buffers avoid `u64` by splitting `frame` / `waveformSequence` into `frame_lo: u32, frame_hi: u32`):**
   - `frame_lo: u32`, `frame_hi: u32`, `waveform_seq_lo: u32`, `waveform_seq_hi: u32`
   - `viewportWidth: u32`, `viewportHeight: u32`, `waveID: u32`, `feedbackID: u32`, `translationID: u32`, `displayID: u32`, `tableID: u32`, `paletteID: u32`, `paletteModulation: u32`, `renderFlags: u32`
   - `intensity: f32`, `warp: f32`, `rotation: f32`, `diffusion: f32`, `decay: f32`, `symmetry: f32`
   - `rms: f32`, `peak: f32`, `bass: f32`, `mid: f32`, `treble: f32`, `flux: f32`, `transient: f32`
   - `centerX: f32`, `centerY: f32`, `audioInfluence: f32`, `speed: f32`, `simTime: f32`
   - `gamma: f32` (default `1.00`, clamped `0.40..=2.20`, applied as post-palette RGB `pow(rgb, gamma)`), `_pad0: f32`, `_pad1: f32`, `_pad2: f32`
2. **`ShaderWaveformBuffer` (2,560 bytes, 4-byte aligned):** `left: [f32; 320]`, `right: [f32; 320]`.
3. **`ShaderWaveState` (16-byte aligned):**
   - `scanPhase: f32`, `scanVelocity: f32`, `lightningPhase: f32`, `reserved0: f32`
   - `lightningPoints: [vec4<f32>; 16]`
   - `fireFlies: [vec4<f32>; 2]`, `fireFlyTrail: [vec4<f32>; 16]`
   - `zippy: [vec4<f32>; 2]`, `zippyTrail: [vec4<f32>; 16]`
   - `pyroParticles: [vec4<f32>; 32]`, `pyroMeta: [vec4<f32>; 32]`
   - `warpRings: [vec4<f32>; 8]`, `warpMeta: [vec4<f32>; 8]`

---

## 3. Translation Warps (`translateKernel`, 7 Modes)

### Executive Summary
Translation warps bend space *before* flames rise, turning simple lines into swirling galaxies, zoom tunnels, orbital vortices, or concentric water ripples centered around `(centerX, centerY)`. Bass hits and transients surge the warp strength so the whole field breathes with the beat.

### Exact Formulas
Common terms: `center = (u.centerX, u.centerY)`, `c = uv - center`, `r = length(c)`, `speed = clamp(u.speed, 0.05, 2.5)`, `audioSurge = 0.40 + u.bass * 1.45 + u.flux * 0.80 + u.transient * 0.70`, `strength = (0.006 + u.warp * 0.026) * audioSurge * speed`. Sample `previous` at `clamp(resolveAdvectedUV(uv, srcUV, texSize, frame, retro), 0.001, 0.999)`.

| ID | Name | `srcUV` Formula |
| --- | --- | --- |
| `0` | `none` | Bypass pass entirely (identity if invoked) |
| `1` | `swirl` | `angle = strength * 2.2 / (r + 0.18)`; `srcUV = rot(c, angle) + center` |
| `2` | `zoomOut` | `srcUV = c * (1.0 - strength * 1.15) + center` (imagery expands outward) |
| `3` | `zoomIn` | `srcUV = c * (1.0 + strength * 1.15) + center` (imagery pulls inward) |
| `4` | `orbit` | Binary twin-pole orbit around `center ± 0.20*(cos(simTime*0.018), sin(simTime*0.018))`: counter-rotating dipolar swirl `(tan1*w1 + tan2*w2)*strength*0.65` with ring-trapping radial pull toward `r = 0.13` (`w = 0.055/(r² + 0.045)`). |
| `5` | `tunnel` | 3D perspective wormhole: reversing corkscrew roll `angle = strength*0.85*sin(simTime*0.024)/(r + 0.30)` with non-linear outward perspective rush `zoom = clamp(1 - strength*(1.35 + 1.50*r)*(1 + 0.16*cos(4*theta - simTime*0.035))*(0.95 + 0.30*sin(simTime*0.045)), 0.68, 0.995)`. |
| `6` | `ripple` | `wave = sin(r * 28.0 - u.simTime * 0.14) * strength * 0.60`; `srcUV = uv - normalize_safe(c) * wave` |

---

## 4. Feedback Dynamics (`feedbackKernel`, 10 Modes)

### Executive Summary
Feedback gives Cthugha its living texture — deciding whether trails rise like clean fire (`flameUp`), curl into licking asymmetric solar tongues (`solarFlame`), smear into horizontal oil-sheen terraces (`oilShimmer`), extrude into crisp metallic chrome branches (`chromeCell`), ripple like liquid (`water`), or cleanly dissolve (`fade`). Decay and diffusion are exponentially adjusted for `speed` so slowing the animation down keeps full flame height instead of collapsing prematurely.

### Exact Formulas
Common terms:
- `speed = clamp(u.speed, 0.05, 2.5)`
- `decay = pow(mix(0.80, 0.992, u.decay), speed)`
- `rawDiffusion = clamp(u.diffusion * 0.80 + u.transient * 0.22 + u.flux * 0.10, 0.0, 0.92)`
- `diffusionMix = clamp(1.0 - pow(1.0 - rawDiffusion, speed), 0.0, 0.92)`
- `flowScale = (0.45 + u.warp * 1.75) * (0.45 + u.bass * 1.50 + u.flux * 0.70 + u.transient * 0.90) * speed`
- All outputs clamped to `[0.0, 1.0]`.

| ID | Name | Behavior & Core Equation |
| --- | --- | --- |
| `1` | `flameUp` | `src = advect(uv, uv + (0, texel.y * flowScale))`; 4-tap neighbor average `(±texel.x, +1.5*texel.y, -0.5*texel.y)`; `mix(c, n, max(0.30 * min(1, speed), diffusionMix)) * decay` |
| `2` | `flameSide` | `angle = (u.rotation - 0.5) * 2π`; `dir = (cos, sin)`; `src = advect(uv, uv - dir * texel * flowScale * 1.25)`; 4-tap directional streak `(-dir, +0.5*dir, ±perp)`; `mix(c, streak, max(0.32 * min(1, speed), diffusionMix)) * decay` |
| `3` | `water` | `shimmer = sin(uv.x * 24 + simTime * 0.06) * texel.y * (0.8 + warp * 1.6) * speed`; advect `up` (`+1.2*texel.y*speed + shimmer`) and `down` (`-1.2*texel.y*speed - shimmer`); `dual = (up + down) * 0.42 + (left + right) * 0.08`; `mix(center, dual, max(0.45 * min(1, speed), diffusionMix)) * decay` |
| `4` | `skyline` | `src = advect(uv, uv - (0, texel.y * 0.45 * flowScale))`; 4-tap horizontal smear `(±texel.x, ±2*texel.x)`; `mix(center, lateral, max(0.50 * min(1, speed), diffusionMix)) * decay * pow(mix(0.92, 1.0, uv.y), speed)` |
| `5` | `weird` | `spread = (1.0 + warp * 1.65) * max(0.35, speed)`; 4-tap `±spread` + center; density-braked `sparse = 1 - smoothstep(0.18, 0.48, avg)`, sprout-gated `maxTap` + XOR/OR bit-glitch (`sparse * 0.25`), dense-region `crowdCarve`; `* decay * pow(0.965, speed) - 0.017 * speed` (`< 0.022 → 0.0`) |
| `6` | `rippleShear` | `shearX = sin(uv.y * 54 + simTime * 0.12) * texel.x * (1.2 + warp * 3.0) * speed`; advect primary `s1` at `uv + (shearX, +0.35*texel.y*speed)` and counter-sheared echo `s2` at `uv - (0.5*shearX, +0.35*texel.y*speed)`; `mix(s1, s2, clamp(max(0.24*min(1,speed), diffusionMix*0.55), 0, 0.50)) * decay` |
| `7` | `fade` | `sampleField(uv) * pow(mix(0.70, 0.96, u.decay), speed)` |
| `8` | `solarFlame` | `sway = sin(uv.y*9 - simTime*0.055 + sin(uv.x*6.5 + simTime*0.025)*1.4) + 0.45*sin(uv.x*15 + uv.y*5 - simTime*0.045)`; `columnLift = 0.72 + 0.62*(0.5 + 0.5*sin(uv.x*10.5 - simTime*0.03 + cos(uv.y*4)))`; `drift = (sway*texel.x*(0.85+warp*1.75)*speed, texel.y*flowScale*1.30*columnLift)`; 4-tap asymmetric curl blur; `coolWave = 0.5 + 0.5*cos(uv.x*29 + uv.y*19 - simTime*0.09)`; `max(0, mix(c, n, max(0.34*min(1,speed), diffusionMix))*decay - 0.008*coolWave*speed)` |
| `9` | `oilShimmer` | `rowIndex = floor(uv.y * 200)`; `rowJitter = fract(sin(rowIndex*12.9898 + floor(simTime*0.45)*4.1414)*43758.5453) - 0.5`; `terraceWave = sin(uv.y*38 + simTime*0.11)*1.25 + rowJitter*1.9`; `src = advect(uv, uv + (terraceWave*texel.x*(0.75+warp*2.1)*speed, texel.y*flowScale*0.92))`; 4-tap wide horizontal smear `(±1.1*texel.x, ±2.4*texel.x)`; `max(0, mix(c, smear, max(0.58*min(1,speed), diffusionMix))*decay - 0.0055*speed)` |
| `10` | `chromeCell` | Always uses `nearestSampler`; `spread = (1.0 + warp * 1.25) * max(0.45, speed)`; 4-tap cross + center; density-braked sprouting `sparse = 1 - smoothstep(0.24, 0.58, avg)`, `alive = max(center*0.98, edgeMax*0.86*sparse*smoothstep(0.06, 0.22, edgeMax))`; ridge-gated XOR chrome bevel `((qC ^ qX) \| (qM & 31)) / 255` with dense-patch hollowing `crowdCarve`; `* decay - 0.012 * speed`, hard cutoff `< 0.025 → 0.0` |

---

## 5. Wave Generators, Physics, Intensity Tables & Seeding (`waveKernel`)

### Executive Summary
This stage injects fresh sound energy into the heat map each frame. Six modes are purely geometric (live stereo oscilloscope traces, dots, vertical spikes, Lissajous XY loops, spirographs, and solid filled ribbons), while six modes run lightweight CPU physics (`WaveSimulationState`) for sweeping scanners, crackling lightning bolts, orbiting fireflies, opposing differential ribbons (`Zippy`), gravity-arcing fireworks (`Pyro`), and beat-triggered expanding rings (`Warp`).

Every seeded pixel passes through one of six **seed-time intensity tables** so unseeded background pixels always remain pure black (`0.0`). In **Classic Overwrite** mode, seeded pixels directly replace what was underneath — allowing modes like `Spikes` + `Inverse` to carve dark crimson teeth cleanly through bright yellow embers.

### 5.1 Coordinate Transform & Common Audio Drives
- `centered = uv - (u.centerX, u.centerY)`
- `rotated = rot(centered, (u.rotation - 0.5) * 2π)`
- `c = mix(rotated, abs(rotated), u.symmetry)`; `seedUV = c + 0.5`
- `influence = clamp01(u.audioInfluence)`
- `left = sampleWave(L, seedUV.x) * influence`, `right = sampleWave(R, seedUV.x) * influence`
- `waveMag = max(|left|, |right|)`, `audioEnergy = clamp01(max(waveMag, rms, peak, transient))`
- `dynamicFloor = mix(0.26, 0.04, influence)` (calm autonomous floor at `0%` influence; dramatic quiet-to-loud contrast at `100%`)
- `thicknessBoost = 1.0 + u.bass * 0.75 + u.transient * 0.95`
- `amplitude = clamp01((|left| + |right|) * 0.55 + u.rms * 0.45)`

### 5.2 Twelve Wave Generators
| ID | Name | Visual Structure |
| --- | --- | --- |
| `1` | `waveform` | Connected anti-aliased stereo segments across `320` samples (`gainY = 0.36 + bass*0.10`, `stereoOffset = 0.035 * clamp(\|L-R\|*2, 0, 1)`, `coreW = 0.011*thicknessBoost`, `haloW = 0.028*thicknessBoost`). |
| `2` | `dots` | `320` stereo circular dots (`±1` neighbor bin check, `dotR = 0.010*thicknessBoost`, vertical displacement `±0.42`). |
| `3` | `spikes` | Center-baseline vertical teeth (`fract(seedUV.x * 64.0)`), height driven by `abs(L/R)*0.34 + bandBoost*0.24` (left third `bass`, middle `mid`, right `treble`). Intensity rises from baseline (`normDist = 0`) to tip (`normDist = 1`), so `.inverse` + overwrite makes a hot baseline with dark crimson tips! |
| `4` | `lissajous` | Full-resolution (`i = 1..319`) 5-tap binomial-smoothed `(L[i], R[i])` X-Y curve with AABB early-out, `scale = (0.36 + bass*0.14) * influence`, `lw = 0.011*thicknessBoost`. |
| `5` | `scanSweep` | Wrapping vertical scanner at `state.scanPhase` displaced horizontally by `L(seedUV.y) * (0.14 + bass*0.10)` with stereo ribbon halo. |
| `6` | `lightning` | 15 trunk segments subdivided into 30 jagged midpoint-kinked spans with dynamically varied filament-to-plasma thickness (`0.0019..0.0080`), plus multi-segment jagged branches and secondary fractal twigs forking off interior trunk vertices on discrete audio/beat crackle epochs (`reserved0` + per-node `.w`). |
| `7` | `fireFlies` | Two wrapped 8-node fading trails (`fireFlyTrail[0..7]`, `[8..15]`) plus orbiting stereo companion sparks around `fireFlies[0..1]`. |
| `8` | `zippy` | Two connected 7-segment ribbons (`zippyTrail`, skipping wrapped jumps `> 0.35`) with bright heads at `zippy[0..1]`. |
| `9` | `spiral` | Polar dual-ring spirograph around `c` with `petals1 = 3 + floor(mid*5)`, `petals2 = 5 + floor(treble*5)`, `waveMod = sampleWave(L, uTheta) * 0.09 * influence`, inner ring at `0.58 * rTarget`. |
| `10` | `pyro` | Up to 32 motion-streaked gravity sparks (`tail = head - velocity * 0.035`) from `pyroParticles` / `pyroMeta`. |
| `11` | `warp` | Up to 8 expanding rotating spoke-modulated rings (`targetR = radius * (1 + 0.09*cos(spokes*(theta - angle))) + audioWobble`) from `warpRings` / `warpMeta`. |
| `12` | `filledRibbon` | Solid filled-to-baseline stereo ribbon (`limit = abs(L/R)*(0.28 + bass*0.14) + rms*0.045`, crisp edge `0.006` in retro / `0.014` in smooth) peaking at `1.0` along the centerline core and `0.72` at ribbon shoulders (produces cyan core + white halo in `Blue Fire`). |

### 5.3 Stateful CPU Wave Simulation (`WaveSimulationState`)
Stepped once per frame with `dt = clamp(scaled_dt, 0.0005, 0.10)`, deterministic `SplitMix64(seed = 0xC740_6A53_0000_0001)`, `audioInfluence`-scaled features, and `beatEdge = (transient >= 0.28 && prev < 0.28) || transient >= 0.55`:
- **`scanSweep`:** `velocity = 0.22 + warp*0.55 + rms*0.45 + flux*0.25`; `scanPhase = fract(scanPhase + velocity * dt)`.
- **`lightning`:** 16 points across `x ∈ [0.04, 0.96]`; anchor drifts toward `0.5 + (L[0]-R[0])*0.24*influence`; per-vertex sample-delta kick `(diffL - diffR*0.6)*(0.48 + intensity*0.28)` + random spread + edge pull `abs(t-0.5)*0.30`; exponentially interpolated with `1 - exp(-dt * 30)`.
- **`fireFlies`:** Two toroidal-wrapped walkers (`wrapUnit`) stepped by instantaneous stereo samples (`L[0]`, `L[160]`, `R[0]`, `R[160]`) × `1.15` plus quiet ambient drift (`ambientWeight = max(0.015, 0.07*(1 - min(1, rms*1.4)))`); shifts 8-node trail per walker each frame.
- **`zippy`:** Two toroidal-wrapped walkers with **opposite handedness** (`stepL = (+dL, +dR)`, `stepR = (-dR, +dL)`) driven by mean 4-sample differences across `i = 4, 12, ..., 120` × `1.65`; shifts 8-node trail per walker.
- **`pyro`:** Launches 8-particle burst (`originX ∈ [0.18, 0.82]`, `originY ∈ [0.78, 0.92]`, upward fan angle `-π * [0.15, 0.85]`) when `(beatEdge && since >= 0.14)` or `(rms > 0.08 && since >= 0.48)` or `since >= 1.25`; downward gravity `0.62 + warp*0.45`, side-wall bounce at `0.03`/`0.97` (`0.85×`), ceiling bounce at `0.03` (`0.45×`), life decay `dt * (0.48 + (1 - decay)*0.45)`.
- **`warp`:** Spawns 1 ring (5–9 spokes, alternating rotation sign) when `(beatEdge && since >= 0.16)` or `(rms > 0.06 && since >= 0.55)` or `since >= 1.10`; expands with radial deceleration `pow(0.62, dt)` (floor `0.08`), fades from `r = 0.50` to `0.78` and retires above `0.78`.

### 5.4 Six Seed-Time Intensity Tables (`IntensityTableLibrary`)
256-entry lookup `table[i]` for `x = i / 255.0`, linearly interpolated by `sampleIntensity`:
| ID | Name | Formula |
| --- | --- | --- |
| `1` | `identity` | `x` |
| `2` | `inverse` | `1.0 - x` |
| `3` | `centerPeak` | `1.0 - abs(2.0 * x - 1.0)` |
| `4` | `centerValley` | `abs(2.0 * x - 1.0)` |
| `5` | `threshold` | `x >= 0.45 ? 1.0 : 0.12` |
| `6` | `harmonicPulse` | `0.5 + 0.5 * sin(4π * x)` |

### 5.5 Compositing & Idle Ambient Ring
- Subtle silence baseline: `silence = max(amplitude, peak, transient)`; `baseline = smoothstep(0.06, 0.0, silence) * smoothstep(0.014, 0.0, abs(length(centered) - 0.16 - 0.012*sin(simTime*0.04))) * 0.08`.
- `gain = 0.35 + u.intensity * 1.15`.
- **Additive (`overwrite == false`):** `clamp01(max(retained, (coverage * tableMapped + baseline) * gain))`.
- **Classic Overwrite (`overwrite == true`):** `carved = mix(retained, clamp01(tableMapped * gain), clamp01(coverage))`; `clamp01(max(carved, baseline * gain))`. Unseeded pixels (`coverage == 0`) remain untouched (`0.0` stays pure black).

---

## 6. Display Transforms & Color Palettes (`presentKernel`)

### Executive Summary
In the final pass, MyeKraken folds the image symmetrically (around the center `(0.5, 0.5)` so kaleidoscopes and splits stay balanced) and converts each pixel's `0.0–1.0` heat value into a 256-entry RGBA color. Index `0` is strictly pure black in every palette — even when **Palette Modulation** is cycling colors to the beat — so the background never flashes gray or muddy.

### 6.1 Nine Centered Display Transforms (`d = uv - 0.5`)
| ID | Name | Sample Coordinate `q` |
| --- | --- | --- |
| `1` | `upwards` | `uv` |
| `2` | `downwards` | `(uv.x, 1.0 - uv.y)` |
| `3` | `horizontalSplitOut` | `(0.5 + abs(d.x), uv.y)` |
| `4` | `horizontalSplitIn` | `(0.5 - abs(d.x), uv.y)` |
| `5` | `kaleidoscope` | `(0.5 + abs(d.x), 0.5 - abs(d.y))` *(4-way mirror from active upper flame quadrant)* |
| `6` | `rotate90Mirror` | `(0.5 + d.y, 0.5 + abs(d.x))` |
| `7` | `rotate90MirrorReversed` | `(0.5 - d.y, 0.5 - abs(d.x))` |
| `8` | `kaleidoscope90` | `ad = abs(d); f = ad.x > ad.y ? ad.xy : ad.yx; (0.5 + f.x, 0.5 - f.y)` *(8-fold radial)* |
| `9` | `verticalSplitOut` | `(uv.x, 0.5 - abs(d.y))` *(full stereo width, flames mirrored up & down)* |

### 6.2 Palette Index & Audio-Reactive Modulation
- `paletteIndex = min(255, round(clamp01(intensity) * 255.0))`
- If `u.paletteModulation != 0 && paletteIndex > 0`:
  - `shift = floor(u.simTime * 0.75 + u.flux * 96.0 + u.mid * 64.0 + u.treble * 48.0) mod 255`
  - `paletteIndex = 1 + ((paletteIndex - 1 + shift) mod 255)`

### 6.3 Twelve Canonical Palettes (`index 0 = (0,0,0,1)`, `t = index / 255.0` for `1..255`)
Linear RGB gradient palettes interpolate linearly between `(t, R, G, B)` stops:
1. **`fire`:** `(0.0, 0,0,0)`, `(0.28, 0.72,0.05,0.01)`, `(0.62, 1.0,0.42,0.03)`, `(0.86, 1.0,0.84,0.22)`, `(1.0, 1.0,0.98,0.88)`
2. **`ice`:** `(0.0, 0,0,0)`, `(0.30, 0.03,0.14,0.48)`, `(0.66, 0.12,0.66,0.96)`, `(1.0, 0.90,0.98,1.0)`
3. **`electric` (HSV):** `h = 0.60 + 0.24*t`, `s = 0.96 - 0.35*t³`, `v = t^0.82`
4. **`psychedelic` (HSV):** `h = 0.92*t`, `s = 0.92`, `v = t^0.68`
5. **`ember`:** `(0.0, 0,0,0)`, `(0.34, 0.44,0.04,0.01)`, `(0.70, 0.92,0.28,0.03)`, `(1.0, 1.0,0.78,0.30)`
6. **`ocean`:** `(0.0, 0,0,0)`, `(0.32, 0.01,0.16,0.36)`, `(0.68, 0.04,0.58,0.68)`, `(1.0, 0.62,0.97,0.92)`
7. **`neon`:** `(0.0, 0,0,0)`, `(0.30, 0.38,0.03,0.62)`, `(0.65, 0.96,0.14,0.74)`, `(1.0, 0.40,0.98,1.0)`
8. **`monochrome`:** `(t, t, t)`
9. **`blueFire`:** `(0.0, 0,0,0)`, `(0.24, 0.01,0.08,0.48)`, `(0.54, 0.06,0.42,0.96)`, `(0.76, 0.56,0.86,1.0)`, `(0.88, 0.96,0.99,1.0)`, `(1.0, 0.14,0.98,0.98)`
10. **`solar`:** `(0.0, 0,0,0)`, `(0.14, 0.24,0.12,0.11)`, `(0.32, 0.62,0.06,0.02)`, `(0.54, 0.94,0.22,0.02)`, `(0.74, 1.0,0.62,0.06)`, `(0.89, 1.0,0.92,0.34)`, `(1.0, 1.0,0.99,0.88)`
11. **`metallic`:** `(0.0, 0,0,0)`, `(0.07, 0.14,0.15,0.18)`, `(0.18, 0.62,0.65,0.70)`, `(0.24, 0.96,0.98,1.0)`, `(0.29, 0.22,0.24,0.28)`, `(0.36, 0.94,0.12,0.42)`, `(0.42, 0.98,0.86,0.20)`, `(0.48, 0.14,0.92,0.36)`, `(0.55, 0.20,0.22,0.26)`, `(0.68, 0.76,0.80,0.86)`, `(0.76, 0.98,0.99,1.0)`, `(0.82, 0.08,0.78,0.98)`, `(0.89, 0.96,0.18,0.84)`, `(0.95, 0.84,0.88,0.92)`, `(1.0, 1.0,1.0,1.0)`
12. **`oilSlick` (HSV):** `rampIn = min(1, t/0.06)`, `h = fract(0.76 + 2.35*t)`, `s = 0.94 - 0.14*max(0, (t-0.85)/0.15)`, `v = clamp01(rampIn * (0.68 + 0.16*sin(t*2.35*2π + 0.5) + 0.16*t))`

---

## 7. Built-In Presets (Schema v3), Randomization & Auto-Cycling

### Executive Summary
MyeKraken ships with 11 curated built-in presets protected from deletion — seven modern showcase presets plus four classic Cthugha signature looks (`Blue Fire`, `Metallic Lightning`, `Solar Flare`, `Oil Shimmer`). A deterministic randomizer (`SplitMix64`) mutates up to 2 unlocked main effect controls (`wave`, `feedback`, `translation`, `display`, `table`, `palette`, `paletteModulation`) at a time without disturbing any advanced tuning parameters (`speed`, `audioInfluence`, `intensity`, `warp`, `rotation`, `diffusion`, `decay`, `symmetry`, `centerX/Y`, `gamma`) or classic mode toggles (`overwriteSeeding`, `retroGrid`).

### 7.1 Eleven Built-In Presets
Default parameters unless noted: `rotation = 0.5`, `symmetry = 0.0`, `centerX = 0.5`, `centerY = 0.5`, `audioInfluence = 1.0`, `speed = 0.5`, `paletteModulation = false`, `overwriteSeeding = false`, `retroGrid = false`.

| # | UUID Suffix (`11111111-1111-4111-8111-11111111....`) | Name | Wave | Feedback | Translation | Display | Table | Palette | Key Overrides |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | `1101` | Classic Fire | `waveform` | `flameUp` | `none` | `upwards` | `identity` | `fire` | `intensity:0.85, warp:0.42, diff:0.35, decay:0.88` |
| 2 | `1102` | Orbital Vortex | `fireFlies` | `flameUp` | `orbit` | `upwards` | `identity` | `electric` | `intensity:0.88, warp:0.48, diff:0.30, decay:0.90` |
| 3 | `1103` | Lissajous Kaleidoscope | `lissajous` | `water` | `none` | `kaleidoscope90` | `centerPeak` | `ice` | `intensity:0.85, warp:0.38, diff:0.32, decay:0.87, sym:0.20` |
| 4 | `1104` | Pyro Burst | `pyro` | `flameUp` | `zoomOut` | `upwards` | `identity` | `ember` | `intensity:0.90, warp:0.35, diff:0.28, decay:0.89` |
| 5 | `1105` | Warp Tunnel | `warp` | `fade` | `tunnel` | `upwards` | `harmonicPulse` | `neon` | `palMod:true, intensity:0.86, warp:0.55, diff:0.20, decay:0.91` |
| 6 | `1106` | Zippy Plasma | `zippy` | `weird` | `swirl` | `kaleidoscope` | `centerValley` | `psychedelic` | `palMod:true, intensity:0.84, warp:0.45, diff:0.35, decay:0.88` |
| 7 | `1107` | Skyline Lightning | `lightning` | `skyline` | `ripple` | `horizontalSplitOut` | `threshold` | `ocean` | `intensity:0.86, warp:0.40, diff:0.40, decay:0.86` |
| 8 | `1108` | Blue Fire | `filledRibbon` | `flameUp` | `none` | `kaleidoscope` | `identity` | `blueFire` | `overwrite:true, intensity:0.92, warp:0.45, diff:0.36, decay:0.91, speed:0.46` |
| 9 | `1109` | Metallic Lightning | `lightning` | `chromeCell` | `zoomOut` | `kaleidoscope` | `harmonicPulse` | `metallic` | `overwrite:true, retro:true, intensity:0.90, warp:0.42, diff:0.12, decay:0.92, speed:0.48` |
| 10 | `1110` | Solar Flare | `spikes` | `solarFlame` | `none` | `upwards` | `inverse` | `solar` | `overwrite:true, intensity:0.92, warp:0.52, diff:0.34, decay:0.92, centerY:0.70, speed:0.44` |
| 11 | `1111` | Oil Shimmer | `spikes` | `oilShimmer` | `none` | `upwards` | `harmonicPulse` | `oilSlick` | `overwrite:true, retro:true, intensity:0.92, warp:0.55, diff:0.42, decay:0.93, centerY:0.92, speed:0.42` |

### 7.2 Deterministic Randomizer & Auto-Selection
- **Randomizer (`SplitMix64`):** Mutates up to 2 unlocked effect fields from `{waveEffect, feedbackEffect, translationMap, displayTransform, colorTable, palette, paletteModulation}` (`paletteModulation = rng.unit() > 0.65`) and up to 2 unlocked numeric fields from `{intensity ∈ [0.45,0.95], warp ∈ [0.15,0.85], rotation ∈ [0,1], diffusion ∈ [0.10,0.75], decay ∈ [0.65,0.95], symmetry ∈ [0,0.75]}`.
- **Auto-Selection (`AutomaticSelectionController`):** Run length `200 + (seed % 750)` frames; beat transient `>= 0.65` debounced by `30` frames pulls expiry in by `60` frames; `180` consecutive quiet frames (`rms < 0.02 && transient < 0.05`) triggers transition; unlocking (`L`) triggers an immediate randomized mutation.
