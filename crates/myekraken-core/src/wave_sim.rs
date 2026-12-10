use crate::presets::{SplitMix64, VisualParameters};
use crate::shader_types::{
    SHADER_LIGHTNING_POINTS, SHADER_PYRO_PARTICLES, SHADER_WARP_RINGS, ShaderWaveState,
};
use crate::{AudioFeatureFrame, StereoWaveformFrame};

pub struct WaveSimulationState {
    shader_state: ShaderWaveState,
    rng: SplitMix64,
    lightning_anchor_y: f32,
    firefly_left: [f32; 2],
    firefly_right: [f32; 2],
    zippy_left: [f32; 2],
    zippy_right: [f32; 2],
    sim_seconds: f32,
    last_lightning_crackle_time: f32,
    last_pyro_launch_time: f32,
    last_warp_launch_time: f32,
    next_pyro_slot: usize,
    next_warp_slot: usize,
    previous_transient: f32,
}

impl Default for WaveSimulationState {
    fn default() -> Self {
        Self::new()
    }
}

impl WaveSimulationState {
    pub fn new() -> Self {
        let mut state = ShaderWaveState::default();
        state.scan_phase = 0.25;
        state.scan_velocity = 0.01;
        state.lightning_phase = 0.0;
        state.fire_flies = [[0.42, 0.50, 0.0, 0.0], [0.58, 0.50, 0.0, 0.0]];
        state.zippy = [[0.45, 0.48, 0.0, 0.0], [0.55, 0.52, 0.0, 0.0]];

        for i in 0..SHADER_LIGHTNING_POINTS {
            let t = (i as f32) / ((SHADER_LIGHTNING_POINTS - 1) as f32);
            let side = if i % 2 == 0 { 1.0 } else { -1.0 };
            state.lightning_points[i] = [0.04 + t * 0.92, 0.5, 0.5, side * 0.45];
        }
        for i in 0..8 {
            let fade = 1.0 - (i as f32) / 8.0;
            state.fire_fly_trail[i] = [0.42, 0.50, fade, 0.5];
            state.fire_fly_trail[8 + i] = [0.58, 0.50, fade, 0.5];
            state.zippy_trail[i] = [0.45, 0.48, fade, 0.5];
            state.zippy_trail[8 + i] = [0.55, 0.52, fade, 0.5];
        }

        Self {
            shader_state: state,
            rng: SplitMix64::new(0xC740_6A53_0000_0001),
            lightning_anchor_y: 0.5,
            firefly_left: [0.42, 0.50],
            firefly_right: [0.58, 0.50],
            zippy_left: [0.45, 0.48],
            zippy_right: [0.55, 0.52],
            sim_seconds: 0.0,
            last_lightning_crackle_time: 0.0,
            last_pyro_launch_time: -10.0,
            last_warp_launch_time: -10.0,
            next_pyro_slot: 0,
            next_warp_slot: 0,
            previous_transient: 0.0,
        }
    }

    pub fn shader_state(&self) -> ShaderWaveState {
        self.shader_state
    }

    pub fn step(
        &mut self,
        _frame: u64,
        raw_dt: f32,
        waveform: &StereoWaveformFrame,
        raw_features: &AudioFeatureFrame,
        parameters: &VisualParameters,
    ) {
        let dt = if raw_dt.is_finite() {
            raw_dt.clamp(0.0005, 0.10)
        } else {
            1.0 / 60.0
        };
        self.sim_seconds += dt;

        let influence = if parameters.audio_influence.is_finite() {
            parameters.audio_influence.clamp(0.0, 1.0)
        } else {
            1.0
        };
        let mut features = *raw_features;
        features.rms *= influence;
        features.peak *= influence;
        features.bass *= influence;
        features.mid *= influence;
        features.treble *= influence;
        features.flux *= influence;
        features.transient *= influence;

        let beat_edge = (features.transient >= 0.28 && self.previous_transient < 0.28)
            || features.transient >= 0.55;
        self.previous_transient = features.transient;

        self.step_scan_sweep(dt, &features, parameters);
        self.step_lightning(dt, beat_edge, waveform, &features, parameters, influence);
        self.step_fire_flies(dt, waveform, &features, parameters, influence);
        self.step_zippy(dt, waveform, &features, parameters, influence);
        self.step_pyro(dt, beat_edge, &features, parameters);
        self.step_warp(dt, beat_edge, &features, parameters);
    }

