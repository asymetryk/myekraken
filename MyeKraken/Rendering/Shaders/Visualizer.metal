#include <metal_stdlib>
#include "ShaderTypes.h"
using namespace metal;

constexpr sampler linearSampler(coord::normalized, filter::linear, address::clamp_to_edge);
constexpr sampler nearestSampler(coord::normalized, filter::nearest, address::clamp_to_edge);
constant float2 kVirtualGrid = float2(320.0f, 200.0f);
constant float kTwoPi = 6.2831853f;

static inline float sampleField(texture2d<float, access::sample> tex, float2 uv, bool retro) {
    return retro ? tex.sample(nearestSampler, uv).r : tex.sample(linearSampler, uv).r;
}

static inline float2 resolveAdvectedUV(
    float2 baseUV,
    float2 srcUV,
    float2 texSize,
    uint64_t frame,
    bool retro
) {
    if (!retro) {
        return srcUV;
    }
    float2 deltaPx = (srcUV - baseUV) * texSize;
    float phaseX = fract(float(frame & 1023u) * 0.61803399f + fract(baseUV.y * 17.0f) * 0.25f);
    float phaseY = fract(float(frame & 1023u) * 0.75487767f + fract(baseUV.x * 19.0f) * 0.25f);
    float stepX = sign(deltaPx.x) * floor(abs(deltaPx.x) + phaseX);
    float stepY = sign(deltaPx.y) * floor(abs(deltaPx.y) + phaseY);
    return baseUV + float2(stepX, stepY) / texSize;
}

static inline float sampleWave(device const ShaderWaveformBuffer &waveform, uint channel, float x) {
    float scaled = clamp(x, 0.0f, 1.0f) * float(SHADER_WAVEFORM_SAMPLES - 1);
    uint i0 = min(uint(SHADER_WAVEFORM_SAMPLES - 1), uint(floor(scaled)));
    uint i1 = min(uint(SHADER_WAVEFORM_SAMPLES - 1), i0 + 1u);
    float frac = scaled - float(i0);
    float s0 = channel == 0 ? waveform.left[i0] : waveform.right[i0];
    float s1 = channel == 0 ? waveform.left[i1] : waveform.right[i1];
    return mix(s0, s1, frac);
}

static inline float lookupTable(device const float *table, float amplitude) {
    float clamped = clamp(amplitude, 0.0f, 1.0f);
    float scaled = clamped * 255.0f;
    uint i0 = min(255u, uint(floor(scaled)));
    uint i1 = min(255u, i0 + 1u);
    return mix(table[i0], table[i1], scaled - float(i0));
}

static inline float distToSegment(float2 p, float2 a, float2 b) {
    float2 pa = p - a;
    float2 ba = b - a;
    float denom = dot(ba, ba);
    float h = denom > 1e-6f ? clamp(dot(pa, ba) / denom, 0.0f, 1.0f) : 0.0f;
    return length(pa - ba * h);
}

