#ifndef MYEKRAKEN_SHADER_TYPES_H
#define MYEKRAKEN_SHADER_TYPES_H

#include <simd/simd.h>
#ifndef __METAL_VERSION__
#include <stdint.h>
static inline void myekraken_fence_acquire(void) {
    __atomic_thread_fence(__ATOMIC_ACQUIRE);
}
static inline void myekraken_fence_release(void) {
    __atomic_thread_fence(__ATOMIC_RELEASE);
}
#endif

#define SHADER_WAVEFORM_SAMPLES 320
#define SHADER_LIGHTNING_POINTS 16
#define SHADER_TRAIL_POINTS 16
#define SHADER_PYRO_PARTICLES 32
#define SHADER_WARP_RINGS 8

#define SHADER_FLAG_OVERWRITE_SEED (1u << 0)
#define SHADER_FLAG_RETRO_GRID     (1u << 1)

typedef struct {
    uint64_t frame;
    uint64_t waveformSequence;
    uint32_t viewportWidth;
    uint32_t viewportHeight;
    uint32_t waveID;
    uint32_t feedbackID;
    uint32_t translationID;
    uint32_t displayID;
    uint32_t tableID;
    uint32_t paletteID;
    uint32_t paletteModulation;
    uint32_t renderFlags;
    float intensity;
    float warp;
    float rotation;
    float diffusion;
    float decay;
    float symmetry;
    float rms;
    float peak;
    float bass;
    float mid;
    float treble;
    float flux;
    float transient;
    float centerX;
    float centerY;
    float audioInfluence;
    float speed;
    float simTime;
} ShaderRenderUniforms;

typedef struct {
    float left[SHADER_WAVEFORM_SAMPLES];
    float right[SHADER_WAVEFORM_SAMPLES];
} ShaderWaveformBuffer;

typedef struct {
    float scanPhase;
    float scanVelocity;
    float lightningPhase;
    float reserved0;
    simd_float4 lightningPoints[SHADER_LIGHTNING_POINTS];
    simd_float4 fireFlies[2];
    simd_float4 fireFlyTrail[SHADER_TRAIL_POINTS];
    simd_float4 zippy[2];
    simd_float4 zippyTrail[SHADER_TRAIL_POINTS];
    simd_float4 pyroParticles[SHADER_PYRO_PARTICLES];
    simd_float4 pyroMeta[SHADER_PYRO_PARTICLES];
    simd_float4 warpRings[SHADER_WARP_RINGS];
    simd_float4 warpMeta[SHADER_WARP_RINGS];
} ShaderWaveState;

#endif