    fn step_scan_sweep(
        &mut self,
        dt: f32,
        features: &AudioFeatureFrame,
        parameters: &VisualParameters,
    ) {
        let velocity = 0.22 + parameters.warp * 0.55 + features.rms * 0.45 + features.flux * 0.25;
        let mut phase = self.shader_state.scan_phase + velocity * dt;
        phase -= phase.floor();
        self.shader_state.scan_phase = phase;
        self.shader_state.scan_velocity = velocity;
    }

    fn step_lightning(
        &mut self,
        dt: f32,
        beat_edge: bool,
        waveform: &StereoWaveformFrame,
        features: &AudioFeatureFrame,
        parameters: &VisualParameters,
        influence: f32,
    ) {
        let count = SHADER_LIGHTNING_POINTS;
        let audio_drive = features.rms * 0.7 + features.transient * 1.1 + features.peak * 0.5;
        let energy = audio_drive.max(0.08);
        let drift = (waveform.left_sample(0) - waveform.right_sample(0)) * 0.24 * influence;
        let anchor_blend = (dt * 6.0).min(1.0);
        self.lightning_anchor_y = clamp_unit(
            self.lightning_anchor_y * (1.0 - anchor_blend) + (0.5 + drift) * anchor_blend,
            0.16,
            0.84,
        );
        self.shader_state.lightning_phase = self.sim_seconds * 4.8;

        // Advance discrete crackle epoch on beat edges or periodic snap ticks so jagged
        // kinks and forked branches re-strike crisply instead of sliding like a smooth wave.
        let crackle_interval = (0.11 - features.treble * 0.04 - features.transient * 0.03).max(0.045);
        let crackle_snap = beat_edge
            || (self.sim_seconds - self.last_lightning_crackle_time) >= crackle_interval;
        if crackle_snap {
            self.last_lightning_crackle_time = self.sim_seconds;
            self.shader_state.reserved0 = (self.shader_state.reserved0 + 1.0) % 4096.0;
        }

        let spread =
            0.035 + parameters.warp * 0.12 + features.transient * 0.26 + features.bass * 0.14;
        let point_blend = if crackle_snap {
            (1.0 - (-dt * 48.0).exp()).min(1.0).max(0.45)
        } else {
            (1.0 - (-dt * 28.0).exp()).min(1.0)
        };
        let anchor_y = self.lightning_anchor_y;
        let mut y = anchor_y;

        for i in 0..count {
            let t = (i as f32) / ((count - 1) as f32);
            let sample_idx =
                (i * (StereoWaveformFrame::SAMPLE_COUNT / count)).min(StereoWaveformFrame::SAMPLE_COUNT - 1);
            let prev_idx = sample_idx.saturating_sub(4);
            let diff_l = (waveform.left_sample(sample_idx) - waveform.left_sample(prev_idx)) * influence;
            let diff_r = (waveform.right_sample(sample_idx) - waveform.right_sample(prev_idx)) * influence;
            let jitter = (self.rng.unit() - 0.5) * spread * (0.22 + energy);
            let audio_kick = (diff_l - diff_r * 0.6) * (0.52 + parameters.intensity * 0.30);
            y = clamp_unit(y + audio_kick + jitter, 0.06, 0.94);
            let edge_pull = (t - 0.5).abs() * 0.28;
            y = y * (1.0 - edge_pull) + anchor_y * edge_pull;
            let x = clamp_unit(0.04 + t * 0.92 + diff_r * 0.04, 0.02, 0.98);
            let brightness =
                (0.16 + diff_l.abs() * 0.95 + features.transient * 0.70 + features.rms * 0.35)
                    .min(1.0);
            let cur = self.shader_state.lightning_points[i];

            // Store signed per-node variation/branch energy in `.w` ([-1.0, +1.0]):
            // sign chooses fork side above/below the trunk; magnitude drives trunk swell and branch reach.
            let branch_w = if crackle_snap || cur[3].abs() < 0.05 {
                let side = if self.rng.unit() > 0.5 { 1.0 } else { -1.0 };
                let mag = (0.22
                    + self.rng.unit() * 0.48
                    + diff_l.abs() * 0.55
                    + features.transient * 0.35
                    + features.treble * 0.25)
                    .min(1.0);
                side * mag
            } else {
                cur[3]
            };

            self.shader_state.lightning_points[i] = [
                cur[0] + (x - cur[0]) * point_blend,
                cur[1] + (y - cur[1]) * point_blend,
                cur[2] + (brightness - cur[2]) * point_blend,
                branch_w,
            ];
        }
    }

