use realfft::{RealFftPlanner, RealToComplex};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::Duration;

pub trait AudioAnalyzerSampleSource: Send + Sync {
    fn read_samples(&self, dst: &mut [f32]) -> usize;
    fn analyzer_discontinuity_sequence(&self) -> u64;
    fn analyzer_sample_rate(&self) -> f64;
    fn analyzer_host_time(&self) -> u64;
    fn analyzer_backlog(&self) -> usize;
    fn analyzer_dropped_samples(&self) -> u64;
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct AudioFeatureFrame {
    pub sequence: u64,
    pub host_time: u64,
    pub sample_rate: f64,
    pub bands: [f32; 32],
    pub rms: f32,
    pub peak: f32,
    pub bass: f32,
    pub mid: f32,
    pub treble: f32,
    pub flux: f32,
    pub transient: f32,
}

impl Default for AudioFeatureFrame {
    fn default() -> Self {
        Self::zero()
    }
}

impl AudioFeatureFrame {
    pub const fn zero() -> Self {
        Self {
            sequence: 0,
            host_time: 0,
            sample_rate: 48_000.0,
            bands: [0.0; 32],
            rms: 0.0,
            peak: 0.0,
            bass: 0.0,
            mid: 0.0,
            treble: 0.0,
            flux: 0.0,
            transient: 0.0,
        }
    }
}

pub struct AudioFeatureSnapshotStore {
    state: Mutex<AudioFeatureFrame>,
}

impl Default for AudioFeatureSnapshotStore {
    fn default() -> Self {
        Self::new()
    }
}

impl AudioFeatureSnapshotStore {
    pub fn new() -> Self {
        Self {
            state: Mutex::new(AudioFeatureFrame::zero()),
        }
    }

    pub fn publish(&self, frame: AudioFeatureFrame) {
        if let Ok(mut guard) = self.state.lock() {
            *guard = frame;
        }
    }

