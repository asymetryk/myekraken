const SHADER_WAVEFORM_SAMPLES: u32 = 320u;
const SHADER_LIGHTNING_POINTS: u32 = 16u;
const SHADER_TRAIL_POINTS: u32 = 16u;
const SHADER_PYRO_PARTICLES: u32 = 32u;
const SHADER_WARP_RINGS: u32 = 8u;

const SHADER_FLAG_OVERWRITE_SEED: u32 = 1u;
const SHADER_FLAG_RETRO_GRID: u32 = 2u;

const K_VIRTUAL_GRID: vec2<f32> = vec2<f32>(320.0, 200.0);
const K_TWO_PI: f32 = 6.2831853;

struct Uniforms {
    frame_lo: u32,
    frame_hi: u32,
    waveform_seq_lo: u32,
    waveform_seq_hi: u32,
    viewport_width: u32,
    viewport_height: u32,
    wave_id: u32,
    feedback_id: u32,
    translation_id: u32,
    display_id: u32,
    table_id: u32,
    palette_id: u32,
    palette_modulation: u32,
    render_flags: u32,
    intensity: f32,
    warp: f32,
    rotation: f32,
    diffusion: f32,
    decay: f32,
    symmetry: f32,
    rms: f32,
    peak: f32,
    bass: f32,
    mid: f32,
    treble: f32,
    flux: f32,
    transient: f32,
    center_x: f32,
    center_y: f32,
    audio_influence: f32,
    speed: f32,
    sim_time: f32,
    artistic_gamma: f32,
    gamma_lift: f32,
    _pad0: f32,
    _pad1: f32,
};

struct WaveformBuffer {
    left: array<f32, 320>,
    right: array<f32, 320>,
};

struct WaveState {
    scan_phase: f32,
    scan_velocity: f32,
    lightning_phase: f32,
    reserved0: f32,
    lightning_points: array<vec4<f32>, 16>,
    fire_flies: array<vec4<f32>, 2>,
    fire_fly_trail: array<vec4<f32>, 16>,
    zippy: array<vec4<f32>, 2>,
    zippy_trail: array<vec4<f32>, 16>,
    pyro_particles: array<vec4<f32>, 32>,
    pyro_meta: array<vec4<f32>, 32>,
    warp_rings: array<vec4<f32>, 8>,
    warp_meta: array<vec4<f32>, 8>,
};

// Group 0: common per-pass bindings
@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var linear_sampler: sampler;
@group(0) @binding(2) var nearest_sampler: sampler;

// Group 1: pass-specific textures & storage buffers
@group(1) @binding(0) var input_tex: texture_2d<f32>;
@group(1) @binding(1) var output_scalar_tex: texture_storage_2d<rgba16float, write>;

// Wave pass extra bindings (group 2)
@group(2) @binding(0) var<storage, read> waveform: WaveformBuffer;
@group(2) @binding(1) var<storage, read> intensity_table: array<f32, 256>;
@group(2) @binding(2) var<storage, read> state: WaveState;

// Present pass bindings (group 1 alternate layout in separate entry point uses binding 1 as rgba8unorm + binding 2 as palette)
@group(1) @binding(2) var output_rgba_tex: texture_storage_2d<rgba8unorm, write>;
@group(1) @binding(3) var<storage, read> palette: array<vec4<f32>, 256>;

fn sample_field(tex: texture_2d<f32>, uv: vec2<f32>, retro: bool) -> f32 {
    if (retro) {
        return textureSampleLevel(tex, nearest_sampler, uv, 0.0).r;
    }
    return textureSampleLevel(tex, linear_sampler, uv, 0.0).r;
}

fn resolve_advected_uv(
    base_uv: vec2<f32>,
    src_uv: vec2<f32>,
    tex_size: vec2<f32>,
    frame_lo: u32,
    retro: bool
) -> vec2<f32> {
    if (!retro) {
        return src_uv;
    }
    let delta_px = (src_uv - base_uv) * tex_size;
    let f = f32(frame_lo & 1023u);
    let phase_x = fract(f * 0.61803399 + fract(base_uv.y * 17.0) * 0.25);
    let phase_y = fract(f * 0.75487767 + fract(base_uv.x * 19.0) * 0.25);
    let step_x = sign(delta_px.x) * floor(abs(delta_px.x) + phase_x);
    let step_y = sign(delta_px.y) * floor(abs(delta_px.y) + phase_y);
    return base_uv + vec2<f32>(step_x, step_y) / tex_size;
}

fn sample_wave(channel: u32, x: f32) -> f32 {
    let scaled = clamp(x, 0.0, 1.0) * f32(SHADER_WAVEFORM_SAMPLES - 1u);
    let i0 = min(SHADER_WAVEFORM_SAMPLES - 1u, u32(floor(scaled)));
    let i1 = min(SHADER_WAVEFORM_SAMPLES - 1u, i0 + 1u);
    let frac_t = scaled - f32(i0);
    let s0 = select(waveform.right[i0], waveform.left[i0], channel == 0u);
    let s1 = select(waveform.right[i1], waveform.left[i1], channel == 0u);
    return mix(s0, s1, frac_t);
}

fn lookup_table(amplitude: f32) -> f32 {
    let clamped = clamp(amplitude, 0.0, 1.0);
    let scaled = clamped * 255.0;
    let i0 = min(255u, u32(floor(scaled)));
    let i1 = min(255u, i0 + 1u);
    return mix(intensity_table[i0], intensity_table[i1], scaled - f32(i0));
}

