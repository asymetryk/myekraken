# MyeKraken DSP & Audio Transport Specification (`SPEC-DSP.md`)

> **Audience:** Written for two readers at once — every section begins with a plain-English **Executive Summary** explaining *what* the subsystem does and *why* it matters to the visual feel, followed by exact formulas, constants, and memory-ordering contracts so another engineer or AI coding agent can reproduce MyeKraken's audio responsiveness identically in Rust (or any other language).

---

## Overall Executive Summary

Audio visualizers often fail in one of two ways: either they **stutter/glitch** because heavy math runs inside the operating system's audio callback, or they look **flat and lifeless** on normal music because quiet songs barely register while loud tracks peg at 100%.

MyeKraken solves both problems with a three-stage audio pipeline:
1. **A shock-absorber transport layer** (`AudioRingBuffer` + `StereoWaveformSnapshotStore`) that accepts audio samples instantly without ever blocking or allocating memory.
2. **A perceptual spectral analyzer** (`AudioAnalyzer`) that breaks audio into loudness (`rms`, `peak`), three musical ranges (`bass`, `mid`, `treble`), a 32-band logarithmic spectrum, and beat impulses (`flux`, `transient`) — automatically leveling quiet and loud audio through smooth **Automatic Gain Control (AGC)** while gating out silence cleanly.
3. **A stereo waveform normalizer** (`autoGainNormalize`) that gently boosts and soft-clips the 320-sample live oscilloscope waveform so waves sweep generously across the canvas without clipping harshly.

---

## 1. Lock-Free Audio Transport (`AudioRingBuffer` & `RealtimeAudioHub`)

### Executive Summary
When your computer plays or records sound, the operating system hands chunks of audio samples to the app dozens of times per second on a strict deadline. If the app waits for a lock, allocates memory, or touches the GPU during that handoff, audio drops out. MyeKraken therefore splits audio into two separate preallocated lanes:
- **Analysis lane:** a single-channel (mono) circular queue feeding the FFT analyzer.
- **Waveform lane:** a double-buffered 320-sample stereo snapshot read directly by the GPU renderer at 60+ FPS.

Both lanes tolerate disconnects, sample-rate switches, and clicking **Stop** without leaving stale loud audio frozen on screen.

### Engineering Contract

#### 1.1 Mono SPSC Ring Buffer (`AudioRingBuffer`)
- **Default capacity:** `384_000` `f32` samples (8 seconds at 48 kHz).
- **Ownership:** Strictly single-producer (`write_mono`) and single-consumer (`read`).
  - `write_counter: AtomicU64` — mutated **only** by the producer.
  - `read_counter: AtomicU64` — mutated **only** by the consumer.
  - `discard_floor: AtomicU64` — monotonically advanced via CAS-max (`compare_exchange`) on `reset()` or sample-rate change; consumer adopts `max(read_counter, discard_floor)` on its next read.
  - `discontinuity_counter: AtomicU64` — incremented on sample-rate change, overflow drop, or explicit `reset()`.
  - `dropped_counter: AtomicU64` — incremented by the number of dropped samples.
- **Overflow policy (Drop-Newest):**
  - `unread = write_counter - max(read_counter, discard_floor)`
  - `writable = min(count, capacity - unread)`
  - Write only `writable` samples; if `writable < count`, add `count - writable` to `dropped_counter` and increment `discontinuity_counter`. The producer **never** modifies `read_counter` and **never** overwrites unread slots.
- **Sanitization:** Every non-finite input sample (`NaN`, `±Inf`) is replaced with `0.0` before entering either lane.

#### 1.2 Hub Downmix & 320-Sample Stereo Assembly (`RealtimeAudioHub`)
- **Scratch buffer:** Preallocated `8_192`-element `f32` mono downmix buffer (`(L + R) * 0.5`; if mono input has `right == None`, duplicate `L` into both channels).
- **Stereo frame assembly:** Accumulates incoming stereo frames into preallocated `left[320]` and `right[320]` arrays. Every time `pending == 320`, increments `sequence` and publishes to `StereoWaveformSnapshotStore`, then resets `pending = 0`. Oversized callbacks (e.g., `700` frames) publish every complete 320-sample block and carry the remainder (`60` frames).
- **Atomic reset handshake:**
  - `reset()` calls `analysis_ring.reset()`, increments `reset_generation: AtomicU64`, increments `discontinuity_sequence: AtomicU64`, and calls `waveforms.clear(next_discontinuity)`.
  - Producer checks `reset_generation` at the top of `write_stereo()`; if changed, resets `pending = 0`.

