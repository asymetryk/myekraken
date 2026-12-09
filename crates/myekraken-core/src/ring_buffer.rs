use crate::analyzer::AudioAnalyzerSampleSource;
use crate::shader_types::{SHADER_WAVEFORM_SAMPLES, ShaderWaveformBuffer};
use std::cell::UnsafeCell;
use std::sync::atomic::{AtomicU32, AtomicU64, AtomicUsize, Ordering, fence};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AudioDiscontinuityReason {
    SourceChanged,
    SampleRateChanged,
    Stopped,
    Overflow,
}

pub trait RealtimeSampleSink: Send + Sync {
    fn write_stereo(
        &self,
        left: &[f32],
        right: Option<&[f32]>,
        sample_rate: f64,
        host_time: u64,
    );
}

pub trait AudioDiscontinuitySink: Send + Sync {
    fn reset(&self, reason: AudioDiscontinuityReason);
}

/// Strictly single-producer / single-consumer lock-free mono ring buffer with drop-newest overflow
/// and monotonic CAS-max `discard_floor` for wait-free producer resets.
pub struct AudioRingBuffer {
    storage: Box<[AtomicU32]>,
    capacity: usize,
    write_counter: AtomicU64,
    read_counter: AtomicU64,
    discard_floor: AtomicU64,
    dropped_counter: AtomicU64,
    discontinuity_counter: AtomicU64,
    sample_rate_bits: AtomicU64,
    host_time_counter: AtomicU64,
}

impl AudioRingBuffer {
    pub fn new(capacity: usize) -> Self {
        let cap = capacity.max(1);
        let mut vec = Vec::with_capacity(cap);
        for _ in 0..cap {
            vec.push(AtomicU32::new(0));
        }
        Self {
            storage: vec.into_boxed_slice(),
            capacity: cap,
            write_counter: AtomicU64::new(0),
            read_counter: AtomicU64::new(0),
            discard_floor: AtomicU64::new(0),
            dropped_counter: AtomicU64::new(0),
            discontinuity_counter: AtomicU64::new(0),
            sample_rate_bits: AtomicU64::new(48_000.0_f64.to_bits()),
            host_time_counter: AtomicU64::new(0),
        }
    }

    pub fn capacity(&self) -> usize {
        self.capacity
    }

    pub fn dropped_samples(&self) -> u64 {
        self.dropped_counter.load(Ordering::Acquire)
    }

    pub fn available_count(&self) -> usize {
        let w = self.write_counter.load(Ordering::Acquire);
        let r = self
            .read_counter
            .load(Ordering::Acquire)
            .max(self.discard_floor.load(Ordering::Acquire));
        w.saturating_sub(r) as usize
    }

    fn advance_discard_floor(&self, target: u64) {
        let mut current = self.discard_floor.load(Ordering::Acquire);
        while target > current {
            match self.discard_floor.compare_exchange(
                current,
                target,
                Ordering::AcqRel,
                Ordering::Acquire,
            ) {
                Ok(_) => return,
                Err(observed) => current = observed,
            }
        }
    }

    pub fn reset(&self) {
        let w = self.write_counter.load(Ordering::Acquire);
        self.advance_discard_floor(w);
        self.discontinuity_counter.fetch_add(1, Ordering::AcqRel);
    }

    /// Producer-only write. Uses drop-newest policy on overflow.
    pub fn write_mono(&self, input: &[f32], sample_rate: f64, host_time: u64) {
        if input.is_empty() {
            return;
        }
        if sample_rate.is_finite() && sample_rate > 0.0 {
            let new_bits = sample_rate.to_bits();
            let prev_bits = self.sample_rate_bits.swap(new_bits, Ordering::AcqRel);
            if prev_bits != new_bits && self.write_counter.load(Ordering::Relaxed) > 0 {
                let w = self.write_counter.load(Ordering::Acquire);
                self.advance_discard_floor(w);
                self.discontinuity_counter.fetch_add(1, Ordering::AcqRel);
            }
        }
        self.host_time_counter.store(host_time, Ordering::Release);

        let w = self.write_counter.load(Ordering::Relaxed);
        let r = self
            .read_counter
            .load(Ordering::Acquire)
            .max(self.discard_floor.load(Ordering::Acquire));
        let unread = w.saturating_sub(r) as usize;
        let free = self.capacity.saturating_sub(unread);
        let writable = input.len().min(free);

        for (i, &sample) in input.iter().take(writable).enumerate() {
            let clean = if sample.is_finite() { sample } else { 0.0 };
            let idx = ((w + i as u64) as usize) % self.capacity;
            self.storage[idx].store(clean.to_bits(), Ordering::Relaxed);
        }

        if writable > 0 {
            self.write_counter
                .store(w + writable as u64, Ordering::Release);
        }
        if writable < input.len() {
            self.dropped_counter
                .fetch_add((input.len() - writable) as u64, Ordering::AcqRel);
            self.discontinuity_counter.fetch_add(1, Ordering::AcqRel);
        }
    }