fn dist_to_segment(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>) -> f32 {
    let pa = p - a;
    let ba = b - a;
    let denom = dot(ba, ba);
    var h = 0.0;
    if (denom > 1e-6) {
        h = clamp(dot(pa, ba) / denom, 0.0, 1.0);
    }
    return length(pa - ba * h);
}

@compute @workgroup_size(8, 8, 1)
fn translate_kernel(@builtin(global_invocation_id) gid: vec3<u32>) {
    let dims = textureDimensions(output_scalar_tex);
    if (gid.x >= dims.x || gid.y >= dims.y) {
        return;
    }
    let p = vec2<i32>(gid.xy);
    let uv = (vec2<f32>(gid.xy) + 0.5) / vec2<f32>(dims);
    let retro = (u.render_flags & SHADER_FLAG_RETRO_GRID) != 0u;
    if (u.translation_id == 0u) {
        let direct = sample_field(input_tex, uv, retro);
        textureStore(output_scalar_tex, p, vec4<f32>(direct, 0.0, 0.0, 1.0));
        return;
    }

    let center = vec2<f32>(u.center_x, u.center_y);
    let c = uv - center;
    let r = length(c);
    let speed = clamp(u.speed, 0.05, 2.5);
    let audio_surge = 0.40 + u.bass * 1.45 + u.flux * 0.80 + u.transient * 0.70;
    let strength = (0.006 + u.warp * 0.026) * audio_surge * speed;
    var src_uv = uv;

    switch (u.translation_id) {
        case 1u: {
            let angle = strength * 2.2 / (r + 0.18);
            let s = sin(angle);
            let cs = cos(angle);
            src_uv = vec2<f32>(cs * c.x - s * c.y, s * c.x + cs * c.y) + center;
        }
        case 2u: {
            src_uv = c * (1.0 - strength * 1.15) + center;
        }
        case 3u: {
            src_uv = c * (1.0 + strength * 1.15) + center;
        }
        case 4u: {
            let angle = strength * 1.75;
            let s = sin(angle);
            let cs = cos(angle);
            let rotated = vec2<f32>(cs * c.x - s * c.y, s * c.x + cs * c.y);
            let radial_pull = (r - 0.28) * strength * 0.90;
            var dir = vec2<f32>(0.0);
            if (r > 0.0001) {
                dir = rotated / r;
            }
            src_uv = rotated - dir * radial_pull + center;
        }
        case 5u: {
            let angle = strength * 1.15 / (r + 0.22);
            let s = sin(angle);
            let cs = cos(angle);
            let twisted = vec2<f32>(cs * c.x - s * c.y, s * c.x + cs * c.y);
            let zoom = 1.0 - strength * (0.90 + 0.35 * sin(u.sim_time * 0.03));
            src_uv = twisted * zoom + center;
        }
        case 6u: {
            let wave_val = sin(r * 28.0 - u.sim_time * 0.14) * strength * 0.60;
            var dir = vec2<f32>(0.0);
            if (r > 0.0001) {
                dir = c / r;
            }
            src_uv = uv - dir * wave_val;
        }
        default: {}
    }

    let tex_size = vec2<f32>(textureDimensions(input_tex));
    let advected_uv = resolve_advected_uv(uv, src_uv, tex_size, u.frame_lo, retro);
    let sampled = sample_field(input_tex, clamp(advected_uv, vec2<f32>(0.001), vec2<f32>(0.999)), retro);
    textureStore(output_scalar_tex, p, vec4<f32>(sampled, 0.0, 0.0, 1.0));
}