#### 1.3 Seqlock Waveform Store (`StereoWaveformSnapshotStore`)
- **Layout:** Two slots (double-buffered). Each slot holds:
  - `seq: AtomicU64` (even = consistent, odd = write in progress)
  - `left[320]`, `right[320]` stored as atomic bit patterns
  - metadata: `sample_rate: f64`, `host_time: u64`, `sequence: u64`, `discontinuity_sequence: u64`
- **Active slot pointer:** `published: AtomicUsize` (`0` or `1`).
- **Monotonic invalidation floor:** `min_valid_discontinuity: AtomicU64`, updated via CAS-max in `clear(min_discontinuity)` so concurrent resets never lower the floor out of order.
- **ARM64 / Weak-Memory Seqlock Ordering (Mandatory):**
  - **Writer (`publish`):**
    1. Pick `slot = published.load(Acquire) ^ 1`.
    2. Compute `next_even = (prior & !1).wrapping_add(2)`.
    3. `seq.store(next_even - 1, Relaxed)` (odd).
    4. **`fence(Ordering::Release)`** — prevents subsequent relaxed payload stores from reordering *before* the odd marker on ARM64.
    5. Store all 640 samples + 4 metadata fields with `Relaxed`.
    6. `seq.store(next_even, Release)` (even).
    7. `published.store(slot, Release)`.
  - **Reader (`copy`):**
    1. Load `required = min_valid_discontinuity.load(Acquire)`.
    2. Loop:
       - `slot = published.load(Acquire)`
       - `before = seq.load(Acquire)`; if `before & 1 != 0`, `continue`.
       - Read all 640 samples + 4 metadata fields with `Relaxed`.
       - **`fence(Ordering::Acquire)`** — prevents earlier relaxed payload loads from reordering *after* the closing sequence check on ARM64.
       - `after = seq.load(Relaxed)`.
       - If `before == after && slot == published.load(Acquire)`:
         - If `discontinuity_sequence < required`, return an all-zero `StereoWaveformFrame`.
         - Otherwise return the frame.

---

## 2. Spectral Analysis, Perceptual AGC & Onset Detection (`AudioAnalyzer`)

### Executive Summary
Raw FFT numbers do not match human hearing: a quiet room microphone might peak at `0.03` while a mastered pop track peaks at `0.95`, and human ears perceive high-frequency cymbals as bright even when their raw energy is 10× smaller than bass drums.

MyeKraken's analyzer runs on a background worker thread with a 2048-sample sliding window (updating every 1024 samples — about 47 times per second at 48 kHz). It measures loudness *before* windowing, applies a smooth **Automatic Gain Control (AGC)** with a silence gate so quiet passages stay pitch-black while normal music sweeps cleanly across `0.0–1.0`, adds a perceptual high-frequency tilt so treble sparkles, and detects drum hits by comparing sudden spectral bursts against an 8-frame moving baseline.

### Exact Constants & Formulas

#### 2.1 Framing & Windowing
| Parameter | Value | Notes |
| --- | --- | --- |
| `FFT_SIZE` | `2048` | Radix-2 real-to-complex FFT (`1024` bins) |
| `HOP_SIZE` | `1024` | 50% overlap; slide window via `memmove(0, 1024, 1024)` |
| `hop_duration` | `1024.0 / max(1.0, sample_rate)` | `~21.33 ms` at 48 kHz, `~23.22 ms` at 44.1 kHz |
| Window | Normalized Hann (`vDSP_HANN_NORM`) | `w[n] = 0.5 * (1 - cos(2πn / N))` (unit peak, ~0.5 mean) |
| FFT Magnitude Scale | `mag[k] = sqrt(re[k]^2 + im[k]^2) / 2048.0` | Note: `vDSP` real FFT outputs `2×` DFT magnitude (`zvmags` then `sqrt * 1/N`); when porting to `realfft`/`rustfft` (which outputs `1×` DFT magnitude), multiply `mag[k]` by **`2.0 / 2048.0`** to match identically! |

