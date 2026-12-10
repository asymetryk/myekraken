use crate::{AudioSource, AudioSourceDescriptor, AudioSourceError, AudioSourceEvent};
use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use myekraken_core::RealtimeSampleSink;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};

pub fn list_input_devices() -> Vec<AudioSourceDescriptor> {
    let host = cpal::default_host();
    let Ok(devices) = host.input_devices() else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for dev in devices {
        if let Ok(name) = dev.name() {
            out.push(AudioSourceDescriptor::InputDevice { name });
        }
    }
    out.sort_by_key(|d| d.display_name().to_lowercase());
    out
}

pub fn default_input_device_name() -> Option<String> {
    cpal::default_host()
        .default_input_device()
        .and_then(|d| d.name().ok())
}

pub struct CpalInputSource {
    stream: Option<cpal::Stream>,
    active: Arc<AtomicBool>,
}

// SAFETY: `cpal::Stream` is stopped and dropped strictly on AudioCoordinator's owning thread.
unsafe impl Send for CpalInputSource {}

impl CpalInputSource {
    pub fn start(
        device_name: &str,
        sink: Arc<dyn RealtimeSampleSink>,
        on_event: Arc<dyn Fn(AudioSourceEvent) + Send + Sync>,
    ) -> Result<Self, AudioSourceError> {
        let host = cpal::default_host();
        let device = host
            .input_devices()
            .map_err(|e| AudioSourceError::Unavailable(e.to_string()))?
            .find(|d| d.name().map(|n| n == device_name).unwrap_or(false))
            .ok_or_else(|| {
                AudioSourceError::Unavailable(format!(
                    "Input device '{device_name}' is unavailable."
                ))
            })?;

        let config = device
            .default_input_config()
            .map_err(|e| AudioSourceError::Failed(format!("Input format error: {e}")))?;
        let sample_rate = config.sample_rate().0 as f64;
        let channels = config.channels().max(1) as usize;
        let active = Arc::new(AtomicBool::new(true));
        let host_counter = Arc::new(AtomicU64::new(1));

        let err_active = Arc::clone(&active);
        let err_cb = move |err: cpal::StreamError| {
            if err_active.swap(false, Ordering::AcqRel) {
                on_event(AudioSourceEvent::Stopped(format!(
                    "Input device error: {err}"
                )));
            }
        };

        let mut left_scratch = vec![0.0_f32; 8192];
        let mut right_scratch = vec![0.0_f32; 8192];
        let data_active = Arc::clone(&active);
        let hc = Arc::clone(&host_counter);

        let stream = match config.sample_format() {
            cpal::SampleFormat::F32 => device.build_input_stream(
                &config.into(),
                move |data: &[f32], _| {
                    if !data_active.load(Ordering::Acquire) {
                        return;
                    }
                    let total_frames = data.len() / channels;
                    let mut offset = 0;
                    while offset < total_frames {
                        let chunk = (total_frames - offset).min(left_scratch.len());
                        for i in 0..chunk {
                            let base = (offset + i) * channels;
                            left_scratch[i] = data[base];
                            if channels > 1 {
                                right_scratch[i] = data[base + 1];
                            }
                        }
                        let ts = hc.fetch_add(1, Ordering::Relaxed);
                        let right = if channels > 1 {
                            Some(&right_scratch[..chunk])
                        } else {
                            None
                        };
                        sink.write_stereo(&left_scratch[..chunk], right, sample_rate, ts);
                        offset += chunk;
                    }
                },
                err_cb,
                None,
            ),
            cpal::SampleFormat::I16 => device.build_input_stream(
                &config.into(),
                move |data: &[i16], _| {
                    if !data_active.load(Ordering::Acquire) {
                        return;
                    }
                    let total_frames = data.len() / channels;
                    let mut offset = 0;
                    while offset < total_frames {
                        let chunk = (total_frames - offset).min(left_scratch.len());
                        for i in 0..chunk {
                            let base = (offset + i) * channels;
                            left_scratch[i] = data[base] as f32 / 32768.0;
                            if channels > 1 {
                                right_scratch[i] = data[base + 1] as f32 / 32768.0;
                            }
                        }
                        let ts = hc.fetch_add(1, Ordering::Relaxed);
                        let right = if channels > 1 {
                            Some(&right_scratch[..chunk])
                        } else {
                            None
                        };
                        sink.write_stereo(&left_scratch[..chunk], right, sample_rate, ts);
                        offset += chunk;
                    }
                },
                err_cb,
                None,
            ),
            other => {
                return Err(AudioSourceError::Unsupported(format!(
                    "Unsupported input sample format: {other:?}"
                )));
            }
        }
        .map_err(|e| AudioSourceError::Failed(format!("Could not open input stream: {e}")))?;

        stream
            .play()
            .map_err(|e| AudioSourceError::Failed(format!("Could not start input stream: {e}")))?;

        Ok(Self {
            stream: Some(stream),
            active,
        })
    }
}

impl AudioSource for CpalInputSource {
    fn stop(&mut self) {
        self.active.store(false, Ordering::Release);
        self.stream = None;
    }
}

impl Drop for CpalInputSource {
    fn drop(&mut self) {
        self.stop();
    }
}