    /// Consumer-only read into preallocated slice.
    pub fn read_into(&self, dst: &mut [f32]) -> usize {
        let w = self.write_counter.load(Ordering::Acquire);
        let r = self
            .read_counter
            .load(Ordering::Relaxed)
            .max(self.discard_floor.load(Ordering::Acquire));
        let available = w.saturating_sub(r) as usize;
        let to_read = available.min(dst.len());
        if to_read == 0 {
            if r != self.read_counter.load(Ordering::Relaxed) {
                self.read_counter.store(r, Ordering::Release);
            }
            return 0;
        }
        for (i, slot) in dst.iter_mut().take(to_read).enumerate() {
            let idx = ((r + i as u64) as usize) % self.capacity;
            *slot = f32::from_bits(self.storage[idx].load(Ordering::Relaxed));
        }
        self.read_counter
            .store(r + to_read as u64, Ordering::Release);
        to_read
    }

    pub fn read_vec(&self, max_count: usize) -> Vec<f32> {
        let mut buf = vec![0.0_f32; max_count];
        let n = self.read_into(&mut buf);
        buf.truncate(n);
        buf
    }
}

impl AudioAnalyzerSampleSource for AudioRingBuffer {
    fn read_samples(&self, dst: &mut [f32]) -> usize {
        self.read_into(dst)
    }
    fn analyzer_discontinuity_sequence(&self) -> u64 {
        self.discontinuity_counter.load(Ordering::Acquire)
    }
    fn analyzer_sample_rate(&self) -> f64 {
        f64::from_bits(self.sample_rate_bits.load(Ordering::Acquire))
    }
    fn analyzer_host_time(&self) -> u64 {
        self.host_time_counter.load(Ordering::Acquire)
    }
    fn analyzer_backlog(&self) -> usize {
        self.available_count()
    }
    fn analyzer_dropped_samples(&self) -> u64 {
        self.dropped_samples()
    }
}

#[derive(Clone, Copy, Debug)]
pub struct StereoWaveformFrame {
    pub buffer: ShaderWaveformBuffer,
    pub sample_rate: f64,
    pub host_time: u64,
    pub sequence: u64,
    pub discontinuity_sequence: u64,
}

impl Default for StereoWaveformFrame {
    fn default() -> Self {
        Self {
            buffer: ShaderWaveformBuffer::default(),
            sample_rate: 48_000.0,
            host_time: 0,
            sequence: 0,
            discontinuity_sequence: 0,
        }
    }
}

impl StereoWaveformFrame {
    pub const SAMPLE_COUNT: usize = SHADER_WAVEFORM_SAMPLES;

    pub fn left_sample(&self, index: usize) -> f32 {
        self.buffer
            .left
            .get(index.min(Self::SAMPLE_COUNT - 1))
            .copied()
            .unwrap_or(0.0)
    }

    pub fn right_sample(&self, index: usize) -> f32 {
        self.buffer
            .right
            .get(index.min(Self::SAMPLE_COUNT - 1))
            .copied()
            .unwrap_or(0.0)
    }
}

const SLOT_STRIDE: usize = SHADER_WAVEFORM_SAMPLES * 2 + 5;
const TOTAL_WORDS: usize = SLOT_STRIDE * 2;

/// Double-buffered seqlock waveform store with ARM64-safe acquire/release fences and
/// monotonic CAS-max invalidation on `clear`.
pub struct StereoWaveformSnapshotStore {
    words: Box<[AtomicU64]>,
    published: AtomicUsize,
    min_valid_discontinuity: AtomicU64,
}

impl Default for StereoWaveformSnapshotStore {
    fn default() -> Self {
        Self::new()
    }
}

impl StereoWaveformSnapshotStore {
    pub fn new() -> Self {
        let mut vec = Vec::with_capacity(TOTAL_WORDS);
        for _ in 0..TOTAL_WORDS {
            vec.push(AtomicU64::new(0));
        }
        vec[0].store(2, Ordering::Release);
        Self {
            words: vec.into_boxed_slice(),
            published: AtomicUsize::new(0),
            min_valid_discontinuity: AtomicU64::new(0),
        }
    }