@compute @workgroup_size(8, 8, 1)
fn feedback_kernel(@builtin(global_invocation_id) gid: vec3<u32>) {
    let dims = textureDimensions(output_scalar_tex);
    if (gid.x >= dims.x || gid.y >= dims.y) {
        return;
    }
    let p = vec2<i32>(gid.xy);
    let uv = (vec2<f32>(gid.xy) + 0.5) / vec2<f32>(dims);
    let tex_size = vec2<f32>(textureDimensions(input_tex));
    let texel = 1.0 / K_VIRTUAL_GRID;
    let retro = (u.render_flags & SHADER_FLAG_RETRO_GRID) != 0u;
    let speed = clamp(u.speed, 0.05, 2.5);
    let base_decay = mix(0.80, 0.992, u.decay);
    let decay = pow(base_decay, speed);
    let raw_diffusion = clamp(u.diffusion * 0.80 + u.transient * 0.22 + u.flux * 0.10, 0.0, 0.92);
    let diffusion_mix = clamp(1.0 - pow(1.0 - raw_diffusion, speed), 0.0, 0.92);
    let flow_scale = (0.45 + u.warp * 1.75) * (0.45 + u.bass * 1.50 + u.flux * 0.70 + u.transient * 0.90) * speed;
    var value = 0.0;

    switch (u.feedback_id) {
        case 1u: {
            let src = resolve_advected_uv(uv, uv + vec2<f32>(0.0, texel.y * flow_scale), tex_size, u.frame_lo, retro);
            let c = sample_field(input_tex, src, retro);
            let n = (
                sample_field(input_tex, src + vec2<f32>(texel.x, 0.0), retro) +
                sample_field(input_tex, src - vec2<f32>(texel.x, 0.0), retro) +
                sample_field(input_tex, src + vec2<f32>(0.0, texel.y * 1.5), retro) +
                sample_field(input_tex, src - vec2<f32>(0.0, texel.y * 0.5), retro)
            ) * 0.25;
            value = mix(c, n, max(0.30 * min(1.0, speed), diffusion_mix)) * decay;
        }
        case 2u: {
            let angle = (u.rotation - 0.5) * K_TWO_PI;
            let dir = vec2<f32>(cos(angle), sin(angle));
            let src = resolve_advected_uv(uv, uv - dir * texel * flow_scale * 1.25, tex_size, u.frame_lo, retro);
            let perp = vec2<f32>(-dir.y, dir.x) * texel;
            let c = sample_field(input_tex, src, retro);
            let streak = (
                sample_field(input_tex, src - dir * texel, retro) +
                sample_field(input_tex, src + dir * texel * 0.5, retro) +
                sample_field(input_tex, src + perp, retro) +
                sample_field(input_tex, src - perp, retro)
            ) * 0.25;
            value = mix(c, streak, max(0.32 * min(1.0, speed), diffusion_mix)) * decay;
        }
        case 3u: {
            let shimmer = sin(uv.x * 24.0 + u.sim_time * 0.06) * texel.y * (0.8 + u.warp * 1.6) * speed;
            let up_uv = resolve_advected_uv(uv, uv + vec2<f32>(0.0, texel.y * 1.2 * speed + shimmer), tex_size, u.frame_lo, retro);
            let down_uv = resolve_advected_uv(uv, uv - vec2<f32>(0.0, texel.y * 1.2 * speed - shimmer), tex_size, u.frame_lo, retro);
            let up = sample_field(input_tex, up_uv, retro);
            let down = sample_field(input_tex, down_uv, retro);
            let left = sample_field(input_tex, uv - vec2<f32>(texel.x, 0.0), retro);
            let right = sample_field(input_tex, uv + vec2<f32>(texel.x, 0.0), retro);
            let center = sample_field(input_tex, uv, retro);
            let dual_vertical = (up + down) * 0.42 + (left + right) * 0.08;
            value = mix(center, dual_vertical, max(0.45 * min(1.0, speed), diffusion_mix)) * decay;
        }
        case 4u: {
            let src = resolve_advected_uv(uv, uv - vec2<f32>(0.0, texel.y * 0.45 * flow_scale), tex_size, u.frame_lo, retro);
            let lateral = (
                sample_field(input_tex, src - vec2<f32>(texel.x * 2.0, 0.0), retro) +
                sample_field(input_tex, src - vec2<f32>(texel.x, 0.0), retro) +
                sample_field(input_tex, src + vec2<f32>(texel.x, 0.0), retro) +
                sample_field(input_tex, src + vec2<f32>(texel.x * 2.0, 0.0), retro)
            ) * 0.25;
            let center = sample_field(input_tex, src, retro);
            let vertical_profile = pow(mix(0.92, 1.0, uv.y), speed);
            value = mix(center, lateral, max(0.50 * min(1.0, speed), diffusion_mix)) * decay * vertical_profile;
        }
        case 5u: {
            let spread = (1.0 + u.warp * 1.8) * max(0.35, speed);
            let a = sample_field(input_tex, uv + vec2<f32>(texel.x * spread, 0.0), retro);
            let b = sample_field(input_tex, uv - vec2<f32>(texel.x * spread, 0.0), retro);
            let c = sample_field(input_tex, uv + vec2<f32>(0.0, texel.y * spread), retro);
            let d = sample_field(input_tex, uv - vec2<f32>(0.0, texel.y * spread), retro);
            let qa = u32(clamp(a, 0.0, 1.0) * 255.0);
            let qb = u32(clamp(b, 0.0, 1.0) * 255.0);
            let qc = u32(clamp(c, 0.0, 1.0) * 255.0);
            let qd = u32(clamp(d, 0.0, 1.0) * 255.0);
            let bit_mix = f32((qa | qb | qc | qd) & 255u) / 255.0;
            let max_tap = max(max(a, b), max(c, d));
            value = max(0.0, mix(max_tap, bit_mix, 0.55) * decay - 0.018 * speed);
        }
        case 6u: {
            let row_band = sin(uv.y * 54.0 + u.sim_time * 0.12);
            let shear_x = row_band * texel.x * (1.2 + u.warp * 3.0) * speed;
            let uv1 = resolve_advected_uv(uv, uv + vec2<f32>(shear_x, texel.y * 0.35 * speed), tex_size, u.frame_lo, retro);
            let uv2 = resolve_advected_uv(uv, uv - vec2<f32>(shear_x * 0.5, texel.y * 0.35 * speed), tex_size, u.frame_lo, retro);
            let s1 = sample_field(input_tex, uv1, retro);
            let s2 = sample_field(input_tex, uv2, retro);
            value = (s1 + s2) * 0.5 * decay;
        }
        case 7u: {
            let center = sample_field(input_tex, uv, retro);
            let fade_decay = pow(mix(0.70, 0.96, u.decay), speed);
            value = center * fade_decay;
        }
        case 8u: {
            let sway = sin(uv.y * 9.0 - u.sim_time * 0.055 + sin(uv.x * 6.5 + u.sim_time * 0.025) * 1.4)
                + 0.45 * sin(uv.x * 15.0 + uv.y * 5.0 - u.sim_time * 0.045);
            let column_lift = 0.72 + 0.62 * (0.5 + 0.5 * sin(uv.x * 10.5 - u.sim_time * 0.03 + cos(uv.y * 4.0)));
            let drift = vec2<f32>(
                sway * texel.x * (0.85 + u.warp * 1.75) * speed,
                texel.y * flow_scale * 1.30 * column_lift
            );
            let src = resolve_advected_uv(uv, uv + drift, tex_size, u.frame_lo, retro);
            let c = sample_field(input_tex, src, retro);
            let n = (
                sample_field(input_tex, src + vec2<f32>(texel.x * 1.15, texel.y * 0.5), retro) +
                sample_field(input_tex, src - vec2<f32>(texel.x * 1.15, -texel.y * 0.5), retro) +
                sample_field(input_tex, src + vec2<f32>(0.0, texel.y * 1.6), retro) +
                sample_field(input_tex, src - vec2<f32>(0.0, texel.y * 0.4), retro)
            ) * 0.25;
            let cool_wave = 0.5 + 0.5 * cos(uv.x * 29.0 + uv.y * 19.0 - u.sim_time * 0.09);
            let cooled = mix(c, n, max(0.34 * min(1.0, speed), diffusion_mix)) * decay - 0.008 * cool_wave * speed;
            value = max(0.0, cooled);
        }
        case 9u: {
            let row_index = floor(uv.y * K_VIRTUAL_GRID.y);
            let row_jitter = fract(sin(row_index * 12.9898 + floor(u.sim_time * 0.45) * 4.1414) * 43758.5453) - 0.5;
            let terrace_wave = sin(uv.y * 38.0 + u.sim_time * 0.11) * 1.25 + row_jitter * 1.9;
            let src = resolve_advected_uv(
                uv,
                uv + vec2<f32>(
                    terrace_wave * texel.x * (0.75 + u.warp * 2.1) * speed,
                    texel.y * flow_scale * 0.92
                ),
                tex_size,
                u.frame_lo,
                retro
            );
            let c = sample_field(input_tex, src, retro);
            let smear = (
                sample_field(input_tex, src - vec2<f32>(texel.x * 2.4, 0.0), retro) +
                sample_field(input_tex, src - vec2<f32>(texel.x * 1.1, 0.0), retro) +
                sample_field(input_tex, src + vec2<f32>(texel.x * 1.1, 0.0), retro) +
                sample_field(input_tex, src + vec2<f32>(texel.x * 2.4, 0.0), retro)
            ) * 0.25;
            let blended = mix(c, smear, max(0.58 * min(1.0, speed), diffusion_mix)) * decay;
            value = max(0.0, blended - 0.0055 * speed);
        }
        default: {
            let spread = (1.0 + u.warp * 1.15) * max(0.45, speed);
            let center = textureSampleLevel(input_tex, nearest_sampler, uv, 0.0).r;
            let n_l = textureSampleLevel(input_tex, nearest_sampler, uv - vec2<f32>(texel.x * spread, 0.0), 0.0).r;
            let n_r = textureSampleLevel(input_tex, nearest_sampler, uv + vec2<f32>(texel.x * spread, 0.0), 0.0).r;
            let n_u = textureSampleLevel(input_tex, nearest_sampler, uv - vec2<f32>(0.0, texel.y * spread), 0.0).r;
            let n_d = textureSampleLevel(input_tex, nearest_sampler, uv + vec2<f32>(0.0, texel.y * spread), 0.0).r;
            let edge_max = max(max(n_l, n_r), max(n_u, n_d));
            let edge_min = min(min(n_l, n_r), min(n_u, n_d));
            let contrast = edge_max - edge_min;
            let q_c = u32(clamp(center, 0.0, 1.0) * 255.0);
            let q_x = u32(clamp(edge_max, 0.0, 1.0) * 255.0);
            let q_m = u32(clamp(edge_min, 0.0, 1.0) * 255.0);
            let speckle = f32(((q_c ^ q_x) | (q_m & 63u)) & 255u) / 255.0;
            let sculpted = mix(max(center * 0.92, edge_max * 0.96), speckle, step(0.18, contrast) * 0.42);
            let next_val = sculpted * decay - 0.012 * speed;
            value = select(next_val, 0.0, next_val < 0.022);
        }
    }

    textureStore(output_scalar_tex, p, vec4<f32>(clamp(value, 0.0, 1.0), 0.0, 0.0, 1.0));
}