kernel void translateKernel(
    texture2d<float, access::sample> previous [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant ShaderRenderUniforms &u [[buffer(0)]],
    uint2 p [[thread_position_in_grid]]
) {
    uint width = output.get_width();
    uint height = output.get_height();
    if (p.x >= width || p.y >= height) return;

    float2 uv = (float2(p) + 0.5f) / float2(width, height);
    bool retro = (u.renderFlags & SHADER_FLAG_RETRO_GRID) != 0u;
    if (u.translationID == 0u) {
        float direct = sampleField(previous, uv, retro);
        output.write(float4(direct, 0.0f, 0.0f, 1.0f), p);
        return;
    }

    float2 center = float2(u.centerX, u.centerY);
    float2 c = uv - center;
    float r = length(c);
    float speed = clamp(u.speed, 0.05f, 2.5f);
    float audioSurge = 0.40f + u.bass * 1.45f + u.flux * 0.80f + u.transient * 0.70f;
    float strength = (0.006f + u.warp * 0.026f) * audioSurge * speed;
    float2 srcUV = uv;

    switch (u.translationID) {
        case 1u: { // swirl
            float angle = strength * 2.2f / (r + 0.18f);
            float s = sin(angle);
            float cs = cos(angle);
            srcUV = float2(cs * c.x - s * c.y, s * c.x + cs * c.y) + center;
            break;
        }
        case 2u: { // zoomOut (retained imagery expands outward)
            srcUV = c * (1.0f - strength * 1.15f) + center;
            break;
        }
        case 3u: { // zoomIn (retained imagery pulls inward)
            srcUV = c * (1.0f + strength * 1.15f) + center;
            break;
        }
        case 4u: { // orbit (curved return/orbital field)
            float angle = strength * 1.75f;
            float s = sin(angle);
            float cs = cos(angle);
            float2 rotated = float2(cs * c.x - s * c.y, s * c.x + cs * c.y);
            float radialPull = (r - 0.28f) * strength * 0.90f;
            float2 dir = r > 0.0001f ? rotated / r : float2(0.0f);
            srcUV = rotated - dir * radialPull + center;
            break;
        }
        case 5u: { // tunnel
            float angle = strength * 1.15f / (r + 0.22f);
            float s = sin(angle);
            float cs = cos(angle);
            float2 twisted = float2(cs * c.x - s * c.y, s * c.x + cs * c.y);
            float zoom = 1.0f - strength * (0.90f + 0.35f * sin(u.simTime * 0.03f));
            srcUV = twisted * zoom + center;
            break;
        }
        case 6u: { // ripple
            float wave = sin(r * 28.0f - u.simTime * 0.14f) * strength * 0.60f;
            float2 dir = r > 0.0001f ? c / r : float2(0.0f);
            srcUV = uv - dir * wave;
            break;
        }
        default:
            break;
    }

    float2 texSize = float2(previous.get_width(), previous.get_height());
    float2 advectedUV = resolveAdvectedUV(uv, srcUV, texSize, u.frame, retro);
    float sampled = sampleField(previous, clamp(advectedUV, float2(0.001f), float2(0.999f)), retro);
    output.write(float4(sampled, 0.0f, 0.0f, 1.0f), p);
}

kernel void feedbackKernel(
    texture2d<float, access::sample> previous [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant ShaderRenderUniforms &u [[buffer(0)]],
    uint2 p [[thread_position_in_grid]]
) {
    uint width = output.get_width();
    uint height = output.get_height();
    if (p.x >= width || p.y >= height) return;

    float2 uv = (float2(p) + 0.5f) / float2(width, height);
    float2 texSize = float2(previous.get_width(), previous.get_height());
    float2 texel = 1.0f / kVirtualGrid;
    bool retro = (u.renderFlags & SHADER_FLAG_RETRO_GRID) != 0u;
    float speed = clamp(u.speed, 0.05f, 2.5f);
    float baseDecay = mix(0.80f, 0.992f, u.decay);
    float decay = pow(baseDecay, speed);
    float rawDiffusion = clamp(u.diffusion * 0.80f + u.transient * 0.22f + u.flux * 0.10f, 0.0f, 0.92f);
    float diffusionMix = clamp(1.0f - pow(1.0f - rawDiffusion, speed), 0.0f, 0.92f);
    float flowScale = (0.45f + u.warp * 1.75f) * (0.45f + u.bass * 1.50f + u.flux * 0.70f + u.transient * 0.90f) * speed;
    float value = 0.0f;

    switch (u.feedbackID) {
        case 1u: { // flameUp
            float2 src = resolveAdvectedUV(uv, uv + float2(0.0f, texel.y * flowScale), texSize, u.frame, retro);
            float c = sampleField(previous, src, retro);
            float n = (
                sampleField(previous, src + float2(texel.x, 0.0f), retro) +
                sampleField(previous, src - float2(texel.x, 0.0f), retro) +
                sampleField(previous, src + float2(0.0f, texel.y * 1.5f), retro) +
                sampleField(previous, src - float2(0.0f, texel.y * 0.5f), retro)
            ) * 0.25f;
            value = mix(c, n, max(0.30f * min(1.0f, speed), diffusionMix)) * decay;
            break;
        }
        case 2u: { // flameSide
            float angle = (u.rotation - 0.5f) * kTwoPi;
            float2 dir = float2(cos(angle), sin(angle));
            float2 src = resolveAdvectedUV(uv, uv - dir * texel * flowScale * 1.25f, texSize, u.frame, retro);
            float2 perp = float2(-dir.y, dir.x) * texel;
            float c = sampleField(previous, src, retro);
            float streak = (
                sampleField(previous, src - dir * texel, retro) +
                sampleField(previous, src + dir * texel * 0.5f, retro) +
                sampleField(previous, src + perp, retro) +
                sampleField(previous, src - perp, retro)
            ) * 0.25f;
            value = mix(c, streak, max(0.32f * min(1.0f, speed), diffusionMix)) * decay;
            break;
        }
        case 3u: { // water
            float shimmer = sin(uv.x * 24.0f + u.simTime * 0.06f) * texel.y * (0.8f + u.warp * 1.6f) * speed;
            float2 upUV = resolveAdvectedUV(uv, uv + float2(0.0f, texel.y * 1.2f * speed + shimmer), texSize, u.frame, retro);
            float2 downUV = resolveAdvectedUV(uv, uv - float2(0.0f, texel.y * 1.2f * speed - shimmer), texSize, u.frame, retro);
            float up = sampleField(previous, upUV, retro);
            float down = sampleField(previous, downUV, retro);
            float left = sampleField(previous, uv - float2(texel.x, 0.0f), retro);
            float right = sampleField(previous, uv + float2(texel.x, 0.0f), retro);
            float center = sampleField(previous, uv, retro);
            float dualVertical = (up + down) * 0.42f + (left + right) * 0.08f;
            value = mix(center, dualVertical, max(0.45f * min(1.0f, speed), diffusionMix)) * decay;
            break;
        }
        case 4u: { // skyline
            float2 src = resolveAdvectedUV(uv, uv - float2(0.0f, texel.y * 0.45f * flowScale), texSize, u.frame, retro);
            float lateral = (
                sampleField(previous, src - float2(texel.x * 2.0f, 0.0f), retro) +
                sampleField(previous, src - float2(texel.x, 0.0f), retro) +
                sampleField(previous, src + float2(texel.x, 0.0f), retro) +
                sampleField(previous, src + float2(texel.x * 2.0f, 0.0f), retro)
            ) * 0.25f;
            float center = sampleField(previous, src, retro);
            float verticalProfile = pow(mix(0.92f, 1.0f, uv.y), speed);
            value = mix(center, lateral, max(0.50f * min(1.0f, speed), diffusionMix)) * decay * verticalProfile;
            break;
        }
        case 5u: { // weird
            float spread = (1.0f + u.warp * 1.8f) * max(0.35f, speed);
            float a = sampleField(previous, uv + float2(texel.x * spread, 0.0f), retro);
            float b = sampleField(previous, uv - float2(texel.x * spread, 0.0f), retro);
            float c = sampleField(previous, uv + float2(0.0f, texel.y * spread), retro);
            float d = sampleField(previous, uv - float2(0.0f, texel.y * spread), retro);
            uint qa = uint(clamp(a, 0.0f, 1.0f) * 255.0f);
            uint qb = uint(clamp(b, 0.0f, 1.0f) * 255.0f);
            uint qc = uint(clamp(c, 0.0f, 1.0f) * 255.0f);
            uint qd = uint(clamp(d, 0.0f, 1.0f) * 255.0f);
            float bitMix = float((qa | qb | qc | qd) & 255u) / 255.0f;
            float maxTap = max(max(a, b), max(c, d));
            value = max(0.0f, mix(maxTap, bitMix, 0.55f) * decay - 0.018f * speed);
            break;
        }
        case 6u: { // rippleShear
            float rowBand = sin(uv.y * 54.0f + u.simTime * 0.12f);
            float shearX = rowBand * texel.x * (1.2f + u.warp * 3.0f) * speed;
            float2 uv1 = resolveAdvectedUV(uv, uv + float2(shearX, texel.y * 0.35f * speed), texSize, u.frame, retro);
            float2 uv2 = resolveAdvectedUV(uv, uv - float2(shearX * 0.5f, texel.y * 0.35f * speed), texSize, u.frame, retro);
            float s1 = sampleField(previous, uv1, retro);
            float s2 = sampleField(previous, uv2, retro);
            value = (s1 + s2) * 0.5f * decay;
            break;
        }
        case 7u: { // fade
            float center = sampleField(previous, uv, retro);
            float fadeDecay = pow(mix(0.70f, 0.96f, u.decay), speed);
            value = center * fadeDecay;
            break;
        }
        case 8u: { // solarFlame: organic curling upward plumes + uneven cooling
            float sway = sin(uv.y * 9.0f - u.simTime * 0.055f + sin(uv.x * 6.5f + u.simTime * 0.025f) * 1.4f)
                + 0.45f * sin(uv.x * 15.0f + uv.y * 5.0f - u.simTime * 0.045f);
            float columnLift = 0.72f + 0.62f * (0.5f + 0.5f * sin(uv.x * 10.5f - u.simTime * 0.03f + cos(uv.y * 4.0f)));
            float2 drift = float2(
                sway * texel.x * (0.85f + u.warp * 1.75f) * speed,
                texel.y * flowScale * 1.30f * columnLift
            );
            float2 src = resolveAdvectedUV(uv, uv + drift, texSize, u.frame, retro);
            float c = sampleField(previous, src, retro);
            float n = (
                sampleField(previous, src + float2(texel.x * 1.15f, texel.y * 0.5f), retro) +
                sampleField(previous, src - float2(texel.x * 1.15f, -texel.y * 0.5f), retro) +
                sampleField(previous, src + float2(0.0f, texel.y * 1.6f), retro) +
                sampleField(previous, src - float2(0.0f, texel.y * 0.4f), retro)
            ) * 0.25f;
            float coolWave = 0.5f + 0.5f * cos(uv.x * 29.0f + uv.y * 19.0f - u.simTime * 0.09f);
            float cooled = mix(c, n, max(0.34f * min(1.0f, speed), diffusionMix)) * decay - 0.008f * coolWave * speed;
            value = max(0.0f, cooled);
            break;
        }
        case 9u: { // oilShimmer: upward-rising horizontal smear / heat-haze terraces
            float rowIndex = floor(uv.y * kVirtualGrid.y);
            float rowJitter = fract(sin(rowIndex * 12.9898f + floor(u.simTime * 0.45f) * 4.1414f) * 43758.5453f) - 0.5f;
            float terraceWave = sin(uv.y * 38.0f + u.simTime * 0.11f) * 1.25f + rowJitter * 1.9f;
            float2 src = resolveAdvectedUV(
                uv,
                uv + float2(
                    terraceWave * texel.x * (0.75f + u.warp * 2.1f) * speed,
                    texel.y * flowScale * 0.92f
                ),
                texSize,
                u.frame,
                retro
            );
            float c = sampleField(previous, src, retro);
            float smear = (
                sampleField(previous, src - float2(texel.x * 2.4f, 0.0f), retro) +
                sampleField(previous, src - float2(texel.x * 1.1f, 0.0f), retro) +
                sampleField(previous, src + float2(texel.x * 1.1f, 0.0f), retro) +
                sampleField(previous, src + float2(texel.x * 2.4f, 0.0f), retro)
            ) * 0.25f;
            float blended = mix(c, smear, max(0.58f * min(1.0f, speed), diffusionMix)) * decay;
            value = max(0.0f, blended - 0.0055f * speed);
            break;
        }
        default: { // chromeCell (10): crisp non-diffusive cellular bevel extrusion + chromatic junction speckles
            float spread = (1.0f + u.warp * 1.15f) * max(0.45f, speed);
            float center = previous.sample(nearestSampler, uv).r;
            float nL = previous.sample(nearestSampler, uv - float2(texel.x * spread, 0.0f)).r;
            float nR = previous.sample(nearestSampler, uv + float2(texel.x * spread, 0.0f)).r;
            float nU = previous.sample(nearestSampler, uv - float2(0.0f, texel.y * spread)).r;
            float nD = previous.sample(nearestSampler, uv + float2(0.0f, texel.y * spread)).r;
            float edgeMax = max(max(nL, nR), max(nU, nD));
            float edgeMin = min(min(nL, nR), min(nU, nD));
            float contrast = edgeMax - edgeMin;
            uint qC = uint(clamp(center, 0.0f, 1.0f) * 255.0f);
            uint qX = uint(clamp(edgeMax, 0.0f, 1.0f) * 255.0f);
            uint qM = uint(clamp(edgeMin, 0.0f, 1.0f) * 255.0f);
            float speckle = float(((qC ^ qX) | (qM & 0x3Fu)) & 255u) / 255.0f;
            float sculpted = mix(max(center * 0.92f, edgeMax * 0.96f), speckle, step(0.18f, contrast) * 0.42f);
            float nextVal = sculpted * decay - 0.012f * speed;
            value = nextVal < 0.022f ? 0.0f : nextVal;
            break;
        }
    }

    output.write(float4(clamp(value, 0.0f, 1.0f), 0.0f, 0.0f, 1.0f), p);
}

kernel void waveKernel(
    texture2d<float, access::read> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant ShaderRenderUniforms &u [[buffer(0)]],
    device const ShaderWaveformBuffer &waveform [[buffer(1)]],
    device const float *intensityTable [[buffer(2)]],
    constant ShaderWaveState &state [[buffer(3)]],
    uint2 p [[thread_position_in_grid]]
) {
    uint width = output.get_width();
    uint height = output.get_height();
    if (p.x >= width || p.y >= height) return;

    float2 uv = (float2(p) + 0.5f) / float2(width, height);
    float2 center = float2(u.centerX, u.centerY);
    float angle = (u.rotation - 0.5f) * kTwoPi;
    float cs = cos(angle);
    float sn = sin(angle);
    float2 centered = uv - center;
    float2 rotated = float2(cs * centered.x - sn * centered.y, sn * centered.x + cs * centered.y);
    float2 c = mix(rotated, abs(rotated), u.symmetry);
    float2 seedUV = c + 0.5f;

    float influence = clamp(u.audioInfluence, 0.0f, 1.0f);
    float left = sampleWave(waveform, 0u, seedUV.x) * influence;
    float right = sampleWave(waveform, 1u, seedUV.x) * influence;
    float waveMag = max(abs(left), abs(right));
    float audioEnergy = clamp(max(waveMag, max(u.rms, max(u.peak, u.transient))), 0.0f, 1.0f);
    // Keep gentle autonomous floor when audioInfluence is intentionally dialed down, but give huge quiet-to-loud contrast when audio-driven.
    float dynamicFloor = mix(0.26f, 0.04f, influence);
    float thicknessBoost = 1.0f + u.bass * 0.75f + u.transient * 0.95f;
    float amplitude = clamp((abs(left) + abs(right)) * 0.55f + u.rms * 0.45f, 0.0f, 1.0f);

    float coverage = 0.0f;
    float sampleIntensity = amplitude;

    switch (u.waveID) {
        case 1u: { // waveform: anti-aliased connected stereo oscilloscope
            float dx = 1.0f / float(SHADER_WAVEFORM_SAMPLES - 1);
            float x0 = clamp(floor(seedUV.x / dx) * dx, 0.0f, 1.0f - dx);
            float x1 = x0 + dx;
            float l0 = sampleWave(waveform, 0u, x0) * influence;
            float l1 = sampleWave(waveform, 0u, x1) * influence;
            float r0 = sampleWave(waveform, 1u, x0) * influence;
            float r1 = sampleWave(waveform, 1u, x1) * influence;
            float gainY = 0.36f + u.bass * 0.10f;
            float stereoOffset = 0.035f * clamp(abs(left - right) * 2.0f, 0.0f, 1.0f);
            float dLeft = distToSegment(seedUV, float2(x0, 0.5f - stereoOffset + l0 * gainY), float2(x1, 0.5f - stereoOffset + l1 * gainY));
            float dRight = distToSegment(seedUV, float2(x0, 0.5f + stereoOffset + r0 * gainY), float2(x1, 0.5f + stereoOffset + r1 * gainY));
            float coreW = 0.011f * thicknessBoost;
            float haloW = 0.028f * thicknessBoost;
            float traceL = smoothstep(coreW, 0.0015f, dLeft) + 0.35f * smoothstep(haloW, 0.005f, dLeft);
            float traceR = smoothstep(coreW, 0.0015f, dRight) + 0.35f * smoothstep(haloW, 0.005f, dRight);
            coverage = clamp(max(traceL, traceR), 0.0f, 1.0f) * smoothstep(0.01f, 0.09f, max(audioEnergy, dynamicFloor));
            sampleIntensity = clamp(dynamicFloor + waveMag * 0.72f + u.rms * 0.35f + u.transient * 0.35f, 0.0f, 1.0f);
            break;
        }
        case 2u: { // dots: 320 distinct stereo dots distributed across full span
            int centerBin = clamp(int(round(seedUV.x * float(SHADER_WAVEFORM_SAMPLES - 1))), 0, SHADER_WAVEFORM_SAMPLES - 1);
            float best = 0.0f;
            float bestAmp = 0.0f;
            float dotRScale = 0.010f * thicknessBoost;
            for (int offset = -1; offset <= 1; ++offset) {
                int idx = clamp(centerBin + offset, 0, SHADER_WAVEFORM_SAMPLES - 1);
                float bx = (float(idx) + 0.5f) / float(SHADER_WAVEFORM_SAMPLES);
                float sl = waveform.left[idx] * influence;
                float sr = waveform.right[idx] * influence;
                float dl = length(seedUV - float2(bx, 0.5f + sl * 0.42f));
                float dr = length(seedUV - float2(bx, 0.5f + sr * 0.42f));
                float dotL = smoothstep(dotRScale, 0.0015f, dl);
                float dotR = smoothstep(dotRScale, 0.0015f, dr);
                if (dotL > best) { best = dotL; bestAmp = abs(sl); }
                if (dotR > best) { best = dotR; bestAmp = abs(sr); }
            }
            coverage = best * smoothstep(0.01f, 0.08f, max(audioEnergy, dynamicFloor));
            sampleIntensity = clamp(dynamicFloor + bestAmp * 0.80f + u.peak * 0.25f + u.transient * 0.30f, 0.0f, 1.0f);
            break;
        }
        case 3u: { // spikes: center-baseline vertical amplitude spikes driven by stereo + bands
            float bandBoost = seedUV.x < 0.33f ? u.bass : (seedUV.x < 0.66f ? u.mid : u.treble);
            float upHeight = clamp(abs(left) * 0.34f + bandBoost * 0.24f, 0.008f, 0.48f);
            float downHeight = clamp(abs(right) * 0.34f + bandBoost * 0.24f, 0.008f, 0.48f);
            float dy = seedUV.y - 0.5f;
            float spikeMask = 0.0f;
            float normDist = 0.0f;
            if (dy <= 0.0f) {
                float d = -dy;
                spikeMask = smoothstep(upHeight, max(0.0f, upHeight - 0.018f), d);
                normDist = clamp(d / max(0.04f, upHeight), 0.0f, 1.0f);
            } else {
                float d = dy;
                spikeMask = smoothstep(downHeight, max(0.0f, downHeight - 0.018f), d);
                normDist = clamp(d / max(0.04f, downHeight), 0.0f, 1.0f);
            }
            float tooth = smoothstep(0.32f, 0.12f, abs(fract(seedUV.x * 64.0f) - 0.5f));
            coverage = spikeMask * (0.45f + 0.55f * tooth) * smoothstep(0.01f, 0.08f, max(audioEnergy, dynamicFloor));
            sampleIntensity = clamp(dynamicFloor + normDist * 0.65f + bandBoost * 0.35f + u.transient * 0.30f, 0.0f, 1.0f);
            break;
        }
        case 4u: { // lissajous: parametric (L[i], R[i]) connected segments across 320 pairs
            float minDist = 10.0f;
            float hitAmp = 0.0f;
            float scale = (0.36f + u.bass * 0.14f) * influence;
            for (uint i = 0; i < SHADER_WAVEFORM_SAMPLES - 4u; i += 4u) {
                float2 a = float2(waveform.left[i], waveform.right[i]) * scale;
                float2 b = float2(waveform.left[i + 4u], waveform.right[i + 4u]) * scale;
                float d = distToSegment(c, a, b);
                if (d < minDist) {
                    minDist = d;
                    hitAmp = length(a + b) * 0.5f;
                }
            }
            float lw = 0.012f * thicknessBoost;
            coverage = clamp(smoothstep(lw, 0.0015f, minDist) + 0.30f * smoothstep(lw * 2.3f, 0.006f, minDist), 0.0f, 1.0f);
            sampleIntensity = clamp(dynamicFloor + hitAmp * 1.65f + u.mid * 0.35f + u.transient * 0.30f, 0.0f, 1.0f);
            break;
        }
        case 5u: { // scanSweep: persistent sweeping line/column modulated by stereo samples
            float sweepPos = state.scanPhase;
            float sampleAlong = sampleWave(waveform, 0u, seedUV.y) * influence;
            float sampleStereo = sampleWave(waveform, 1u, seedUV.y) * influence;
            float displacedX = fract(sweepPos + sampleAlong * (0.14f + u.bass * 0.10f));
            float dxWrap = min(abs(seedUV.x - displacedX), 1.0f - abs(seedUV.x - displacedX));
            float core = smoothstep(0.014f * thicknessBoost, 0.002f, dxWrap);
            float ribbon = smoothstep(0.042f * thicknessBoost, 0.004f, dxWrap) * (0.20f + 0.80f * abs(sampleStereo));
            coverage = clamp(max(core, ribbon), 0.0f, 1.0f);
            sampleIntensity = clamp(dynamicFloor + max(abs(sampleAlong), abs(sampleStereo)) * 0.75f + u.flux * 0.30f + u.transient * 0.25f, 0.0f, 1.0f);
            break;
        }
        case 6u: { // lightning: jagged persistent differential walker bolt + fork jitter
            float minDist = 10.0f;
            float boltBright = 0.0f;
            for (uint i = 0; i < SHADER_LIGHTNING_POINTS - 1u; ++i) {
                float2 a = state.lightningPoints[i].xy;
                float2 b = state.lightningPoints[i + 1u].xy;
                float d = distToSegment(seedUV, a, b);
                if (d < minDist) {
                    minDist = d;
                    boltBright = max(state.lightningPoints[i].z, state.lightningPoints[i + 1u].z);
                }
            }
            float forkRipple = sin(seedUV.x * 48.0f + state.lightningPhase * 3.0f) * 0.008f * (0.2f + u.treble * 1.4f);
            float dMod = max(0.0f, minDist - abs(forkRipple));
            float core = smoothstep(0.011f * thicknessBoost, 0.0015f, dMod);
            float glow = 0.45f * smoothstep(0.032f * thicknessBoost, 0.004f, dMod);
            coverage = clamp(core + glow, 0.0f, 1.0f);
            sampleIntensity = clamp(boltBright * 0.78f + u.transient * 0.50f + u.treble * 0.35f, 0.0f, 1.0f);
            break;
        }
        case 7u: { // fireFlies: two independent wrapped stereo center walkers + trails
            float best = 0.0f;
            float bestBright = 0.0f;
            for (uint i = 0; i < SHADER_TRAIL_POINTS; ++i) {
                float4 node = state.fireFlyTrail[i];
                float2 delta = abs(seedUV - node.xy);
                delta = min(delta, 1.0f - delta);
                float d = length(delta);
                float radius = (i == 0u || i == 8u) ? (0.018f + u.peak * 0.024f + u.transient * 0.014f) : (0.014f * node.z + 0.004f);
                float glow = smoothstep(radius, radius * 0.12f, d) * node.z;
                if (glow > best) {
                    best = glow;
                    bestBright = node.w;
                }
            }
            // Audio spark companions orbiting the two heads
            float2 headL = state.fireFlies[0].xy;
            float2 headR = state.fireFlies[1].xy;
            float2 sparkL = fract(headL + float2(left, right) * 0.11f);
            float2 sparkR = fract(headR + float2(-right, left) * 0.11f);
            float sL = smoothstep(0.016f * thicknessBoost, 0.002f, length(min(abs(seedUV - sparkL), 1.0f - abs(seedUV - sparkL))));
            float sR = smoothstep(0.016f * thicknessBoost, 0.002f, length(min(abs(seedUV - sparkR), 1.0f - abs(seedUV - sparkR))));
            coverage = clamp(max(best, max(sL, sR) * 0.90f), 0.0f, 1.0f);
            sampleIntensity = clamp(max(bestBright, dynamicFloor + amplitude * 0.78f + u.transient * 0.35f), 0.0f, 1.0f);
            break;
        }
        case 8u: { // zippy: two persistent differential wrapped walkers with opposite handedness
            float minDist = 10.0f;
            float hitBright = 0.0f;
            for (uint group = 0; group < 2u; ++group) {
                uint base = group * 8u;
                for (uint i = 0; i < 7u; ++i) {
                    float4 na = state.zippyTrail[base + i];
                    float4 nb = state.zippyTrail[base + i + 1u];
                    if (length(nb.xy - na.xy) > 0.35f) continue; // skip wrapped jumps
                    float d = distToSegment(seedUV, na.xy, nb.xy);
                    if (d < minDist) {
                        minDist = d;
                        hitBright = na.w * na.z;
                    }
                }
            }
            float headL = smoothstep(0.018f * thicknessBoost, 0.003f, length(seedUV - state.zippy[0].xy));
            float headR = smoothstep(0.018f * thicknessBoost, 0.003f, length(seedUV - state.zippy[1].xy));
            float ribbon = smoothstep(0.013f * thicknessBoost, 0.002f, minDist) + 0.35f * smoothstep(0.028f * thicknessBoost, 0.005f, minDist);
            coverage = clamp(max(ribbon, max(headL, headR)), 0.0f, 1.0f);
            sampleIntensity = clamp(max(hitBright, dynamicFloor + u.flux * 0.60f + amplitude * 0.45f + u.transient * 0.30f), 0.0f, 1.0f);
            break;
        }
        case 9u: { // spiral: procedural center spirograph modulated by envelope & bands
            float r = length(c);
            float theta = atan2(c.y, c.x);
            float uTheta = fract(theta / kTwoPi + 0.5f);
            float waveMod = sampleWave(waveform, 0u, uTheta) * 0.09f * influence;
            float phase = u.simTime * (0.025f + u.warp * 0.03f);
            float petals1 = 3.0f + floor(u.mid * 5.0f);
            float petals2 = 5.0f + floor(u.treble * 5.0f);
            float rTarget = (0.10f + u.bass * 0.24f + u.transient * 0.08f)
                + 0.095f * sin(petals1 * theta + phase) * (0.20f + u.mid * 1.15f)
                + 0.060f * cos(petals2 * theta - phase * 1.3f) * (0.20f + u.treble * 1.15f)
                + waveMod;
            float d1 = abs(r - abs(rTarget));
            float d2 = abs(r - abs(rTarget * 0.58f));
            float ring1 = smoothstep(0.013f * thicknessBoost, 0.002f, d1) + 0.30f * smoothstep(0.030f * thicknessBoost, 0.005f, d1);
            float ring2 = smoothstep(0.011f * thicknessBoost, 0.002f, d2) * 0.75f;
            coverage = clamp(max(ring1, ring2), 0.0f, 1.0f);
            sampleIntensity = clamp(dynamicFloor + u.bass * 0.42f + u.mid * 0.35f + u.treble * 0.35f + abs(waveMod) * 3.5f + u.transient * 0.35f, 0.0f, 1.0f);
            break;
        }
        case 10u: { // pyro: multi-firework gravity particle bursts with side-wall bounce
            float best = 0.0f;
            float bestBright = 0.0f;
            for (uint i = 0; i < SHADER_PYRO_PARTICLES; ++i) {
                float4 meta = state.pyroMeta[i];
                if (meta.w < 0.5f) continue;
                float4 part = state.pyroParticles[i];
                float2 head = part.xy;
                float2 tail = head - part.zw * 0.035f;
                float d = distToSegment(seedUV, head, tail);
                float spark = smoothstep(meta.z * 1.4f, meta.z * 0.15f, d) * meta.x;
                if (spark > best) {
                    best = spark;
                    bestBright = meta.y * (0.35f + 0.65f * meta.x);
                }
            }
            coverage = clamp(best, 0.0f, 1.0f);
            sampleIntensity = clamp(bestBright + u.transient * 0.25f, 0.0f, 1.0f);
            break;
        }
        case 11u: { // warp: expanding, rotating beat-triggered rings
            float r = length(c);
            float theta = atan2(c.y, c.x);
            float uTheta = fract(theta / kTwoPi + 0.5f);
            float audioWobble = sampleWave(waveform, 0u, uTheta) * 0.025f * influence;
            float best = 0.0f;
            float bestBright = 0.0f;
            for (uint i = 0; i < SHADER_WARP_RINGS; ++i) {
                float4 meta = state.warpMeta[i];
                if (meta.w < 0.5f) continue;
                float4 ring = state.warpRings[i];
                float spokeMod = 1.0f + 0.09f * cos(meta.z * (theta - ring.y));
                float targetR = ring.x * spokeMod + audioWobble;
                float d = abs(r - targetR);
                float ringGlow = (smoothstep(meta.y, meta.y * 0.15f, d) + 0.30f * smoothstep(meta.y * 2.4f, meta.y * 0.3f, d)) * meta.x;
                if (ringGlow > best) {
                    best = ringGlow;
                    bestBright = clamp(0.35f + meta.x * 0.65f, 0.0f, 1.0f);
                }
            }
            coverage = clamp(best, 0.0f, 1.0f);
            sampleIntensity = clamp(bestBright + u.flux * 0.20f, 0.0f, 1.0f);
            break;
        }
        case 12u: { // filledRibbon: solid filled-to-baseline oscilloscope ribbon with bright cyan-hot core
            float upperAmp = clamp(abs(left) * (0.28f + u.bass * 0.14f) + u.rms * 0.045f, 0.008f, 0.44f);
            float lowerAmp = clamp(abs(right) * (0.28f + u.bass * 0.14f) + u.rms * 0.045f, 0.008f, 0.44f);
            float dy = seedUV.y - 0.5f;
            float limit = dy <= 0.0f ? upperAmp : lowerAmp;
            float dist = abs(dy);
            float edgeWidth = ((u.renderFlags & SHADER_FLAG_RETRO_GRID) != 0u) ? 0.006f : 0.014f;
            float fillMask = smoothstep(limit, max(0.0f, limit - edgeWidth), dist);
            float coreLine = smoothstep(0.010f * thicknessBoost, 0.002f, dist);
            float normY = clamp(dist / max(0.015f, limit), 0.0f, 1.0f);
            coverage = clamp(max(fillMask, coreLine), 0.0f, 1.0f) * smoothstep(0.01f, 0.08f, max(audioEnergy, dynamicFloor));
            // Core peaks at 1.0 (saturated cyan core in Blue Fire) while ribbon shoulders sit in the white-hot halo band.
            sampleIntensity = clamp(mix(1.0f, 0.72f, normY) * (0.55f + 0.45f * max(audioEnergy, dynamicFloor)) + coreLine * 0.25f, 0.0f, 1.0f);
            break;
        }
        default: {
            coverage = smoothstep(0.020f, 0.0f, abs(seedUV.y - (0.5f + left * 0.38f)));
            sampleIntensity = amplitude;
            break;
        }
    }

    // Seed-time intensity table application: unseeded pixels (coverage == 0) remain 0.0 (pure black).
    float tableMapped = lookupTable(intensityTable, sampleIntensity);
    float seed = coverage * tableMapped;

    // Subtle, tasteful ambient baseline during silence that never washes out audio dynamics.
    float silence = max(amplitude, max(u.peak, u.transient));
    float baseline = smoothstep(0.06f, 0.0f, silence) *
        smoothstep(0.014f, 0.0f, abs(length(centered) - 0.16f - 0.012f * sin(u.simTime * 0.04f))) * 0.08f;

    float retained = input.read(p).r;
    float gain = 0.35f + u.intensity * 1.15f;
    bool overwrite = (u.renderFlags & SHADER_FLAG_OVERWRITE_SEED) != 0u;
    float value;
    if (overwrite) {
        float target = clamp(tableMapped * gain, 0.0f, 1.0f);
        float carved = mix(retained, target, clamp(coverage, 0.0f, 1.0f));
        value = clamp(max(carved, baseline * gain), 0.0f, 1.0f);
    } else {
        value = clamp(max(retained, (seed + baseline) * gain), 0.0f, 1.0f);
    }
    output.write(float4(value, 0.0f, 0.0f, 1.0f), p);
}

kernel void presentKernel(
    texture2d<float, access::sample> input [[texture(0)]],
    texture2d<float, access::write> output [[texture(1)]],
    constant ShaderRenderUniforms &u [[buffer(0)]],
    device const float4 *palette [[buffer(1)]],
    uint2 p [[thread_position_in_grid]]
) {
    uint width = output.get_width();
    uint height = output.get_height();
    if (p.x >= width || p.y >= height) return;

    float2 uv = (float2(p) + 0.5f) / float2(width, height);
    float2 d = uv - 0.5f;
    float2 q = uv;

    // All 9 DisplayTransform modes fold symmetrically around image center (0.5, 0.5).
    switch (u.displayID) {
        case 1u: // upwards
            q = uv;
            break;
        case 2u: // downwards
            q = float2(uv.x, 1.0f - uv.y);
            break;
        case 3u: // horizontalSplitOut
            q = float2(0.5f + abs(d.x), uv.y);
            break;
        case 4u: // horizontalSplitIn
            q = float2(0.5f - abs(d.x), uv.y);
            break;
        case 5u: // kaleidoscope (4-way mirror around center, mirroring upper active flame quadrant)
            q = float2(0.5f + abs(d.x), 0.5f - abs(d.y));
            break;
        case 6u: // rotate90Mirror
            q = float2(0.5f + d.y, 0.5f + abs(d.x));
            break;
        case 7u: // rotate90MirrorReversed
            q = float2(0.5f - d.y, 0.5f - abs(d.x));
            break;
        case 8u: { // kaleidoscope90 (8-fold radial kaleidoscope around center, upper-right octant)
            float2 ad = abs(d);
            float2 folded = ad.x > ad.y ? float2(ad.x, ad.y) : float2(ad.y, ad.x);
            q = float2(0.5f + folded.x, 0.5f - folded.y);
            break;
        }
        case 9u: // verticalSplitOut (asymmetric waveform width, upward flames mirrored up & down)
            q = float2(uv.x, 0.5f - abs(d.y));
            break;
        default:
            q = uv;
            break;
    }

    bool retro = (u.renderFlags & SHADER_FLAG_RETRO_GRID) != 0u;
    float intensity = clamp(sampleField(input, clamp(q, float2(0.0f), float2(1.0f)), retro), 0.0f, 1.0f);
    uint paletteIndex = min(255u, uint(round(intensity * 255.0f)));

    // Audio-reactive palette modulation (CR-FFT-01): preserves index 0 as pure black.
    if (u.paletteModulation != 0u && paletteIndex > 0u) {
        uint shift = uint(u.simTime * 0.75f + (u.flux * 96.0f + u.mid * 64.0f + u.treble * 48.0f)) % 255u;
        paletteIndex = 1u + ((paletteIndex - 1u + shift) % 255u);
    }

    output.write(palette[paletteIndex], p);
}

kernel void clearKernel(
    texture2d<float, access::write> output [[texture(0)]],
    uint2 p [[thread_position_in_grid]]
) {
    if (p.x < output.get_width() && p.y < output.get_height()) {
        output.write(float4(0.0f), p);
    }
}