    pub fn copy(&self) -> AudioFeatureFrame {
        self.state
            .lock()
            .map(|g| *g)
            .unwrap_or_else(|_| AudioFeatureFrame::zero())
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct AudioAnalyzerMetrics {
    pub latency_seconds: f64,
    pub dropped_samples: u64,
    pub current_level: f32,
    pub discontinuity_sequence: u64,
    pub sample_rate: f64,
    pub host_time: u64,
    pub backlog_samples: usize,
}

struct AnalyzerEngine {
    fft: Arc<dyn RealToComplex<f32>>,
    scratch: Vec<realfft::num_complex::Complex<f32>>,
    samples: Vec<f32>,
    read_buffer: Vec<f32>,
    windowed_buffer: Vec<f32>,
    window: Vec<f32>,
    spectrum: Vec<realfft::num_complex::Complex<f32>>,
    magnitudes: Vec<f32>,
    previous_magnitudes: Vec<f32>,
    bands: [f32; 32],
    smoothed_bands: [f32; 32],
    flux_history: [f32; AudioAnalyzer::FLUX_BASELINE_WINDOW],
    flux_history_index: usize,
    flux_history_count: usize,
    sample_rate: f64,
    sequence: u64,
    sample_cursor: usize,
    agc_envelope: f32,
    last_discontinuity_sequence: u64,
    smoothed: [f32; 7],
    snapshots: Arc<AudioFeatureSnapshotStore>,
    metrics: Arc<Mutex<AudioAnalyzerMetrics>>,
}

impl AnalyzerEngine {
    fn new(
        snapshots: Arc<AudioFeatureSnapshotStore>,
        metrics: Arc<Mutex<AudioAnalyzerMetrics>>,
    ) -> Self {
        let mut planner = RealFftPlanner::<f32>::new();
        let fft = planner.plan_fft_forward(AudioAnalyzer::FFT_SIZE);
        let scratch = fft.make_scratch_vec();
        let spectrum = fft.make_output_vec();
        let mut window = vec![0.0_f32; AudioAnalyzer::FFT_SIZE];
        let n = AudioAnalyzer::FFT_SIZE as f64;
        for (i, w) in window.iter_mut().enumerate() {
            *w = (0.5 * (1.0 - (2.0 * std::f64::consts::PI * (i as f64) / n).cos())) as f32;
        }
        Self {
            fft,
            scratch,
            samples: vec![0.0; AudioAnalyzer::FFT_SIZE],
            read_buffer: vec![0.0; AudioAnalyzer::FFT_SIZE],
            windowed_buffer: vec![0.0; AudioAnalyzer::FFT_SIZE],
            window,
            spectrum,
            magnitudes: vec![0.0; AudioAnalyzer::FFT_SIZE / 2],
            previous_magnitudes: vec![0.0; AudioAnalyzer::FFT_SIZE / 2],
            bands: [0.0; 32],
            smoothed_bands: [0.0; 32],
            flux_history: [0.0; AudioAnalyzer::FLUX_BASELINE_WINDOW],
            flux_history_index: 0,
            flux_history_count: 0,
            sample_rate: 48_000.0,
            sequence: 0,
            sample_cursor: 0,
            agc_envelope: 0.08,
            last_discontinuity_sequence: 0,
            smoothed: [0.0; 7],
            snapshots,
            metrics,
        }
    }

    fn reset_state(&mut self, discontinuity_sequence: u64) {
        self.last_discontinuity_sequence = discontinuity_sequence;
        self.sample_cursor = 0;
        self.samples.fill(0.0);
        self.windowed_buffer.fill(0.0);
        self.magnitudes.fill(0.0);
        self.previous_magnitudes.fill(0.0);
        self.bands.fill(0.0);
        self.smoothed_bands.fill(0.0);
        self.smoothed.fill(0.0);
        self.flux_history.fill(0.0);
        self.flux_history_index = 0;
        self.flux_history_count = 0;
        self.agc_envelope = 0.08;
        self.snapshots.publish(AudioFeatureFrame::zero());
    }

    fn ingest(&mut self, input: &[f32], rate: f64, host_time: u64) {
        if !rate.is_finite() || rate <= 0.0 {
            return;
        }
        if (rate - self.sample_rate).abs() > f64::EPSILON {
            self.reset_state(self.last_discontinuity_sequence);
            self.sample_rate = rate;
        }

        for &val in input {
            self.samples[self.sample_cursor] = if val.is_finite() { val } else { 0.0 };
            self.sample_cursor += 1;
            if self.sample_cursor == AudioAnalyzer::FFT_SIZE {
                self.analyze(host_time);
                self.samples
                    .copy_within(AudioAnalyzer::HOP_SIZE..AudioAnalyzer::FFT_SIZE, 0);
                self.sample_cursor = AudioAnalyzer::HOP_SIZE;
            }
        }
    }

    fn analyze(&mut self, host_time: u64) {
        let mut sum_sq = 0.0_f64;
        let mut raw_peak = 0.0_f32;
        for &s in &self.samples {
            sum_sq += (s as f64) * (s as f64);
            let a = s.abs();
            if a > raw_peak {
                raw_peak = a;
            }
        }
        let raw_rms = (sum_sq / AudioAnalyzer::FFT_SIZE as f64).sqrt() as f32;

        let hop_duration = (AudioAnalyzer::HOP_SIZE as f64) / self.sample_rate.max(1.0);
        let agc_release = (-hop_duration / 2.2).exp() as f32;
        let noise_gate = 0.002_f32;
        let is_audible = raw_peak >= noise_gate;
        if is_audible {
            self.agc_envelope = raw_peak.max(self.agc_envelope * agc_release);
        } else {
            self.agc_envelope = 0.04_f32.max(self.agc_envelope * agc_release);
        }
        let agc_gain = if is_audible {
            (0.85 / self.agc_envelope.max(0.04)).min(14.0)
        } else {
            0.0
        };

        let rms = if is_audible {
            clamp01(clamp01(raw_rms * agc_gain * 1.45).powf(0.90))
        } else {
            0.0
        };
        let peak = if is_audible {
            clamp01(raw_peak * agc_gain)
        } else {
            0.0
        };

        for i in 0..AudioAnalyzer::FFT_SIZE {
            self.windowed_buffer[i] = self.samples[i] * self.window[i];
        }

        let _ = self
            .fft
            .process_with_scratch(&mut self.windowed_buffer, &mut self.spectrum, &mut self.scratch);

        // `realfft` produces 1x unnormalized DFT magnitude; Apple `vDSP` produces 2x.
        // Multiply by `2.0 / FFT_SIZE` so every spectral scaling constant matches SPEC-DSP.md exactly.
        let scale = 2.0 / (AudioAnalyzer::FFT_SIZE as f32);
        for (i, c) in self
            .spectrum
            .iter()
            .take(AudioAnalyzer::FFT_SIZE / 2)
            .enumerate()
        {
            self.magnitudes[i] = (c.re * c.re + c.im * c.im).max(0.0).sqrt() * scale;
        }

        let mut flux = 0.0_f32;
        for i in 1..self.magnitudes.len() {
            let delta = self.magnitudes[i] - self.previous_magnitudes[i];
            if delta > 0.0 {
                flux += delta;
            }
        }

        let baseline = if self.flux_history_count > 0 {
            let sum: f32 = self.flux_history[..self.flux_history_count].iter().sum();
            sum / (self.flux_history_count as f32)
        } else {
            0.0
        };
        let onset_flux = (flux - baseline * 1.25).max(0.0);
        self.flux_history[self.flux_history_index] = flux;
        self.flux_history_index = (self.flux_history_index + 1) % AudioAnalyzer::FLUX_BASELINE_WINDOW;
        if self.flux_history_count < AudioAnalyzer::FLUX_BASELINE_WINDOW {
            self.flux_history_count += 1;
        }

        let spectral_scale = agc_gain * 3.1;
        let bin_count = self.magnitudes.len();
        for band in 0..32 {
            let low_hz = 30.0 * 600.0_f64.powf(band as f64 / 32.0);
            let high_hz = 30.0 * 600.0_f64.powf((band + 1) as f64 / 32.0);
            let lo = (low_hz * (AudioAnalyzer::FFT_SIZE as f64) / self.sample_rate)
                .floor()
                .max(1.0) as usize;
            let hi = ((high_hz * (AudioAnalyzer::FFT_SIZE as f64) / self.sample_rate).floor()
                as usize)
                .max(lo)
                .min(bin_count - 1);
            if is_audible && hi >= lo {
                let mut sum_squares = 0.0_f32;
                for &m in &self.magnitudes[lo..=hi] {
                    sum_squares += m * m;
                }
                let l2 = sum_squares.sqrt();
                let tilt = 1.0 + 2.2 * (band as f32 / 31.0);
                let scaled = clamp01(l2 * spectral_scale * tilt * 1.15);
                self.bands[band] = scaled.powf(0.65);
            } else {
                self.bands[band] = 0.0;
            }
        }

        self.previous_magnitudes.copy_from_slice(&self.magnitudes);

        let raw_bass = band_energy(&self.magnitudes, self.sample_rate, 30.0, 250.0);
        let raw_mid = band_energy(&self.magnitudes, self.sample_rate, 250.0, 4_000.0);
        let raw_treble = band_energy(
            &self.magnitudes,
            self.sample_rate,
            4_000.0,
            18_000.0_f64.min(self.sample_rate * 0.5),
        );

        let bass = if is_audible {
            clamp01(raw_bass * spectral_scale * 1.05)
        } else {
            0.0
        };
        let mid = if is_audible {
            clamp01(raw_mid * spectral_scale * 1.55)
        } else {
            0.0
        };
        let treble = if is_audible {
            clamp01(raw_treble * spectral_scale * 2.60)
        } else {
            0.0
        };

        let scaled_flux = if is_audible {
            clamp01(flux * (agc_gain * 3.8).max(2.5))
        } else {
            0.0
        };
        let onset_ratio = onset_flux / baseline.max(0.0035);
        let scaled_transient = if is_audible {
            clamp01((onset_flux * agc_gain * 9.0).max(onset_ratio * 0.55))
        } else {
            0.0
        };

        let raw_values = [rms, peak, bass, mid, treble, scaled_flux, scaled_transient];
        let attack_alpha = (1.0 - (-hop_duration / 0.012).exp()) as f32;
        let release_alpha = (1.0 - (-hop_duration / 0.16).exp()) as f32;
        let transient_attack = (1.0 - (-hop_duration / 0.007).exp()) as f32;
        let transient_release = (1.0 - (-hop_duration / 0.09).exp()) as f32;

        for idx in 0..6 {
            let target = raw_values[idx];
            let alpha = if target > self.smoothed[idx] {
                attack_alpha
            } else {
                release_alpha
            };
            self.smoothed[idx] += (target - self.smoothed[idx]) * alpha;
        }
        {
            let target = raw_values[6];
            let alpha = if target > self.smoothed[6] {
                transient_attack
            } else {
                transient_release
            };
            self.smoothed[6] += (target - self.smoothed[6]) * alpha;
        }

        for i in 0..32 {
            let target = self.bands[i];
            let alpha = if target > self.smoothed_bands[i] {
                attack_alpha
            } else {
                release_alpha
            };
            self.smoothed_bands[i] += (target - self.smoothed_bands[i]) * alpha;
        }

        let mut out_bands = [0.0_f32; 32];
        for i in 0..32 {
            out_bands[i] = clamp01(self.smoothed_bands[i]);
        }

        self.sequence = self.sequence.wrapping_add(1);
        self.snapshots.publish(AudioFeatureFrame {
            sequence: self.sequence,
            host_time,
            sample_rate: self.sample_rate,
            bands: out_bands,
            rms: self.smoothed[0],
            peak: self.smoothed[1],
            bass: self.smoothed[2],
            mid: self.smoothed[3],
            treble: self.smoothed[4],
            flux: self.smoothed[5],
            transient: self.smoothed[6],
        });

        if let Ok(mut m) = self.metrics.lock() {
            m.current_level = self.smoothed[0];
            m.sample_rate = self.sample_rate;
            m.host_time = host_time;
            m.latency_seconds =
                (AudioAnalyzer::FFT_SIZE + m.backlog_samples) as f64 / self.sample_rate.max(1.0);
        }
    }
}

fn band_energy(values: &[f32], sample_rate: f64, low: f64, high: f64) -> f32 {
    let a = (low * (AudioAnalyzer::FFT_SIZE as f64) / sample_rate)
        .floor()
        .max(1.0) as usize;
    let b = ((high * (AudioAnalyzer::FFT_SIZE as f64) / sample_rate).floor() as usize)
        .min(values.len().saturating_sub(1));
    if b < a {
        return 0.0;
    }
    let mut sum_sq = 0.0_f32;
    for &v in &values[a..=b] {
        sum_sq += v * v;
    }
    sum_sq.sqrt()
}

fn clamp01(x: f32) -> f32 {
    if x.is_finite() {
        x.clamp(0.0, 1.0)
    } else {
        0.0
    }
}

pub struct AudioAnalyzer {
    pub snapshots: Arc<AudioFeatureSnapshotStore>,
    source: Option<Arc<dyn AudioAnalyzerSampleSource>>,
    metrics: Arc<Mutex<AudioAnalyzerMetrics>>,
    engine: Arc<Mutex<AnalyzerEngine>>,
    is_running_flag: Arc<AtomicBool>,
    loop_generation: Arc<AtomicU64>,
    pending_reset_generation: Arc<AtomicU64>,
    pending_reset_sequence: Arc<AtomicU64>,
    observed_reset_generation: Arc<AtomicU64>,
    worker: Mutex<Option<JoinHandle<()>>>,
}

impl AudioAnalyzer {
    pub const FFT_SIZE: usize = 2048;
    pub const HOP_SIZE: usize = 1024;
    pub const FLUX_BASELINE_WINDOW: usize = 8;

    pub fn new(source: Option<Arc<dyn AudioAnalyzerSampleSource>>) -> Self {
        let snapshots = Arc::new(AudioFeatureSnapshotStore::new());
        let metrics = Arc::new(Mutex::new(AudioAnalyzerMetrics::default()));
        let engine = Arc::new(Mutex::new(AnalyzerEngine::new(
            Arc::clone(&snapshots),
            Arc::clone(&metrics),
        )));
        Self {
            snapshots,
            source,
            metrics,
            engine,
            is_running_flag: Arc::new(AtomicBool::new(false)),
            loop_generation: Arc::new(AtomicU64::new(0)),
            pending_reset_generation: Arc::new(AtomicU64::new(0)),
            pending_reset_sequence: Arc::new(AtomicU64::new(0)),
            observed_reset_generation: Arc::new(AtomicU64::new(0)),
            worker: Mutex::new(None),
        }
    }

    pub fn is_running(&self) -> bool {
        self.is_running_flag.load(Ordering::Acquire)
    }

    pub fn latest_metrics(&self) -> AudioAnalyzerMetrics {
        self.metrics.lock().map(|g| *g).unwrap_or_default()
    }

    pub fn start(&self) {
        let Some(source) = self.source.as_ref().map(Arc::clone) else {
            return;
        };
        if self
            .is_running_flag
            .compare_exchange(false, true, Ordering::AcqRel, Ordering::Acquire)
            .is_err()
        {
            return;
        }
        let generation = self.loop_generation.fetch_add(1, Ordering::AcqRel) + 1;
        let running = Arc::clone(&self.is_running_flag);
        let loop_gen = Arc::clone(&self.loop_generation);
        let engine = Arc::clone(&self.engine);
        let metrics = Arc::clone(&self.metrics);
        let pend_gen = Arc::clone(&self.pending_reset_generation);
        let pend_seq = Arc::clone(&self.pending_reset_sequence);
        let obs_gen = Arc::clone(&self.observed_reset_generation);

        let handle = thread::Builder::new()
            .name("myekraken-audio-analyzer".into())
            .spawn(move || {
                while running.load(Ordering::Acquire)
                    && loop_gen.load(Ordering::Acquire) == generation
                {
                    let mut drained = false;
                    {
                        if let Ok(mut eng) = engine.lock() {
                            let req_gen = pend_gen.load(Ordering::Acquire);
                            if req_gen != obs_gen.load(Ordering::Acquire) {
                                obs_gen.store(req_gen, Ordering::Release);
                                eng.reset_state(pend_seq.load(Ordering::Acquire));
                            }

                            let disc = source.analyzer_discontinuity_sequence();
                            if disc != eng.last_discontinuity_sequence {
                                eng.reset_state(disc);
                            }

                            let rate = source.analyzer_sample_rate();
                            let host = source.analyzer_host_time();
                            let backlog = source.analyzer_backlog();
                            let dropped = source.analyzer_dropped_samples();
                            if let Ok(mut m) = metrics.lock() {
                                m.dropped_samples = dropped;
                                m.backlog_samples = backlog;
                                m.discontinuity_sequence = eng.last_discontinuity_sequence;
                                m.sample_rate = rate;
                                m.host_time = host;
                                m.latency_seconds =
                                    (Self::FFT_SIZE + backlog) as f64 / rate.max(1.0);
                            }

                            let mut chunks = 0;
                            while chunks < 4
                                && running.load(Ordering::Acquire)
                                && loop_gen.load(Ordering::Acquire) == generation
                            {
                                let c_disc = source.analyzer_discontinuity_sequence();
                                if c_disc != eng.last_discontinuity_sequence {
                                    eng.reset_state(c_disc);
                                }
                                let mut local_buf = std::mem::take(&mut eng.read_buffer);
                                let count = source.read_samples(&mut local_buf);
                                if count > 0 {
                                    let post_disc = source.analyzer_discontinuity_sequence();
                                    if post_disc != eng.last_discontinuity_sequence {
                                        eng.reset_state(post_disc);
                                    }
                                    let c_rate = source.analyzer_sample_rate();
                                    let c_host = source.analyzer_host_time();
                                    let c_backlog = source.analyzer_backlog();
                                    let c_dropped = source.analyzer_dropped_samples();
                                    if let Ok(mut m) = metrics.lock() {
                                        m.dropped_samples = c_dropped;
                                        m.backlog_samples = c_backlog;
                                        m.discontinuity_sequence = eng.last_discontinuity_sequence;
                                        m.sample_rate = c_rate;
                                        m.host_time = c_host;
                                        m.latency_seconds =
                                            (Self::FFT_SIZE + c_backlog) as f64 / c_rate.max(1.0);
                                    }
                                    eng.ingest(&local_buf[..count], c_rate, c_host);
                                    eng.read_buffer = local_buf;
                                    chunks += 1;
                                } else {
                                    eng.read_buffer = local_buf;
                                    drained = true;
                                    break;
                                }
                            }
                        }
                    }
                    if drained {
                        thread::sleep(Duration::from_millis(2));
                    }
                }
            })
            .ok();

        if let Ok(mut guard) = self.worker.lock() {
            *guard = handle;
        }
    }

    pub fn stop(&self) {
        self.is_running_flag.store(false, Ordering::Release);
        self.loop_generation.fetch_add(1, Ordering::AcqRel);
        if let Ok(mut guard) = self.worker.lock() {
            if let Some(handle) = guard.take() {
                let _ = handle.join();
            }
        }
    }

    pub fn reset(&self, discontinuity_sequence: u64) {
        self.pending_reset_sequence
            .store(discontinuity_sequence, Ordering::Release);
        let reset_gen = self.pending_reset_generation.fetch_add(1, Ordering::AcqRel) + 1;
        if let Ok(mut eng) = self.engine.lock() {
            self.observed_reset_generation
                .store(reset_gen, Ordering::Release);
            eng.reset_state(discontinuity_sequence);
        }
    }

    /// Synchronous test helper matching Swift `AudioAnalyzer.append`.
    pub fn append(&self, input: &[f32], sample_rate: f64, host_time: u64) {
        if let Ok(mut eng) = self.engine.lock() {
            let req_gen = self.pending_reset_generation.load(Ordering::Acquire);
            if req_gen != self.observed_reset_generation.load(Ordering::Acquire) {
                self.observed_reset_generation
                    .store(req_gen, Ordering::Release);
                eng.reset_state(self.pending_reset_sequence.load(Ordering::Acquire));
            }
            eng.ingest(input, sample_rate, host_time);
        }
    }
}

impl Drop for AudioAnalyzer {
    fn drop(&mut self) {
        self.stop();
    }
}