> **Critical Porting Note (`vDSP` vs. `rustfft`/`realfft`):** Apple's `vDSP.FFT` packs real input with `vDSP_ctoz` and produces `2×` the standard unnormalized DFT magnitude. Standard Rust FFT libraries (`realfft`, `rustfft`) produce `1×` unnormalized DFT magnitude. Therefore, in Rust use `scale = 2.0 / 2048.0` so `magnitudes[k]` matches `AudioAnalyzer.swift` bit-for-bit!

#### 2.2 Time-Domain Levels & Automatic Gain Control (AGC)
Computed on the **unwindowed** 2048-sample buffer `samples`:
- `raw_rms = sqrt((1 / 2048) * sum(samples[i]^2))`
- `raw_peak = max_i(|samples[i]|)`
- `noise_gate = 0.002` (~`-54 dBFS`)
- `is_audible = raw_peak >= 0.002`
- `agc_release = exp(-hop_duration / 2.2)` (2.2-second slow release)
- Initial / reset state: `agc_envelope = 0.08`
- Envelope update:
  - If `is_audible`: `agc_envelope = max(raw_peak, agc_envelope * agc_release)`
  - Else: `agc_envelope = max(0.04, agc_envelope * agc_release)`
- Gain & normalized levels:
  - `agc_gain = is_audible ? min(14.0, 0.85 / max(0.04, agc_envelope)) : 0.0`
  - `rms = is_audible ? clamp01(clamp01(raw_rms * agc_gain * 1.45).powf(0.90)) : 0.0`
  - `peak = is_audible ? clamp01(raw_peak * agc_gain) : 0.0`

#### 2.3 Spectral Flux & Ratio Onset Detection
- Half-wave rectified positive spectral flux across bins `k = 1..1023`:
  - `flux = sum_{k=1}^{1023} max(0.0, mag[k] - prev_mag[k])`
- Moving baseline over the last `FLUX_BASELINE_WINDOW = 8` hops:
  - `baseline = average(flux_history[0..flux_history_count])` (0 if empty)
  - `onset_flux = max(0.0, flux - baseline * 1.25)`
  - Push `flux` into circular `flux_history[8]` *after* computing `onset_flux`.
- Scaled features:
  - `scaled_flux = is_audible ? clamp01(flux * max(2.5, agc_gain * 3.8)) : 0.0`
  - `onset_ratio = onset_flux / max(0.0035, baseline)`
  - `scaled_transient = is_audible ? clamp01(max(onset_flux * agc_gain * 9.0, onset_ratio * 0.55)) : 0.0`

#### 2.4 Three-Band Energy (`bass`, `mid`, `treble`)
Define L2 / Parseval band magnitude for frequency range `[low_hz, high_hz]`:
- `a = max(1, floor(low_hz * 2048.0 / sample_rate))`
- `b = min(1023, floor(high_hz * 2048.0 / sample_rate))`
- `band_energy(low, high) = (b >= a) ? sqrt(sum_{k=a}^{b} mag[k]^2) : 0.0`

Using `spectral_scale = agc_gain * 3.1`:
| Feature | Frequency Range | Perceptual Scaling |
| --- | --- | --- |
| `bass` | `30 Hz – 250 Hz` | `clamp01(band_energy * spectral_scale * 1.05)` |
| `mid` | `250 Hz – 4,000 Hz` | `clamp01(band_energy * spectral_scale * 1.55)` |
| `treble` | `4,000 Hz – min(18,000 Hz, sample_rate / 2)` | `clamp01(band_energy * spectral_scale * 2.60)` |

*(All three are `0.0` when `!is_audible`.)*

