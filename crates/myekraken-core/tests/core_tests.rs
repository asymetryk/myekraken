use myekraken_core::*;
use std::collections::HashSet;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::thread;
use std::time::{Duration, Instant};

#[test]
fn built_in_presets_and_curated_registry_counts() {
    let fallback = VisualPreset::fallback();
    assert!(fallback.validated().is_ok());
    assert_eq!(fallback.palette, Palette::Fire);
    assert_eq!(fallback.feedback_effect, FeedbackEffect::FlameUp);
    assert_eq!(VisualPreset::built_ins().len(), 11);
    assert_eq!(VisualPreset::built_in_ids().len(), 11);

    assert_eq!(WaveEffect::ALL.len(), 12);
    assert_eq!(FeedbackEffect::ALL.len(), 10);
    assert_eq!(TranslationMap::ALL.len(), 7);
    assert_eq!(DisplayTransform::ALL.len(), 9);
    assert_eq!(ColorTable::ALL.len(), 6);
    assert_eq!(Palette::ALL.len(), 12);

    assert_eq!(
        WaveEffect::ALL
            .iter()
            .map(|e| e.shader_id())
            .collect::<HashSet<_>>(),
        (1..=12).collect()
    );
    assert_eq!(
        FeedbackEffect::ALL
            .iter()
            .map(|e| e.shader_id())
            .collect::<HashSet<_>>(),
        (1..=10).collect()
    );
    assert_eq!(
        TranslationMap::ALL
            .iter()
            .map(|e| e.shader_id())
            .collect::<HashSet<_>>(),
        (0..=6).collect()
    );
    assert_eq!(TranslationMap::None.shader_id(), 0);
    assert_eq!(
        DisplayTransform::ALL
            .iter()
            .map(|e| e.shader_id())
            .collect::<HashSet<_>>(),
        (1..=9).collect()
    );
    assert_eq!(
        ColorTable::ALL
            .iter()
            .map(|e| e.shader_id())
            .collect::<HashSet<_>>(),
        (1..=6).collect()
    );
    assert_eq!(
        Palette::ALL
            .iter()
            .map(|e| e.shader_id())
            .collect::<HashSet<_>>(),
        (1..=12).collect()
    );
}

#[test]
fn ring_buffer_wraparound_drop_newest_and_discontinuities() {
    let ring = AudioRingBuffer::new(4);
    ring.write_mono(&[1.0, 2.0, 3.0], 48_000.0, 1);
    ring.write_mono(&[4.0, 5.0, 6.0], 48_000.0, 2);
    assert_eq!(ring.read_vec(4), vec![1.0, 2.0, 3.0, 4.0]);
    assert_eq!(ring.dropped_samples(), 2);

    let initial_disc = ring.analyzer_discontinuity_sequence();
    ring.write_mono(&[1.0], 44_100.0, 3);
    assert!(ring.analyzer_discontinuity_sequence() > initial_disc);
    let before_reset = ring.analyzer_discontinuity_sequence();
    ring.reset();
    assert!(ring.analyzer_discontinuity_sequence() > before_reset);
    assert_eq!(ring.available_count(), 0);
}

#[test]
fn ring_buffer_concurrent_overflow_and_reset_stress() {
    let ring = Arc::new(AudioRingBuffer::new(256));
    let stop = Arc::new(AtomicBool::new(false));
    let read_count = Arc::new(AtomicUsize::new(0));
    let non_finite = Arc::new(AtomicUsize::new(0));

    let ring_p = Arc::clone(&ring);
    let stop_p = Arc::clone(&stop);
    let producer = thread::spawn(move || {
        let mut chunk = vec![0.0_f32; 128];
        for iter in 0..2_000 {
            for (i, slot) in chunk.iter_mut().enumerate() {
                *slot = ((iter * 128 + i) as f32 * 0.01).sin();
            }
            let rate = if iter % 500 == 250 {
                44_100.0
            } else {
                48_000.0
            };
            ring_p.write_mono(&chunk, rate, iter as u64);
            if iter % 400 == 200 {
                ring_p.reset();
            }
        }
        stop_p.store(true, Ordering::Release);
    });

    let ring_c = Arc::clone(&ring);
    let stop_c = Arc::clone(&stop);
    let rc_c = Arc::clone(&read_count);
    let nf_c = Arc::clone(&non_finite);
    let consumer = thread::spawn(move || {
        let mut out = vec![0.0_f32; 96];
        while !stop_c.load(Ordering::Acquire) || ring_c.available_count() > 0 {
            let n = ring_c.read_into(&mut out);
            if n > 0 {
                rc_c.fetch_add(n, Ordering::Relaxed);
                for &v in &out[..n] {
                    if !v.is_finite() {
                        nf_c.fetch_add(1, Ordering::Relaxed);
                    }
                }
            } else {
                thread::sleep(Duration::from_micros(100));
            }
        }
    });

    producer.join().unwrap();
    consumer.join().unwrap();
    assert_eq!(non_finite.load(Ordering::Acquire), 0);
    assert!(read_count.load(Ordering::Acquire) > 0);
}