    /// Monotonically invalidates stale snapshots without touching producer slots.
    pub fn clear(&self, min_discontinuity: u64) {
        let mut current = self.min_valid_discontinuity.load(Ordering::Acquire);
        while min_discontinuity > current {
            match self.min_valid_discontinuity.compare_exchange(
                current,
                min_discontinuity,
                Ordering::AcqRel,
                Ordering::Acquire,
            ) {
                Ok(_) => return,
                Err(observed) => current = observed,
            }
        }
    }

    pub fn publish(
        &self,
        left: &[f32; SHADER_WAVEFORM_SAMPLES],
        right: &[f32; SHADER_WAVEFORM_SAMPLES],
        sample_rate: f64,
        host_time: u64,
        sequence: u64,
        discontinuity_sequence: u64,
    ) {
        let slot = self.published.load(Ordering::Acquire) ^ 1;
        let base = slot * SLOT_STRIDE;
        let prior = self.words[base].load(Ordering::Relaxed);
        let next_even = (prior & !1).wrapping_add(2);

        // Seqlock entry: odd marker followed by Release fence prevents ARM64 reordering payload stores before it.
        self.words[base].store(next_even.wrapping_sub(1), Ordering::Relaxed);
        fence(Ordering::Release);

        for i in 0..SHADER_WAVEFORM_SAMPLES {
            self.words[base + 1 + i].store(left[i].to_bits() as u64, Ordering::Relaxed);
            self.words[base + 1 + SHADER_WAVEFORM_SAMPLES + i]
                .store(right[i].to_bits() as u64, Ordering::Relaxed);
        }
        let meta = base + 1 + SHADER_WAVEFORM_SAMPLES * 2;
        self.words[meta].store(sample_rate.to_bits(), Ordering::Relaxed);
        self.words[meta + 1].store(host_time, Ordering::Relaxed);
        self.words[meta + 2].store(sequence, Ordering::Relaxed);
        self.words[meta + 3].store(discontinuity_sequence, Ordering::Relaxed);

        self.words[base].store(next_even, Ordering::Release);
        self.published.store(slot, Ordering::Release);
    }

    pub fn copy(&self) -> StereoWaveformFrame {
        let required = self.min_valid_discontinuity.load(Ordering::Acquire);
        let mut result = StereoWaveformFrame::default();
        loop {
            let slot = self.published.load(Ordering::Acquire);
            let base = slot * SLOT_STRIDE;
            let before = self.words[base].load(Ordering::Acquire);
            if before & 1 != 0 {
                std::hint::spin_loop();
                continue;
            }

            for i in 0..SHADER_WAVEFORM_SAMPLES {
                let l_bits = self.words[base + 1 + i].load(Ordering::Relaxed) as u32;
                let r_bits =
                    self.words[base + 1 + SHADER_WAVEFORM_SAMPLES + i].load(Ordering::Relaxed)
                        as u32;
                result.buffer.left[i] = f32::from_bits(l_bits);
                result.buffer.right[i] = f32::from_bits(r_bits);
            }
            let meta = base + 1 + SHADER_WAVEFORM_SAMPLES * 2;
            result.sample_rate = f64::from_bits(self.words[meta].load(Ordering::Relaxed));
            result.host_time = self.words[meta + 1].load(Ordering::Relaxed);
            result.sequence = self.words[meta + 2].load(Ordering::Relaxed);
            result.discontinuity_sequence = self.words[meta + 3].load(Ordering::Relaxed);

            // Seqlock exit: Acquire fence prevents ARM64 reordering payload loads after the closing check.
            fence(Ordering::Acquire);
            let after = self.words[base].load(Ordering::Relaxed);
            if before == after && slot == self.published.load(Ordering::Acquire) {
                if result.discontinuity_sequence < required {
                    return StereoWaveformFrame::default();
                }
                return result;
            }
        }
    }
}

struct ProducerScratch {
    left: [f32; SHADER_WAVEFORM_SAMPLES],
    right: [f32; SHADER_WAVEFORM_SAMPLES],
    analysis_scratch: Vec<f32>,
    observed_reset_generation: u64,
    pending: usize,
    sequence: u64,
}

/// Lock-free dual-lane audio hub accepting stereo Float32 callbacks on the single active audio producer thread.
pub struct RealtimeAudioHub {
    pub analysis_ring: AudioRingBuffer,
    pub waveforms: StereoWaveformSnapshotStore,
    discontinuity_sequence: AtomicU64,
    reset_generation: AtomicU64,
    producer: UnsafeCell<ProducerScratch>,
}

