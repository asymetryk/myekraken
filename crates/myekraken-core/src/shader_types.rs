use crate::{AudioFeatureFrame, RenderConfiguration};
use bytemuck::{Pod, Zeroable};

pub const SHADER_WAVEFORM_SAMPLES: usize = 320;
pub const SHADER_LIGHTNING_POINTS: usize = 16;
pub const SHADER_TRAIL_POINTS: usize = 16;
pub const SHADER_PYRO_PARTICLES: usize = 32;
pub const SHADER_WARP_RINGS: usize = 8;

pub const SHADER_FLAG_OVERWRITE_SEED: u32 = 1 << 0;
pub const SHADER_FLAG_RETRO_GRID: u32 = 1 << 1;

/// Shared CPU/GPU uniform struct (144 bytes, 16-byte aligned, pure u32/f32 for WGSL portability).
#[repr(C)]
#[derive(Clone, Copy, Debug, Pod, Zeroable)]
pub struct ShaderRenderUniforms {
    pub frame_lo: u32,
    pub frame_hi: u32,
    pub waveform_seq_lo: u32,
    pub waveform_seq_hi: u32,
    pub viewport_width: u32,
    pub viewport_height: u32,
    pub wave_id: u32,
    pub feedback_id: u32,
    pub translation_id: u32,
    pub display_id: u32,
    pub table_id: u32,
    pub palette_id: u32,
    pub palette_modulation: u32,
    pub render_flags: u32,
    pub intensity: f32,
    pub warp: f32,
    pub rotation: f32,
    pub diffusion: f32,
    pub decay: f32,
    pub symmetry: f32,
    pub rms: f32,
    pub peak: f32,
    pub bass: f32,
    pub mid: f32,
    pub treble: f32,
    pub flux: f32,
    pub transient: f32,
    pub center_x: f32,
    pub center_y: f32,
    pub audio_influence: f32,
    pub speed: f32,
    pub sim_time: f32,
    pub artistic_gamma: f32,
    pub gamma_lift: f32,
    pub _pad0: f32,
    pub _pad1: f32,
}

impl Default for ShaderRenderUniforms {
    fn default() -> Self {
        Self {
            artistic_gamma: 1.0,
            gamma_lift: 1.0,
            ..Self::zeroed()
        }
    }
}

impl ShaderRenderUniforms {
    pub fn from_config(
        config: &RenderConfiguration,
        frame: u64,
        viewport_width: u32,
        viewport_height: u32,
        features: &AudioFeatureFrame,
        waveform_sequence: u64,
        sim_time: Option<f32>,
        effective_speed: Option<f32>,
    ) -> Self {
        let p = &config.parameters;
        let m = &config.audio_mapping;
        let influence = bounded01(p.audio_influence);
        let speed = effective_speed.unwrap_or_else(|| p.speed_multiplier());
        let resolved_sim_time = sim_time.unwrap_or_else(|| (frame as f32) * speed);
        let mut flags = 0u32;
        if config.overwrite_seeding {
            flags |= SHADER_FLAG_OVERWRITE_SEED;
        }
        if config.retro_grid {
            flags |= SHADER_FLAG_RETRO_GRID;
        }
        Self {
            frame_lo: (frame & 0xFFFF_FFFF) as u32,
            frame_hi: (frame >> 32) as u32,
            waveform_seq_lo: (waveform_sequence & 0xFFFF_FFFF) as u32,
            waveform_seq_hi: (waveform_sequence >> 32) as u32,
            viewport_width,
            viewport_height,
            wave_id: config.wave_effect.shader_id(),
            feedback_id: config.feedback_effect.shader_id(),
            translation_id: config.translation_map.shader_id(),
            display_id: config.display_transform.shader_id(),
            table_id: config.color_table.shader_id(),
            palette_id: config.palette.shader_id(),
            palette_modulation: if config.palette_modulation { 1 } else { 0 },
            render_flags: flags,
            intensity: p.intensity,
            warp: p.warp,
            rotation: p.rotation,
            diffusion: p.diffusion,
            decay: p.decay,
            symmetry: p.symmetry,
            rms: bounded01(features.rms * m.rms * influence),
            peak: bounded01(features.peak * m.peak * influence),
            bass: bounded01(features.bass * m.bass * influence),
            mid: bounded01(features.mid * m.mid * influence),
            treble: bounded01(features.treble * m.treble * influence),
            flux: bounded01(features.flux * m.flux * influence),
            transient: bounded01(features.transient * m.transient * influence),
            center_x: bounded01(p.center_x),
            center_y: bounded01(p.center_y),
            audio_influence: influence,
            speed: if speed.is_finite() { speed } else { 0.5 },
            sim_time: if resolved_sim_time.is_finite() {
                resolved_sim_time
            } else {
                0.0
            },
            artistic_gamma: bounded_gamma(p.artistic_gamma),
            gamma_lift: bounded_gamma(p.gamma_lift),
            _pad0: 0.0,
            _pad1: 0.0,
        }
    }
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Pod, Zeroable)]
pub struct ShaderWaveformBuffer {
    pub left: [f32; SHADER_WAVEFORM_SAMPLES],
    pub right: [f32; SHADER_WAVEFORM_SAMPLES],
}

impl Default for ShaderWaveformBuffer {
    fn default() -> Self {
        Self::zeroed()
    }
}

#[repr(C)]
#[derive(Clone, Copy, Debug, Pod, Zeroable)]
pub struct ShaderWaveState {
    pub scan_phase: f32,
    pub scan_velocity: f32,
    pub lightning_phase: f32,
    pub reserved0: f32,
    pub lightning_points: [[f32; 4]; SHADER_LIGHTNING_POINTS],
    pub fire_flies: [[f32; 4]; 2],
    pub fire_fly_trail: [[f32; 4]; SHADER_TRAIL_POINTS],
    pub zippy: [[f32; 4]; 2],
    pub zippy_trail: [[f32; 4]; SHADER_TRAIL_POINTS],
    pub pyro_particles: [[f32; 4]; SHADER_PYRO_PARTICLES],
    pub pyro_meta: [[f32; 4]; SHADER_PYRO_PARTICLES],
    pub warp_rings: [[f32; 4]; SHADER_WARP_RINGS],
    pub warp_meta: [[f32; 4]; SHADER_WARP_RINGS],
}

impl Default for ShaderWaveState {
    fn default() -> Self {
        Self::zeroed()
    }
}

fn bounded01(v: f32) -> f32 {
    if v.is_finite() {
        v.clamp(0.0, 1.0)
    } else {
        0.0
    }
}

fn bounded_gamma(v: f32) -> f32 {
    if v.is_finite() {
        v.clamp(0.40, 2.20)
    } else {
        1.0
    }
}

const _: () = {
    assert!(std::mem::size_of::<ShaderRenderUniforms>() == 144);
    assert!(std::mem::size_of::<ShaderRenderUniforms>() % 16 == 0);
    assert!(std::mem::size_of::<ShaderWaveformBuffer>() == 640 * 4);
    assert!(std::mem::size_of::<ShaderWaveState>() % 16 == 0);
};