#[test]
fn realtime_audio_hub_stereo_assembly_non_finite_and_reset_invalidation() {
    let hub = RealtimeAudioHub::new(2048);
    let first = vec![0.25_f32; 100];
    hub.write_stereo(&first, None, 48_000.0, 1);
    let second = vec![0.5_f32; 220];
    hub.write_stereo(&second, None, 48_000.0, 2);
    let frame = hub.waveforms.copy();
    assert_eq!(frame.sequence, 1);
    assert_eq!(frame.left_sample(0), 0.25);
    assert_eq!(frame.left_sample(99), 0.25);
    assert_eq!(frame.left_sample(100), 0.5);
    assert_eq!(frame.right_sample(100), 0.5);

    // Oversized callback publishes 2 full blocks and carries 60 samples.
    let big = vec![0.75_f32; 700];
    hub.write_stereo(&big, None, 48_000.0, 3);
    assert_eq!(hub.waveforms.copy().sequence, 3);

    // Reset invalidates stale waveforms immediately and discards partial block.
    hub.reset_all();
    let cleared = hub.waveforms.copy();
    assert_eq!(cleared.sequence, 0);
    assert_eq!(cleared.left_sample(0), 0.0);

    // Stereo preservation & non-finite sanitization.
    let mut left = vec![0.0_f32; 320];
    let mut right = vec![0.0_f32; 320];
    left[0] = f32::INFINITY;
    right[1] = f32::NAN;
    left[2] = 0.2;
    right[2] = 0.8;
    hub.write_stereo(&left, Some(&right), 44_100.0, 4);
    let sanitized = hub.waveforms.copy();
    assert_eq!(sanitized.left_sample(0), 0.0);
    assert_eq!(sanitized.right_sample(1), 0.0);
    assert_eq!(sanitized.left_sample(2), 0.2);
    assert_eq!(sanitized.right_sample(2), 0.8);
}

#[test]
fn audio_analyzer_sine_bands_agc_impulse_silence_and_restart_safety() {
    // 1. Sine band isolation at 44.1 kHz and 48 kHz.
    for rate in [44_100.0, 48_000.0] {
        for (freq, band) in [(100.0, 0), (1_000.0, 1), (10_000.0, 2)] {
            let analyzer = AudioAnalyzer::new(None);
            let samples: Vec<f32> = (0..4_096)
                .map(|i| (2.0 * std::f64::consts::PI * freq * (i as f64) / rate).sin() as f32)
                .collect();
            analyzer.append(&samples, rate, 1);
            let frame = analyzer.snapshots.copy();
            match band {
                0 => {
                    assert!(frame.bass > frame.mid && frame.bass > frame.treble);
                }
                1 => {
                    assert!(frame.mid > frame.bass && frame.mid > frame.treble);
                }
                _ => {
                    assert!(frame.treble > frame.bass && frame.treble > frame.mid);
                }
            }
        }
    }

    // 2. Realistic -20 dBFS multi-band music drives strong bands & 32-band RTA via AGC.
    let analyzer = AudioAnalyzer::new(None);
    let rate = 48_000.0;
    let samples: Vec<f32> = (0..6_144)
        .map(|i| {
            let t = i as f64 / rate;
            let b = (2.0 * std::f64::consts::PI * 90.0 * t).sin() * 0.045;
            let m = (2.0 * std::f64::consts::PI * 1_100.0 * t).sin() * 0.035;
            let tr = (2.0 * std::f64::consts::PI * 7_500.0 * t).sin() * 0.020;
            (b + m + tr) as f32
        })
        .collect();
    analyzer.append(&samples, rate, 2);
    let frame = analyzer.snapshots.copy();
    assert!(frame.rms > 0.30, "rms={}", frame.rms);
    assert!(frame.bass > 0.25, "bass={}", frame.bass);
    assert!(frame.mid > 0.25, "mid={}", frame.mid);
    assert!(frame.treble > 0.25, "treble={}", frame.treble);
    let max_bar = frame.bands.iter().copied().fold(0.0_f32, f32::max);
    assert!(max_bar > 0.50, "max_bar={}", max_bar);

    // 3. Silence decays cleanly over 3 seconds.
    let silence = vec![0.0_f32; 144_000];
    analyzer.append(&silence, rate, 3);
    let decayed = analyzer.snapshots.copy();
    assert!(
        [
            decayed.rms,
            decayed.peak,
            decayed.bass,
            decayed.mid,
            decayed.treble,
            decayed.flux,
            decayed.transient
        ]
        .iter()
        .all(|&v| v.is_finite() && v < 0.05)
    );

    // 4. Impulse onset & clipping bounds.
    let imp_analyzer = AudioAnalyzer::new(None);
    let mut impulse = vec![0.0_f32; 4_096];
    impulse[2_048] = 1.0;
    imp_analyzer.append(&impulse, rate, 4);
    let imp_frame = imp_analyzer.snapshots.copy();
    assert!(imp_frame.flux > 0.0 && imp_frame.transient > 0.0);
    let clipped = vec![2.0_f32; 4_096];
    imp_analyzer.append(&clipped, rate, 5);
    let bounded = imp_analyzer.snapshots.copy();
    assert!(
        [bounded.rms, bounded.peak, bounded.flux, bounded.transient]
            .iter()
            .all(|&v| v.is_finite() && (0.0..=1.0).contains(&v))
    );

    // 5. Running worker + rapid stop/start restart safety.
    let ring = Arc::new(AudioRingBuffer::new(8_192));
    let running = AudioAnalyzer::new(Some(ring.clone()));
    running.start();
    assert!(running.is_running());
    ring.write_mono(&vec![0.5_f32; 2_048], 48_000.0, 99);
    let deadline = Instant::now() + Duration::from_secs(1);
    while running.latest_metrics().host_time != 99 && Instant::now() < deadline {
        thread::sleep(Duration::from_millis(2));
    }
    assert_eq!(running.latest_metrics().host_time, 99);
    running.stop();
    running.start();
    thread::sleep(Duration::from_millis(20));
    assert!(running.is_running());
    running.stop();
    assert!(!running.is_running());
}