@compute @workgroup_size(8, 8, 1)
fn wave_kernel(@builtin(global_invocation_id) gid: vec3<u32>) {
    let dims = textureDimensions(output_scalar_tex);
    if (gid.x >= dims.x || gid.y >= dims.y) {
        return;
    }
    let p = vec2<i32>(gid.xy);
    let uv = (vec2<f32>(gid.xy) + 0.5) / vec2<f32>(dims);
    let center = vec2<f32>(u.center_x, u.center_y);
    let angle = (u.rotation - 0.5) * K_TWO_PI;
    let cs = cos(angle);
    let sn = sin(angle);
    let centered = uv - center;
    let rotated = vec2<f32>(cs * centered.x - sn * centered.y, sn * centered.x + cs * centered.y);
    let c = mix(rotated, abs(rotated), u.symmetry);
    let seed_uv = c + 0.5;

    let influence = clamp(u.audio_influence, 0.0, 1.0);
    let left = sample_wave(0u, seed_uv.x) * influence;
    let right = sample_wave(1u, seed_uv.x) * influence;
    let wave_mag = max(abs(left), abs(right));
    let audio_energy = clamp(max(wave_mag, max(u.rms, max(u.peak, u.transient))), 0.0, 1.0);
    let dynamic_floor = mix(0.26, 0.04, influence);
    let thickness_boost = 1.0 + u.bass * 0.75 + u.transient * 0.95;
    let amplitude = clamp((abs(left) + abs(right)) * 0.55 + u.rms * 0.45, 0.0, 1.0);

    var coverage = 0.0;
    var sample_intensity = amplitude;

    switch (u.wave_id) {
        case 1u: {
            let dx = 1.0 / f32(SHADER_WAVEFORM_SAMPLES - 1u);
            let x0 = clamp(floor(seed_uv.x / dx) * dx, 0.0, 1.0 - dx);
            let x1 = x0 + dx;
            let l0 = sample_wave(0u, x0) * influence;
            let l1 = sample_wave(0u, x1) * influence;
            let r0 = sample_wave(1u, x0) * influence;
            let r1 = sample_wave(1u, x1) * influence;
            let gain_y = 0.36 + u.bass * 0.10;
            let stereo_offset = 0.035 * clamp(abs(left - right) * 2.0, 0.0, 1.0);
            let d_left = dist_to_segment(seed_uv, vec2<f32>(x0, 0.5 - stereo_offset + l0 * gain_y), vec2<f32>(x1, 0.5 - stereo_offset + l1 * gain_y));
            let d_right = dist_to_segment(seed_uv, vec2<f32>(x0, 0.5 + stereo_offset + r0 * gain_y), vec2<f32>(x1, 0.5 + stereo_offset + r1 * gain_y));
            let core_w = 0.011 * thickness_boost;
            let halo_w = 0.028 * thickness_boost;
            let trace_l = smoothstep(core_w, 0.0015, d_left) + 0.35 * smoothstep(halo_w, 0.005, d_left);
            let trace_r = smoothstep(core_w, 0.0015, d_right) + 0.35 * smoothstep(halo_w, 0.005, d_right);
            coverage = clamp(max(trace_l, trace_r), 0.0, 1.0) * smoothstep(0.01, 0.09, max(audio_energy, dynamic_floor));
            sample_intensity = clamp(dynamic_floor + wave_mag * 0.72 + u.rms * 0.35 + u.transient * 0.35, 0.0, 1.0);
        }
        case 2u: {
            let center_bin = clamp(i32(round(seed_uv.x * f32(SHADER_WAVEFORM_SAMPLES - 1u))), 0, i32(SHADER_WAVEFORM_SAMPLES - 1u));
            var best = 0.0;
            var best_amp = 0.0;
            let dot_r = 0.010 * thickness_boost;
            for (var offset: i32 = -1; offset <= 1; offset = offset + 1) {
                let idx = u32(clamp(center_bin + offset, 0, i32(SHADER_WAVEFORM_SAMPLES - 1u)));
                let bx = (f32(idx) + 0.5) / f32(SHADER_WAVEFORM_SAMPLES);
                let sl = waveform.left[idx] * influence;
                let sr = waveform.right[idx] * influence;
                let dl = length(seed_uv - vec2<f32>(bx, 0.5 + sl * 0.42));
                let dr = length(seed_uv - vec2<f32>(bx, 0.5 + sr * 0.42));
                let dot_l = smoothstep(dot_r, 0.0015, dl);
                let dot_r_val = smoothstep(dot_r, 0.0015, dr);
                if (dot_l > best) { best = dot_l; best_amp = abs(sl); }
                if (dot_r_val > best) { best = dot_r_val; best_amp = abs(sr); }
            }
            coverage = best * smoothstep(0.01, 0.08, max(audio_energy, dynamic_floor));
            sample_intensity = clamp(dynamic_floor + best_amp * 0.80 + u.peak * 0.25 + u.transient * 0.30, 0.0, 1.0);
        }
        case 3u: {
            var band_boost = u.treble;
            if (seed_uv.x < 0.33) {
                band_boost = u.bass;
            } else if (seed_uv.x < 0.66) {
                band_boost = u.mid;
            }
            let up_h = clamp(abs(left) * 0.34 + band_boost * 0.24, 0.008, 0.48);
            let down_h = clamp(abs(right) * 0.34 + band_boost * 0.24, 0.008, 0.48);
            let dy = seed_uv.y - 0.5;
            var spike_mask = 0.0;
            var norm_dist = 0.0;
            if (dy <= 0.0) {
                let d = -dy;
                spike_mask = smoothstep(up_h, max(0.0, up_h - 0.018), d);
                norm_dist = clamp(d / max(0.04, up_h), 0.0, 1.0);
            } else {
                let d = dy;
                spike_mask = smoothstep(down_h, max(0.0, down_h - 0.018), d);
                norm_dist = clamp(d / max(0.04, down_h), 0.0, 1.0);
            }
            let tooth = smoothstep(0.32, 0.12, abs(fract(seed_uv.x * 64.0) - 0.5));
            coverage = spike_mask * (0.45 + 0.55 * tooth) * smoothstep(0.01, 0.08, max(audio_energy, dynamic_floor));
            sample_intensity = clamp(dynamic_floor + norm_dist * 0.65 + band_boost * 0.35 + u.transient * 0.30, 0.0, 1.0);
        }
        case 4u: {
            var min_dist = 10.0;
            var hit_amp = 0.0;
            let scale = (0.36 + u.bass * 0.14) * influence;
            for (var i: u32 = 0u; i < SHADER_WAVEFORM_SAMPLES - 4u; i = i + 4u) {
                let a = vec2<f32>(waveform.left[i], waveform.right[i]) * scale;
                let b = vec2<f32>(waveform.left[i + 4u], waveform.right[i + 4u]) * scale;
                let d = dist_to_segment(c, a, b);
                if (d < min_dist) {
                    min_dist = d;
                    hit_amp = length(a + b) * 0.5;
                }
            }
            let lw = 0.012 * thickness_boost;
            coverage = clamp(smoothstep(lw, 0.0015, min_dist) + 0.30 * smoothstep(lw * 2.3, 0.006, min_dist), 0.0, 1.0);
            sample_intensity = clamp(dynamic_floor + hit_amp * 1.65 + u.mid * 0.35 + u.transient * 0.30, 0.0, 1.0);
        }
        case 5u: {
            let sweep_pos = state.scan_phase;
            let sample_along = sample_wave(0u, seed_uv.y) * influence;
            let sample_stereo = sample_wave(1u, seed_uv.y) * influence;
            let displaced_x = fract(sweep_pos + sample_along * (0.14 + u.bass * 0.10));
            let dx_wrap = min(abs(seed_uv.x - displaced_x), 1.0 - abs(seed_uv.x - displaced_x));
            let core = smoothstep(0.014 * thickness_boost, 0.002, dx_wrap);
            let ribbon = smoothstep(0.042 * thickness_boost, 0.004, dx_wrap) * (0.20 + 0.80 * abs(sample_stereo));
            coverage = clamp(max(core, ribbon), 0.0, 1.0);
            sample_intensity = clamp(dynamic_floor + max(abs(sample_along), abs(sample_stereo)) * 0.75 + u.flux * 0.30 + u.transient * 0.25, 0.0, 1.0);
        }
        case 6u: {
            var min_dist = 10.0;
            var bolt_bright = 0.0;
            for (var i: u32 = 0u; i < SHADER_LIGHTNING_POINTS - 1u; i = i + 1u) {
                let a = state.lightning_points[i].xy;
                let b = state.lightning_points[i + 1u].xy;
                let d = dist_to_segment(seed_uv, a, b);
                if (d < min_dist) {
                    min_dist = d;
                    bolt_bright = max(state.lightning_points[i].z, state.lightning_points[i + 1u].z);
                }
            }
            let fork_ripple = sin(seed_uv.x * 48.0 + state.lightning_phase * 3.0) * 0.008 * (0.2 + u.treble * 1.4);
            let d_mod = max(0.0, min_dist - abs(fork_ripple));
            let core = smoothstep(0.011 * thickness_boost, 0.0015, d_mod);
            let glow = 0.45 * smoothstep(0.032 * thickness_boost, 0.004, d_mod);
            coverage = clamp(core + glow, 0.0, 1.0);
            sample_intensity = clamp(bolt_bright * 0.78 + u.transient * 0.50 + u.treble * 0.35, 0.0, 1.0);
        }
        case 7u: {
            var best = 0.0;
            var best_bright = 0.0;
            for (var i: u32 = 0u; i < SHADER_TRAIL_POINTS; i = i + 1u) {
                let node = state.fire_fly_trail[i];
                var delta = abs(seed_uv - node.xy);
                delta = min(delta, vec2<f32>(1.0) - delta);
                let d = length(delta);
                let radius = select(0.014 * node.z + 0.004, 0.018 + u.peak * 0.024 + u.transient * 0.014, i == 0u || i == 8u);
                let glow = smoothstep(radius, radius * 0.12, d) * node.z;
                if (glow > best) {
                    best = glow;
                    best_bright = node.w;
                }
            }
            let head_l = state.fire_flies[0].xy;
            let head_r = state.fire_flies[1].xy;
            let spark_l = fract(head_l + vec2<f32>(left, right) * 0.11);
            let spark_r = fract(head_r + vec2<f32>(-right, left) * 0.11);
            let dl = min(abs(seed_uv - spark_l), vec2<f32>(1.0) - abs(seed_uv - spark_l));
            let dr = min(abs(seed_uv - spark_r), vec2<f32>(1.0) - abs(seed_uv - spark_r));
            let s_l = smoothstep(0.016 * thickness_boost, 0.002, length(dl));
            let s_r = smoothstep(0.016 * thickness_boost, 0.002, length(dr));
            coverage = clamp(max(best, max(s_l, s_r) * 0.90), 0.0, 1.0);
            sample_intensity = clamp(max(best_bright, dynamic_floor + amplitude * 0.78 + u.transient * 0.35), 0.0, 1.0);
        }
        case 8u: {
            var min_dist = 10.0;
            var hit_bright = 0.0;
            for (var group_idx: u32 = 0u; group_idx < 2u; group_idx = group_idx + 1u) {
                let base = group_idx * 8u;
                for (var i: u32 = 0u; i < 7u; i = i + 1u) {
                    let na = state.zippy_trail[base + i];
                    let nb = state.zippy_trail[base + i + 1u];
                    if (length(nb.xy - na.xy) > 0.35) { continue; }
                    let d = dist_to_segment(seed_uv, na.xy, nb.xy);
                    if (d < min_dist) {
                        min_dist = d;
                        hit_bright = na.w * na.z;
                    }
                }
            }
            let head_l = smoothstep(0.018 * thickness_boost, 0.003, length(seed_uv - state.zippy[0].xy));
            let head_r = smoothstep(0.018 * thickness_boost, 0.003, length(seed_uv - state.zippy[1].xy));
            let ribbon = smoothstep(0.013 * thickness_boost, 0.002, min_dist) + 0.35 * smoothstep(0.028 * thickness_boost, 0.005, min_dist);
            coverage = clamp(max(ribbon, max(head_l, head_r)), 0.0, 1.0);
            sample_intensity = clamp(max(hit_bright, dynamic_floor + u.flux * 0.60 + amplitude * 0.45 + u.transient * 0.30), 0.0, 1.0);
        }
        case 9u: {
            let r = length(c);
            let theta = atan2(c.y, c.x);
            let u_theta = fract(theta / K_TWO_PI + 0.5);
            let wave_mod = sample_wave(0u, u_theta) * 0.09 * influence;
            let phase = u.sim_time * (0.025 + u.warp * 0.03);
            let petals1 = 3.0 + floor(u.mid * 5.0);
            let petals2 = 5.0 + floor(u.treble * 5.0);
            let r_target = (0.10 + u.bass * 0.24 + u.transient * 0.08)
                + 0.095 * sin(petals1 * theta + phase) * (0.20 + u.mid * 1.15)
                + 0.060 * cos(petals2 * theta - phase * 1.3) * (0.20 + u.treble * 1.15)
                + wave_mod;
            let d1 = abs(r - abs(r_target));
            let d2 = abs(r - abs(r_target * 0.58));
            let ring1 = smoothstep(0.013 * thickness_boost, 0.002, d1) + 0.30 * smoothstep(0.030 * thickness_boost, 0.005, d1);
            let ring2 = smoothstep(0.011 * thickness_boost, 0.002, d2) * 0.75;
            coverage = clamp(max(ring1, ring2), 0.0, 1.0);
            sample_intensity = clamp(dynamic_floor + u.bass * 0.42 + u.mid * 0.35 + u.treble * 0.35 + abs(wave_mod) * 3.5 + u.transient * 0.35, 0.0, 1.0);
        }
        case 10u: {
            var best = 0.0;
            var best_bright = 0.0;
            for (var i: u32 = 0u; i < SHADER_PYRO_PARTICLES; i = i + 1u) {
                let pmeta = state.pyro_meta[i];
                if (pmeta.w < 0.5) { continue; }
                let part = state.pyro_particles[i];
                let head = part.xy;
                let tail = head - part.zw * 0.035;
                let d = dist_to_segment(seed_uv, head, tail);
                let spark = smoothstep(pmeta.z * 1.4, pmeta.z * 0.15, d) * pmeta.x;
                if (spark > best) {
                    best = spark;
                    best_bright = pmeta.y * (0.35 + 0.65 * pmeta.x);
                }
            }
            coverage = clamp(best, 0.0, 1.0);
            sample_intensity = clamp(best_bright + u.transient * 0.25, 0.0, 1.0);
        }
        case 11u: {
            let r = length(c);
            let theta = atan2(c.y, c.x);
            let u_theta = fract(theta / K_TWO_PI + 0.5);
            let audio_wobble = sample_wave(0u, u_theta) * 0.025 * influence;
            var best = 0.0;
            var best_bright = 0.0;
            for (var i: u32 = 0u; i < SHADER_WARP_RINGS; i = i + 1u) {
                let wmeta = state.warp_meta[i];
                if (wmeta.w < 0.5) { continue; }
                let ring = state.warp_rings[i];
                let spoke_mod = 1.0 + 0.09 * cos(wmeta.z * (theta - ring.y));
                let target_r = ring.x * spoke_mod + audio_wobble;
                let d = abs(r - target_r);
                let ring_glow = (smoothstep(wmeta.y, wmeta.y * 0.15, d) + 0.30 * smoothstep(wmeta.y * 2.4, wmeta.y * 0.3, d)) * wmeta.x;
                if (ring_glow > best) {
                    best = ring_glow;
                    best_bright = clamp(0.35 + wmeta.x * 0.65, 0.0, 1.0);
                }
            }
            coverage = clamp(best, 0.0, 1.0);
            sample_intensity = clamp(best_bright + u.flux * 0.20, 0.0, 1.0);
        }
        case 12u: {
            let upper_amp = clamp(abs(left) * (0.28 + u.bass * 0.14) + u.rms * 0.045, 0.008, 0.44);
            let lower_amp = clamp(abs(right) * (0.28 + u.bass * 0.14) + u.rms * 0.045, 0.008, 0.44);
            let dy = seed_uv.y - 0.5;
            let limit = select(lower_amp, upper_amp, dy <= 0.0);
            let dist = abs(dy);
            let edge_width = select(0.014, 0.006, (u.render_flags & SHADER_FLAG_RETRO_GRID) != 0u);
            let fill_mask = smoothstep(limit, max(0.0, limit - edge_width), dist);
            let core_line = smoothstep(0.010 * thickness_boost, 0.002, dist);
            let norm_y = clamp(dist / max(0.015, limit), 0.0, 1.0);
            coverage = clamp(max(fill_mask, core_line), 0.0, 1.0) * smoothstep(0.01, 0.08, max(audio_energy, dynamic_floor));
            sample_intensity = clamp(mix(1.0, 0.72, norm_y) * (0.55 + 0.45 * max(audio_energy, dynamic_floor)) + core_line * 0.25, 0.0, 1.0);
        }
        default: {
            coverage = smoothstep(0.020, 0.0, abs(seed_uv.y - (0.5 + left * 0.38)));
            sample_intensity = amplitude;
        }
    }

    let table_mapped = lookup_table(sample_intensity);
    let seed = coverage * table_mapped;

    let silence = max(amplitude, max(u.peak, u.transient));
    let baseline = smoothstep(0.06, 0.0, silence) *
        smoothstep(0.014, 0.0, abs(length(centered) - 0.16 - 0.012 * sin(u.sim_time * 0.04))) * 0.08;

    let retained = textureLoad(input_tex, p, 0).r;
    let gain = 0.35 + u.intensity * 1.15;
    let overwrite = (u.render_flags & SHADER_FLAG_OVERWRITE_SEED) != 0u;
    var value = 0.0;
    if (overwrite) {
        let target_val = clamp(table_mapped * gain, 0.0, 1.0);
        let carved = mix(retained, target_val, clamp(coverage, 0.0, 1.0));
        value = clamp(max(carved, baseline * gain), 0.0, 1.0);
    } else {
        value = clamp(max(retained, (seed + baseline) * gain), 0.0, 1.0);
    }
    textureStore(output_scalar_tex, p, vec4<f32>(value, 0.0, 0.0, 1.0));
}