    fn step_fire_flies(
        &mut self,
        dt: f32,
        waveform: &StereoWaveformFrame,
        features: &AudioFeatureFrame,
        parameters: &VisualParameters,
        influence: f32,
    ) {
        let step_scale = (0.35 + parameters.warp * 0.95)
            * dt
            * (1.8 + features.bass * 2.0 + features.transient * 1.5);
        let l0 = waveform.left_sample(0) * influence;
        let l1 = waveform.left_sample(160) * influence;
        let r0 = waveform.right_sample(0) * influence;
        let r1 = waveform.right_sample(160) * influence;

        let ambient_angle = self.sim_seconds * 2.1;
        let ambient_weight = (0.07 * (1.0 - (features.rms * 1.4).min(1.0))).max(0.015);
        let left_delta = [
            (l0 * 1.15 + ambient_angle.cos() * ambient_weight) * step_scale,
            (l1 * 1.15 + (ambient_angle * 1.3).sin() * ambient_weight) * step_scale,
        ];
        let right_delta = [
            (r0 * 1.15 - (ambient_angle * 1.1).sin() * ambient_weight) * step_scale,
            (r1 * 1.15 + (ambient_angle * 0.9).cos() * ambient_weight) * step_scale,
        ];

        self.firefly_left = wrap_unit([
            self.firefly_left[0] + left_delta[0],
            self.firefly_left[1] + left_delta[1],
        ]);
        self.firefly_right = wrap_unit([
            self.firefly_right[0] + right_delta[0],
            self.firefly_right[1] + right_delta[1],
        ]);

        let left_bright =
            (0.14 + l0.abs() * 0.85 + features.rms * 0.55 + features.transient * 0.40).min(1.0);
        let right_bright =
            (0.14 + r0.abs() * 0.85 + features.rms * 0.55 + features.transient * 0.40).min(1.0);
        self.shader_state.fire_flies = [
            [
                self.firefly_left[0],
                self.firefly_left[1],
                left_delta[0],
                left_delta[1],
            ],
            [
                self.firefly_right[0],
                self.firefly_right[1],
                right_delta[0],
                right_delta[1],
            ],
        ];

        for i in (1..8).rev() {
            self.shader_state.fire_fly_trail[i] = self.shader_state.fire_fly_trail[i - 1];
            self.shader_state.fire_fly_trail[i][2] = 1.0 - (i as f32) / 8.0;
            self.shader_state.fire_fly_trail[8 + i] = self.shader_state.fire_fly_trail[8 + i - 1];
            self.shader_state.fire_fly_trail[8 + i][2] = 1.0 - (i as f32) / 8.0;
        }
        self.shader_state.fire_fly_trail[0] =
            [self.firefly_left[0], self.firefly_left[1], 1.0, left_bright];
        self.shader_state.fire_fly_trail[8] = [
            self.firefly_right[0],
            self.firefly_right[1],
            1.0,
            right_bright,
        ];
    }