#[test]
fn preset_migration_determinism_locks_and_store_crud() {
    let fallback = VisualPreset::fallback();
    assert_eq!(
        PresetRandomizer::mutate(&fallback, 42),
        PresetRandomizer::mutate(&fallback, 42)
    );
    let mut locked = fallback.clone();
    locked.locked_fields = PresetField::ALL.iter().copied().collect();
    assert_eq!(locked, PresetRandomizer::mutate(&locked, 99));

    // Randomizer must only mutate main effect parameters and never alter
    // advanced tuning parameters or classic mode toggles.
    let mut custom_tuning = fallback.clone();
    custom_tuning.parameters = VisualParameters {
        intensity: 0.73,
        warp: 0.29,
        rotation: 0.61,
        diffusion: 0.44,
        decay: 0.82,
        symmetry: 0.37,
        center_x: 0.25,
        center_y: 0.75,
        audio_influence: 0.65,
        speed: 0.33,
        gamma: 1.35,
    };
    custom_tuning.overwrite_seeding = true;
    custom_tuning.retro_grid = true;
    let mut saw_effect_change = false;
    for seed in 1..=100u64 {
        let mutated = PresetRandomizer::mutate(&custom_tuning, seed);
        assert_eq!(mutated.parameters, custom_tuning.parameters);
        assert_eq!(mutated.overwrite_seeding, custom_tuning.overwrite_seeding);
        assert_eq!(mutated.retro_grid, custom_tuning.retro_grid);
        let changed_count = [
            mutated.wave_effect != custom_tuning.wave_effect,
            mutated.feedback_effect != custom_tuning.feedback_effect,
            mutated.translation_map != custom_tuning.translation_map,
            mutated.display_transform != custom_tuning.display_transform,
            mutated.color_table != custom_tuning.color_table,
            mutated.palette != custom_tuning.palette,
            mutated.palette_modulation != custom_tuning.palette_modulation,
        ]
        .into_iter()
        .filter(|&c| c)
        .count();
        assert_eq!(
            changed_count, 2,
            "Every mutation with unlocked main fields should visibly change 2 fields"
        );
        saw_effect_change = true;
    }
    assert!(saw_effect_change);

    // Entropy seeding must produce distinct seeds across calls.
    let seeds: HashSet<u64> = (0..8).map(|_| SplitMix64::random_seed()).collect();
    assert!(seeds.len() > 1, "random_seed() should draw fresh OS entropy");

    // Locking only the 7 main effect fields prevents all randomization.
    let mut main_locked = custom_tuning.clone();
    main_locked.locked_fields = [
        PresetField::WaveEffect,
        PresetField::FeedbackEffect,
        PresetField::TranslationMap,
        PresetField::DisplayTransform,
        PresetField::ColorTable,
        PresetField::Palette,
        PresetField::PaletteModulation,
    ]
    .into_iter()
    .collect();
    assert_eq!(main_locked, PresetRandomizer::mutate(&main_locked, 12345));

    // Future schema version rejected.
    let bad = r#"{"schemaVersion":99,"id":"11111111-1111-4111-8111-111111111101","name":"X","waveEffect":"waveform","feedbackEffect":"flameUp","displayTransform":"upwards","colorTable":"identity","palette":"fire"}"#;
    assert!(serde_json::from_str::<VisualPreset>(bad).is_err());

    // Legacy v1 kaleidoscope -> Kaleidoscope90, mirrorQuad -> Kaleidoscope.
    let v1_kaleido = r#"{"schemaVersion":1,"id":"22222222-2222-4222-8222-222222222201","name":"V1","waveEffect":"plasma","feedbackEffect":"diffuse","displayTransform":"kaleidoscope","colorTable":"pulse","palette":"fire"}"#;
    let decoded: VisualPreset = serde_json::from_str(v1_kaleido).unwrap();
    assert_eq!(decoded.schema_version, VisualPreset::CURRENT_SCHEMA_VERSION);
    assert_eq!(decoded.wave_effect, WaveEffect::Waveform);
    assert_eq!(decoded.feedback_effect, FeedbackEffect::Fade);
    assert_eq!(decoded.display_transform, DisplayTransform::Kaleidoscope90);
    assert_eq!(decoded.color_table, ColorTable::HarmonicPulse);

    // PresetStore atomic CRUD & built-in protection.
    let dir = tempfile::tempdir().unwrap();
    let mut store = PresetStore::new(dir.path());
    let base_count = VisualPreset::built_ins().len();
    assert_eq!(store.presets().len(), base_count);
    let first = store.presets()[0].clone();
    assert!(store.is_built_in(&first));
    store.delete(&first);
    assert_eq!(store.presets().len(), base_count);

    let mut copy = store.duplicate(&first);
    copy.name = "My Custom Plasma".into();
    copy.translation_map = TranslationMap::Orbit;
    copy.palette_modulation = true;
    let saved = store.save(copy);

    let reloaded = PresetStore::new(dir.path());
    assert_eq!(reloaded.presets().len(), base_count + 1);
    let restored = reloaded
        .presets()
        .iter()
        .find(|p| p.id == saved.id)
        .unwrap();
    assert_eq!(restored.name, "My Custom Plasma");
    assert_eq!(restored.translation_map, TranslationMap::Orbit);
    assert!(restored.palette_modulation);
}