// SAFETY: `producer` is only mutated inside `write_stereo`, which is strictly called by one active audio source at a time
// (enforced by AudioCoordinator lifecycle serialization). All cross-thread communication uses atomics.
unsafe impl Sync for RealtimeAudioHub {}

impl RealtimeAudioHub {
    pub fn new(capacity: usize) -> Self {
        Self {
            analysis_ring: AudioRingBuffer::new(capacity),
            waveforms: StereoWaveformSnapshotStore::new(),
            discontinuity_sequence: AtomicU64::new(0),
            reset_generation: AtomicU64::new(0),
            producer: UnsafeCell::new(ProducerScratch {
                left: [0.0; SHADER_WAVEFORM_SAMPLES],
                right: [0.0; SHADER_WAVEFORM_SAMPLES],
                analysis_scratch: vec![0.0; 8192],
                observed_reset_generation: 0,
                pending: 0,
                sequence: 0,
            }),
        }
    }

    pub fn default_hub() -> Self {
        Self::new(384_000)
    }

    pub fn current_discontinuity_sequence(&self) -> u64 {
        self.discontinuity_sequence.load(Ordering::Acquire)
    }

    pub fn reset_all(&self) {
        self.analysis_ring.reset();
        self.reset_generation.fetch_add(1, Ordering::Release);
        let next_disc = self.discontinuity_sequence.fetch_add(1, Ordering::AcqRel) + 1;
        self.waveforms.clear(next_disc);
    }
}

impl AudioDiscontinuitySink for RealtimeAudioHub {
    fn reset(&self, _reason: AudioDiscontinuityReason) {
        self.reset_all();
    }
}

impl AudioAnalyzerSampleSource for RealtimeAudioHub {
    fn read_samples(&self, dst: &mut [f32]) -> usize {
        self.analysis_ring.read_samples(dst)
    }
    fn analyzer_discontinuity_sequence(&self) -> u64 {
        self.analysis_ring.analyzer_discontinuity_sequence()
    }
    fn analyzer_sample_rate(&self) -> f64 {
        self.analysis_ring.analyzer_sample_rate()
    }
    fn analyzer_host_time(&self) -> u64 {
        self.analysis_ring.analyzer_host_time()
    }
    fn analyzer_backlog(&self) -> usize {
        self.analysis_ring.analyzer_backlog()
    }
    fn analyzer_dropped_samples(&self) -> u64 {
        self.analysis_ring.analyzer_dropped_samples()
    }
}

impl RealtimeSampleSink for RealtimeAudioHub {
    fn write_stereo(
        &self,
        input_left: &[f32],
        input_right: Option<&[f32]>,
        sample_rate: f64,
        host_time: u64,
    ) {
        let frame_count = input_left.len();
        if frame_count == 0 {
            return;
        }

        // SAFETY: Single producer thread at a time per AudioCoordinator contract.
        let scratch = unsafe { &mut *self.producer.get() };

        let cur_reset = self.reset_generation.load(Ordering::Acquire);
        if cur_reset != scratch.observed_reset_generation {
            scratch.observed_reset_generation = cur_reset;
            scratch.pending = 0;
        }

        let mut offset = 0;
        while offset < frame_count {
            let count = (frame_count - offset).min(scratch.analysis_scratch.len());
            for i in 0..count {
                let idx = offset + i;
                let l = if input_left[idx].is_finite() {
                    input_left[idx]
                } else {
                    0.0
                };
                let r = match input_right {
                    Some(rb) if idx < rb.len() && rb[idx].is_finite() => rb[idx],
                    Some(_) => 0.0,
                    None => l,
                };
                scratch.analysis_scratch[i] = (l + r) * 0.5;
            }
            self.analysis_ring.write_mono(
                &scratch.analysis_scratch[..count],
                sample_rate,
                host_time,
            );
            offset += count;
        }

        for idx in 0..frame_count {
            let l = if input_left[idx].is_finite() {
                input_left[idx]
            } else {
                0.0
            };
            let r = match input_right {
                Some(rb) if idx < rb.len() && rb[idx].is_finite() => rb[idx],
                Some(_) => 0.0,
                None => l,
            };
            let p = scratch.pending;
            scratch.left[p] = l;
            scratch.right[p] = r;
            scratch.pending = p + 1;
            if scratch.pending == SHADER_WAVEFORM_SAMPLES {
                scratch.sequence = scratch.sequence.wrapping_add(1);
                let disc = self.discontinuity_sequence.load(Ordering::Acquire);
                self.waveforms.publish(
                    &scratch.left,
                    &scratch.right,
                    sample_rate,
                    host_time,
                    scratch.sequence,
                    disc,
                );
                scratch.pending = 0;
            }
        }
    }
}