    fn step_zippy(
        &mut self,
        dt: f32,
        waveform: &StereoWaveformFrame,
        features: &AudioFeatureFrame,
        parameters: &VisualParameters,
        influence: f32,
    ) {
        let scale = (0.45 + parameters.warp * 1.15) * dt * 3.0;
        let mut sum_dl = 0.0_f32;
        let mut sum_dr = 0.0_f32;
        for i in (4..128).step_by(8) {
            sum_dl += waveform.left_sample(i) - waveform.left_sample(i - 4);
            sum_dr += waveform.right_sample(i) - waveform.right_sample(i - 4);
        }
        let d_l = (sum_dl / 16.0) * influence;
        let d_r = (sum_dr / 16.0) * influence;
        let phase = self.sim_seconds * 3.3;
        let ambient_weight = (0.10 * (1.0 - (features.rms * 1.4).min(1.0))).max(0.02);

        let step_l = [
            (d_l * 1.65 + phase.cos() * ambient_weight) * scale,
            (d_r * 1.65 + (phase * 1.4).sin() * ambient_weight) * scale,
        ];
        let step_r = [
            (-d_r * 1.65 - (phase * 1.2).cos() * ambient_weight) * scale,
            (d_l * 1.65 + (phase * 0.85).sin() * ambient_weight) * scale,
        ];

        self.zippy_left = wrap_unit([
            self.zippy_left[0] + step_l[0],
            self.zippy_left[1] + step_l[1],
        ]);
        self.zippy_right = wrap_unit([
            self.zippy_right[0] + step_r[0],
            self.zippy_right[1] + step_r[1],
        ]);

        let left_bright =
            (0.14 + d_l.abs() * 1.8 + features.flux * 0.55 + features.transient * 0.40).min(1.0);
        let right_bright =
            (0.14 + d_r.abs() * 1.8 + features.flux * 0.55 + features.transient * 0.40).min(1.0);
        self.shader_state.zippy = [
            [self.zippy_left[0], self.zippy_left[1], step_l[0], step_l[1]],
            [
                self.zippy_right[0],
                self.zippy_right[1],
                step_r[0],
                step_r[1],
            ],
        ];

        for i in (1..8).rev() {
            self.shader_state.zippy_trail[i] = self.shader_state.zippy_trail[i - 1];
            self.shader_state.zippy_trail[i][2] = 1.0 - (i as f32) / 8.0;
            self.shader_state.zippy_trail[8 + i] = self.shader_state.zippy_trail[8 + i - 1];
            self.shader_state.zippy_trail[8 + i][2] = 1.0 - (i as f32) / 8.0;
        }
        self.shader_state.zippy_trail[0] =
            [self.zippy_left[0], self.zippy_left[1], 1.0, left_bright];
        self.shader_state.zippy_trail[8] =
            [self.zippy_right[0], self.zippy_right[1], 1.0, right_bright];
    }