#### 2.5 32-Band Logarithmic RTA Spectrum (`bands[0..31]`)
For `band` in `0..31` (spanning `30 Hz` to `18,000 Hz`, ratio `600 = 18000 / 30`):
- `low_hz = 30.0 * 600.0^(band / 32.0)`
- `high_hz = 30.0 * 600.0^((band + 1) / 32.0)`
- `lo = max(1, floor(low_hz * 2048.0 / sample_rate))`
- `hi = min(1023, max(lo, floor(high_hz * 2048.0 / sample_rate)))`
- If `is_audible && hi >= lo`:
  - `l2 = sqrt(sum_{k=lo}^{hi} mag[k]^2)`
  - `tilt = 1.0 + 2.2 * (band / 31.0)`
  - `scaled = clamp01(l2 * spectral_scale * tilt * 1.15)`
  - `bands[band] = scaled.powf(0.65)`
- Else: `bands[band] = 0.0`

#### 2.6 Hop-Duration-Compensated Attack/Release Smoothing
So smoothing feels identical at `44.1 kHz`, `48 kHz`, or `96 kHz`:
- `attack_alpha = 1.0 - exp(-hop_duration / 0.012)` (`12 ms` attack)
- `release_alpha = 1.0 - exp(-hop_duration / 0.16)` (`160 ms` release)
- `transient_attack = 1.0 - exp(-hop_duration / 0.007)` (`7 ms` attack)
- `transient_release = 1.0 - exp(-hop_duration / 0.09)` (`90 ms` release)
- Apply `attack_alpha` / `release_alpha` to `rms`, `peak`, `bass`, `mid`, `treble`, `flux`, and all 32 `bands[0..31]`.
- Apply `transient_attack` / `transient_release` to `transient`.
- Exponential smoothing rule: `state += (target - state) * (target > state ? attack : release)`.

---

## 3. Stereo Waveform AGC (`MetalRenderer.autoGainNormalize`)

### Executive Summary
In addition to frequency bands, wave modes like `Waveform`, `Dots`, `Lissajous`, and `Filled Ribbon` draw the live 320-sample stereo audio shape directly. Without gain normalization, normal `-18 dBFS` music produces a tiny flat squiggle across the middle of the screen. Before uploading the 320-sample buffer to the GPU each frame, the renderer applies a dedicated peak-following AGC with smooth `tanh` soft clipping so quiet tracks fill the screen cleanly while sudden loud hits never clip into harsh flat tops.

### Exact Formula
Executed once per display frame with `clamped_dt = clamp(dt, 1/240, 0.05)`:
- `frame_peak = max_{i=0..319}(max(|left[i]|, |right[i]|))`
- `release = exp(-clamped_dt / 1.4)` (`1.4 s` release)
- `noise_gate = 0.0018` (~`-55 dBFS`)
- Initial state: `waveform_peak_envelope = 0.12`
- If `frame_peak < noise_gate`:
  - `waveform_peak_envelope = max(0.04, waveform_peak_envelope * release)`
  - Output an all-zero stereo waveform (preserving metadata `sample_rate`, `host_time`, `sequence`, `discontinuity_sequence`).
- Else:
  - `waveform_peak_envelope = max(frame_peak, waveform_peak_envelope * release)`
  - `gain = min(14.0, 0.86 / max(0.04, waveform_peak_envelope))`
  - For `i` in `0..319`:
    - `out.left[i] = tanh(in.left[i] * gain)`
    - `out.right[i] = tanh(in.right[i] * gain)`

---

## 4. Audio Feature Mapping & `Audio Influence` Scaling

### Executive Summary
Every preset carries an `AudioMapping` multiplier (default `1.0` per feature) and a global **Audio Influence** slider (`0.0` to `1.0`). Multiplying every audio feature and waveform sample by `audio_influence` lets the user smoothly blend between a calm, self-animating ambient visualizer (`0%`) and full high-contrast music reactivity (`100%`).

### Exact Rule
When constructing GPU uniforms and stepping `WaveSimulationState`:
- `influence = clamp01(parameters.audio_influence)`
- For each of the 7 features `f ∈ {rms, peak, bass, mid, treble, flux, transient}`:
  - `uniform.f = clamp01(feature.f * mapping.f * influence)`
- Inside `waveKernel`, stereo samples are scaled by `influence`: `left = sample_wave(L, x) * influence`, `right = sample_wave(R, x) * influence`.