@compute @workgroup_size(8, 8, 1)
fn present_kernel(@builtin(global_invocation_id) gid: vec3<u32>) {
    let dims = textureDimensions(output_rgba_tex);
    if (gid.x >= dims.x || gid.y >= dims.y) {
        return;
    }
    let p = vec2<i32>(gid.xy);
    let uv = (vec2<f32>(gid.xy) + 0.5) / vec2<f32>(dims);
    let d = uv - 0.5;
    var q = uv;

    // All 9 DisplayTransform modes fold symmetrically around image center (0.5, 0.5).
    switch (u.display_id) {
        case 1u: { q = uv; }
        case 2u: { q = vec2<f32>(uv.x, 1.0 - uv.y); }
        case 3u: { q = vec2<f32>(0.5 + abs(d.x), uv.y); }
        case 4u: { q = vec2<f32>(0.5 - abs(d.x), uv.y); }
        case 5u: { q = vec2<f32>(0.5 + abs(d.x), 0.5 - abs(d.y)); }
        case 6u: { q = vec2<f32>(0.5 + d.y, 0.5 + abs(d.x)); }
        case 7u: { q = vec2<f32>(0.5 - d.y, 0.5 - abs(d.x)); }
        case 8u: {
            let ad = abs(d);
            let folded = select(vec2<f32>(ad.y, ad.x), vec2<f32>(ad.x, ad.y), ad.x > ad.y);
            q = vec2<f32>(0.5 + folded.x, 0.5 - folded.y);
        }
        case 9u: { q = vec2<f32>(uv.x, 0.5 - abs(d.y)); }
        default: { q = uv; }
    }

    let retro = (u.render_flags & SHADER_FLAG_RETRO_GRID) != 0u;
    let raw_intensity = clamp(sample_field(input_tex, clamp(q, vec2<f32>(0.0), vec2<f32>(1.0)), retro), 0.0, 1.0);
    let art_gamma = clamp(u.artistic_gamma, 0.25, 4.0);
    let intensity = select(pow(raw_intensity, art_gamma), 0.0, raw_intensity <= 0.0);
    var palette_index = min(255u, u32(round(intensity * 255.0)));

    if (u.palette_modulation != 0u && palette_index > 0u) {
        let shift = u32(u.sim_time * 0.75 + (u.flux * 96.0 + u.mid * 64.0 + u.treble * 48.0)) % 255u;
        palette_index = 1u + ((palette_index - 1u + shift) % 255u);
    }

    let base_rgba = palette[palette_index];
    let lift_gamma = clamp(u.gamma_lift, 0.25, 4.0);
    let lifted_rgb = clamp(
        pow(max(base_rgba.rgb, vec3<f32>(0.0)), vec3<f32>(lift_gamma)),
        vec3<f32>(0.0),
        vec3<f32>(1.0)
    );
    textureStore(output_rgba_tex, p, vec4<f32>(lifted_rgb, base_rgba.a));
}

@compute @workgroup_size(8, 8, 1)
fn clear_kernel(@builtin(global_invocation_id) gid: vec3<u32>) {
    let dims = textureDimensions(output_scalar_tex);
    if (gid.x < dims.x && gid.y < dims.y) {
        textureStore(output_scalar_tex, vec2<i32>(gid.xy), vec4<f32>(0.0));
    }
}
