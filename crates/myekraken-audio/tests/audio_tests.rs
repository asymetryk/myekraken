use myekraken_audio::{
    AppStatus, AudioCoordinator, AudioSourceDescriptor, DiscoveredSources, SavedFileStore,
};
use myekraken_core::RealtimeAudioHub;
use std::f32::consts::TAU;
use std::fs::{self, File};
use std::io::Write;
use std::path::Path;
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant};

fn write_test_wav(path: &Path, sample_rate: u32, duration_secs: f32) {
    let channels: u16 = 2;
    let bits_per_sample: u16 = 16;
    let total_frames = (sample_rate as f32 * duration_secs) as usize;
    let data_bytes = (total_frames * channels as usize * (bits_per_sample as usize / 8)) as u32;
    let byte_rate = sample_rate * channels as u32 * (bits_per_sample as u32 / 8);
    let block_align = channels * (bits_per_sample / 8);

    let mut file = File::create(path).expect("create wav");
    file.write_all(b"RIFF").unwrap();
    file.write_all(&(36 + data_bytes).to_le_bytes()).unwrap();
    file.write_all(b"WAVE").unwrap();

    file.write_all(b"fmt ").unwrap();
    file.write_all(&16u32.to_le_bytes()).unwrap();
    file.write_all(&1u16.to_le_bytes()).unwrap(); // PCM
    file.write_all(&channels.to_le_bytes()).unwrap();
    file.write_all(&sample_rate.to_le_bytes()).unwrap();
    file.write_all(&byte_rate.to_le_bytes()).unwrap();
    file.write_all(&block_align.to_le_bytes()).unwrap();
    file.write_all(&bits_per_sample.to_le_bytes()).unwrap();

    file.write_all(b"data").unwrap();
    file.write_all(&data_bytes.to_le_bytes()).unwrap();

    for i in 0..total_frames {
        let t = i as f32 / sample_rate as f32;
        let l = ((TAU * 440.0 * t).sin() * 0.5 * i16::MAX as f32) as i16;
        let r = ((TAU * 660.0 * t).sin() * 0.5 * i16::MAX as f32) as i16;
        file.write_all(&l.to_le_bytes()).unwrap();
        file.write_all(&r.to_le_bytes()).unwrap();
    }
}

#[test]
fn saved_file_store_persists_deduplicates_and_prunes_missing() {
    let dir = tempfile::tempdir().unwrap();
    let store_path = dir.path().join("files.json");
    let wav_a = dir.path().join("alpha.wav");
    let wav_b = dir.path().join("beta.wav");
    write_test_wav(&wav_a, 48_000, 0.1);
    write_test_wav(&wav_b, 48_000, 0.1);

    let mut store = SavedFileStore::load(&store_path);
    let desc_a1 = store.register(wav_a.clone());
    let desc_a2 = store.register(wav_a.clone());
    let _desc_b = store.register(wav_b.clone());
    assert_eq!(desc_a1, desc_a2, "Re-registering same path should reuse UUID");

    let reloaded = SavedFileStore::load(&store_path);
    assert_eq!(reloaded.all_descriptors().len(), 2);

    fs::remove_file(&wav_b).unwrap();
    assert_eq!(reloaded.all_descriptors().len(), 1);
}

#[test]
fn audio_coordinator_handles_missing_file_and_live_wav_playback_reset() {
    let dir = tempfile::tempdir().unwrap();
    let missing = dir.path().join("does_not_exist.wav");
    let hub = Arc::new(RealtimeAudioHub::new(65_536));
    let mut coord = AudioCoordinator::new();

    let status = coord.select(
        AudioSourceDescriptor::File {
            id: uuid::Uuid::new_v4(),
            name: "missing.wav".into(),
            path: missing,
        },
        Arc::clone(&hub),
    );
    assert!(matches!(status, AppStatus::Failed(_)));

    // Verify real WAV playback when a host output device exists (e.g. macOS desktop).
    let wav_path = dir.path().join("tone.wav");
    write_test_wav(&wav_path, 48_000, 0.25);
    let status = coord.select(
        AudioSourceDescriptor::File {
            id: uuid::Uuid::new_v4(),
            name: "tone.wav".into(),
            path: wav_path,
        },
        Arc::clone(&hub),
    );
    if matches!(status, AppStatus::Running) {
        let deadline = Instant::now() + Duration::from_millis(1200);
        while hub.analysis_ring.available_count() == 0 && Instant::now() < deadline {
            thread::sleep(Duration::from_millis(10));
        }
        assert!(
            hub.analysis_ring.available_count() > 0,
            "FileAudioSource must push decoded samples into RealtimeAudioHub"
        );
        let snap = hub.waveforms.copy();
        assert!(
            snap.sequence > 0 && snap.buffer.left.iter().any(|&v| v.abs() > 0.01),
            "Waveform snapshot must receive non-zero audio during file playback"
        );

        coord.stop(hub.as_ref());
        assert_eq!(coord.status(), AppStatus::Idle);
        let cleared = hub.waveforms.copy();
        assert!(
            cleared.sequence == 0 && cleared.buffer.left.iter().all(|&v| v == 0.0),
            "Stopping coordinator must invalidate waveform snapshots"
        );
    }
}

#[test]
fn preferred_system_audio_selects_native_then_loopback_then_default() {
    let mic = AudioSourceDescriptor::InputDevice {
        name: "Built-in Microphone".into(),
    };
    let monitor = AudioSourceDescriptor::InputDevice {
        name: "Monitor of Built-in Audio Analog Stereo".into(),
    };
    let sys = AudioSourceDescriptor::SystemAudio {
        display_id: 1,
        name: "System Audio (Display 1)".into(),
    };

    // Native system audio always wins when present.
    let mac_sources = DiscoveredSources {
        inputs: vec![mic.clone(), monitor.clone()],
        system: vec![sys.clone()],
        screen_capture_authorized: true,
        ..DiscoveredSources::default()
    };
    assert_eq!(
        mac_sources.preferred_system_audio_with_fallback(false, None),
        Some(sys.clone())
    );
    assert_eq!(
        mac_sources.preferred_system_audio_with_fallback(true, Some("Built-in Microphone")),
        Some(sys)
    );

    // Without native system audio and no input fallback (macOS unauthorized), returns None.
    let unauth = DiscoveredSources {
        inputs: vec![mic.clone()],
        screen_capture_authorized: false,
        ..DiscoveredSources::default()
    };
    assert_eq!(unauth.preferred_system_audio_with_fallback(false, None), None);

    // On Windows/Linux, loopback/monitor input beats plain microphone.
    let linux_sources = DiscoveredSources {
        inputs: vec![mic.clone(), monitor.clone()],
        screen_capture_authorized: true,
        ..DiscoveredSources::default()
    };
    assert_eq!(
        linux_sources.preferred_system_audio_with_fallback(true, Some("Built-in Microphone")),
        Some(monitor)
    );

    // Without loopback, falls back to OS default input device.
    let mic_only = DiscoveredSources {
        inputs: vec![
            AudioSourceDescriptor::InputDevice {
                name: "Alpha Mic".into(),
            },
            mic.clone(),
        ],
        screen_capture_authorized: true,
        ..DiscoveredSources::default()
    };
    assert_eq!(
        mic_only.preferred_system_audio_with_fallback(true, Some("Built-in Microphone")),
        Some(mic)
    );
}