#[test]
fn automatic_selection_controller_silence_to_new_song_and_lock() {
    let mut ctrl = AutomaticSelectionController::default();
    let threshold = 2.0_f32;
    let mut seq = 1u64;
    let mut next_frame = |rms: f32, peak: f32| {
        seq += 1;
        let mut f = AudioFeatureFrame::zero();
        f.sequence = seq;
        f.rms = rms;
        f.peak = peak;
        f
    };

    // 1. Extended initial silence before any song plays must NOT arm or trigger.
    for _ in 0..30 {
        assert!(!ctrl.update(0.1, &next_frame(0.0, 0.0), false, threshold));
    }
    assert!(!ctrl.is_armed());

    // 2. Song 1 begins playing — should not trigger on the first song.
    assert!(!ctrl.update(0.1, &next_frame(0.35, 0.55), false, threshold));
    assert!(!ctrl.is_armed());

    // 3. Brief mid-song pause (1.0s < 2.0s threshold) must NOT arm or trigger.
    for _ in 0..10 {
        assert!(!ctrl.update(0.1, &next_frame(0.0, 0.0), false, threshold));
    }
    assert!(!ctrl.is_armed());
    assert!(!ctrl.update(0.1, &next_frame(0.30, 0.45), false, threshold));

    // 4. Track ends -> 2.5s of silence arms, but does NOT fire while still silent.
    for _ in 0..25 {
        assert!(!ctrl.update(0.1, &next_frame(0.0, 0.0), false, threshold));
    }
    assert!(ctrl.is_armed());

    // 5. Song 2 starts -> triggers once on first audible frame, then disarms.
    assert!(ctrl.update(0.1, &next_frame(0.28, 0.48), false, threshold));
    assert!(!ctrl.is_armed());
    assert!(!ctrl.update(0.1, &next_frame(0.40, 0.60), false, threshold));

    // 6. Locked state prevents arming and triggering.
    for _ in 0..25 {
        assert!(!ctrl.update(0.1, &next_frame(0.0, 0.0), true, threshold));
    }
    assert!(!ctrl.is_armed());
    assert!(!ctrl.update(0.1, &next_frame(0.40, 0.60), true, threshold));
}