    fn step_pyro(
        &mut self,
        dt: f32,
        beat_edge: bool,
        features: &AudioFeatureFrame,
        parameters: &VisualParameters,
    ) {
        let gravity = 0.62 + parameters.warp * 0.45;
        let since_launch = self.sim_seconds - self.last_pyro_launch_time;
        let should_launch = (beat_edge && since_launch >= 0.14)
            || (features.rms > 0.08 && since_launch >= 0.48)
            || since_launch >= 1.25;

        if should_launch {
            self.last_pyro_launch_time = self.sim_seconds;
            let origin_x = 0.18 + self.rng.unit() * 0.64;
            let origin_y = 0.78 + self.rng.unit() * 0.14;
            let burst_speed = 0.32
                + features.bass * 0.35
                + features.transient * 0.35
                + parameters.intensity * 0.18;
            for _ in 0..8 {
                let slot = self.next_pyro_slot % SHADER_PYRO_PARTICLES;
                self.next_pyro_slot += 1;
                let angle = -std::f32::consts::PI * (0.15 + self.rng.unit() * 0.70);
                let speed = burst_speed * (0.65 + self.rng.unit() * 0.55);
                let vx = angle.cos() * speed * 1.15;
                let vy = angle.sin() * speed * 1.35;
                self.shader_state.pyro_particles[slot] = [origin_x, origin_y, vx, vy];
                self.shader_state.pyro_meta[slot] = [
                    1.0,
                    (0.55 + features.peak * 0.45).min(1.0),
                    0.012 + self.rng.unit() * 0.010,
                    1.0,
                ];
            }
        }

        for i in 0..SHADER_PYRO_PARTICLES {
            if self.shader_state.pyro_meta[i][3] <= 0.5 {
                continue;
            }
            let mut p = self.shader_state.pyro_particles[i];
            let mut m = self.shader_state.pyro_meta[i];

            p[0] += p[2] * dt;
            p[1] += p[3] * dt;
            p[3] += gravity * dt;

            if p[0] < 0.03 {
                p[0] = 0.03;
                p[2] = p[2].abs() * 0.85;
            } else if p[0] > 0.97 {
                p[0] = 0.97;
                p[2] = -p[2].abs() * 0.85;
            }
            if p[1] < 0.03 {
                p[1] = 0.03;
                p[3] = p[3].abs() * 0.45;
            }

            m[0] -= dt * (0.48 + (1.0 - parameters.decay) * 0.45);
            if m[0] <= 0.0 || p[1] > 1.05 {
                m[0] = 0.0;
                m[3] = 0.0;
            }

            self.shader_state.pyro_particles[i] = p;
            self.shader_state.pyro_meta[i] = m;
        }
    }

    fn step_warp(
        &mut self,
        dt: f32,
        beat_edge: bool,
        features: &AudioFeatureFrame,
        parameters: &VisualParameters,
    ) {
        let since_spawn = self.sim_seconds - self.last_warp_launch_time;
        let should_spawn = (beat_edge && since_spawn >= 0.16)
            || (features.rms > 0.06 && since_spawn >= 0.55)
            || since_spawn >= 1.10;

        if should_spawn {
            self.last_warp_launch_time = self.sim_seconds;
            let slot = self.next_warp_slot % SHADER_WARP_RINGS;
            self.next_warp_slot += 1;
            let radial_speed =
                0.34 + features.transient * 0.42 + features.bass * 0.25 + parameters.warp * 0.20;
            let sign = if (self.next_warp_slot & 1) == 0 {
                1.0
            } else {
                -1.0
            };
            let angular_speed = sign * (1.2 + parameters.rotation * 2.4 + features.mid * 1.8);
            let spokes = (5 + (self.next_warp_slot % 5)) as f32;
            self.shader_state.warp_rings[slot] = [
                0.025,
                self.rng.unit() * std::f32::consts::TAU,
                radial_speed,
                angular_speed,
            ];
            self.shader_state.warp_meta[slot] = [
                (0.55 + features.peak * 0.45).min(1.0),
                0.014 + features.bass * 0.010,
                spokes,
                1.0,
            ];
        }

        let deceleration = 0.62_f32.powf(dt);
        for i in 0..SHADER_WARP_RINGS {
            if self.shader_state.warp_meta[i][3] <= 0.5 {
                continue;
            }
            let mut r = self.shader_state.warp_rings[i];
            let mut m = self.shader_state.warp_meta[i];

            r[0] += r[2] * dt;
            r[1] += r[3] * dt;
            r[2] = (r[2] * deceleration).max(0.08);

            if r[0] > 0.78 {
                m[3] = 0.0;
                m[0] = 0.0;
            } else {
                let fade = 1.0 - ((r[0] - 0.50) / 0.28).max(0.0);
                m[0] = m[0].min(fade);
            }

            self.shader_state.warp_rings[i] = r;
            self.shader_state.warp_meta[i] = m;
        }
    }
}

fn wrap_unit(v: [f32; 2]) -> [f32; 2] {
    [v[0] - v[0].floor(), v[1] - v[1].floor()]
}

fn clamp_unit(value: f32, low: f32, high: f32) -> f32 {
    if value.is_finite() {
        value.clamp(low, high)
    } else {
        0.5
    }
}
