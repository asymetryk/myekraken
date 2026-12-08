import Foundation
import ShaderTypes
import simd

/// CPU-side persistent simulation state for stateful Cthugha-lineage wave modes
/// (`scanSweep`, `lightning`, `fireFlies`, `zippy`, `pyro`, `warp`).
public struct WaveSimulationState: Sendable {
    public private(set) var shaderState: ShaderWaveState

    private var rng = SplitMix64(seed: 0xC740_6A53_0000_0001)
    private var lightningAnchorY: Float = 0.5
    private var fireFlyLeft = SIMD2<Float>(0.42, 0.50)
    private var fireFlyRight = SIMD2<Float>(0.58, 0.50)
    private var zippyLeft = SIMD2<Float>(0.45, 0.48)
    private var zippyRight = SIMD2<Float>(0.55, 0.52)
    private var simSeconds: Float = 0
    private var lastPyroLaunchTime: Float = -10
    private var lastWarpLaunchTime: Float = -10
    private var nextPyroSlot = 0
    private var nextWarpSlot = 0
    private var previousTransient: Float = 0

    public init() {
        var state = ShaderWaveState()
        state.scanPhase = 0.25
        state.scanVelocity = 0.01
        state.lightningPhase = 0
        state.fireFlies = (
            SIMD4<Float>(0.42, 0.50, 0, 0),
            SIMD4<Float>(0.58, 0.50, 0, 0)
        )
        state.zippy = (
            SIMD4<Float>(0.45, 0.48, 0, 0),
            SIMD4<Float>(0.55, 0.52, 0, 0)
        )

        withUnsafeMutableBytes(of: &state.lightningPoints) { raw in
            let ptr = raw.assumingMemoryBound(to: SIMD4<Float>.self)
            for i in 0..<Int(SHADER_LIGHTNING_POINTS) {
                let t = Float(i) / Float(SHADER_LIGHTNING_POINTS - 1)
                ptr[i] = SIMD4<Float>(0.04 + t * 0.92, 0.5, 0.5, 0)
            }
        }
        withUnsafeMutableBytes(of: &state.fireFlyTrail) { raw in
            let ptr = raw.assumingMemoryBound(to: SIMD4<Float>.self)
            for i in 0..<8 {
                ptr[i] = SIMD4<Float>(0.42, 0.50, 1.0 - Float(i) / 8.0, 0.5)
                ptr[8 + i] = SIMD4<Float>(0.58, 0.50, 1.0 - Float(i) / 8.0, 0.5)
            }
        }
        withUnsafeMutableBytes(of: &state.zippyTrail) { raw in
            let ptr = raw.assumingMemoryBound(to: SIMD4<Float>.self)
            for i in 0..<8 {
                ptr[i] = SIMD4<Float>(0.45, 0.48, 1.0 - Float(i) / 8.0, 0.5)
                ptr[8 + i] = SIMD4<Float>(0.55, 0.52, 1.0 - Float(i) / 8.0, 0.5)
            }
        }

        self.shaderState = state
    }

    public mutating func step(
        frame: UInt64,
        dt rawDT: Float,
        waveform: StereoWaveformFrame,
        features rawFeatures: AudioFeatureFrame,
        parameters: VisualParameters
    ) {
        let dt = min(0.10, max(0.0005, rawDT.isFinite ? rawDT : (1.0 / 60.0)))
        simSeconds += dt
        let influence = min(1.0, max(0.0, parameters.audioInfluence.isFinite ? parameters.audioInfluence : 1.0))
        var features = rawFeatures
        features.rms *= influence
        features.peak *= influence
        features.bass *= influence
        features.mid *= influence
        features.treble *= influence
        features.flux *= influence
        features.transient *= influence

        let beatEdge = (features.transient >= 0.28 && previousTransient < 0.28) || features.transient >= 0.55
        previousTransient = features.transient

        stepScanSweep(dt: dt, features: features, parameters: parameters)
        stepLightning(dt: dt, waveform: waveform, features: features, parameters: parameters, influence: influence)
        stepFireFlies(dt: dt, waveform: waveform, features: features, parameters: parameters, influence: influence)
        stepZippy(dt: dt, waveform: waveform, features: features, parameters: parameters, influence: influence)
        stepPyro(dt: dt, beatEdge: beatEdge, features: features, parameters: parameters)
        stepWarp(dt: dt, beatEdge: beatEdge, features: features, parameters: parameters)
    }

    private mutating func stepScanSweep(
        dt: Float,
        features: AudioFeatureFrame,
        parameters: VisualParameters
    ) {
        let velocity = 0.22 + parameters.warp * 0.55 + features.rms * 0.45 + features.flux * 0.25
        var phase = shaderState.scanPhase + velocity * dt
        phase -= floor(phase)
        shaderState.scanPhase = phase
        shaderState.scanVelocity = velocity
    }

    private mutating func stepLightning(
        dt: Float,
        waveform: StereoWaveformFrame,
        features: AudioFeatureFrame,
        parameters: VisualParameters,
        influence: Float
    ) {
        let count = Int(SHADER_LIGHTNING_POINTS)
        let audioDrive = features.rms * 0.7 + features.transient * 1.1 + features.peak * 0.5
        let energy = max(0.06, audioDrive)
        let drift = (waveform.leftSample(at: 0) - waveform.rightSample(at: 0)) * 0.24 * influence
        let anchorBlend = min(1.0, dt * 6.0)
        lightningAnchorY = clampUnit(lightningAnchorY * (1.0 - anchorBlend) + (0.5 + drift) * anchorBlend, min: 0.16, max: 0.84)
        shaderState.lightningPhase = simSeconds * 4.8

        let spread = 0.02 + parameters.warp * 0.10 + features.transient * 0.22 + features.bass * 0.12
        let pointBlend = min(1.0, 1.0 - exp(-dt * 30.0))
        var y = lightningAnchorY
        var localRNG = rng
        let anchorY = lightningAnchorY
        var pointsTuple = shaderState.lightningPoints
        withUnsafeMutableBytes(of: &pointsTuple) { raw in
            let points = raw.assumingMemoryBound(to: SIMD4<Float>.self)
            for i in 0..<count {
                let t = Float(i) / Float(count - 1)
                let sampleIdx = min(StereoWaveformFrame.sampleCount - 1, i * (StereoWaveformFrame.sampleCount / count))
                let prevIdx = max(0, sampleIdx - 4)
                let diffL = (waveform.leftSample(at: sampleIdx) - waveform.leftSample(at: prevIdx)) * influence
                let diffR = (waveform.rightSample(at: sampleIdx) - waveform.rightSample(at: prevIdx)) * influence
                let jitter = (localRNG.unit() - 0.5) * spread * (0.15 + energy)
                let audioKick = (diffL - diffR * 0.6) * (0.48 + parameters.intensity * 0.28)
                y = Self.clampUnit(y + audioKick + jitter, min: 0.06, max: 0.94)
                let edgePull = abs(t - 0.5) * 0.30
                y = y * (1.0 - edgePull) + anchorY * edgePull
                let x = Self.clampUnit(0.04 + t * 0.92 + (diffR * 0.04), min: 0.02, max: 0.98)
                let brightness = min(1.0, 0.12 + abs(diffL) * 0.95 + features.transient * 0.70 + features.rms * 0.35)
                let target = SIMD4<Float>(x, y, brightness, 0)
                points[i] = points[i] + (target - points[i]) * pointBlend
            }
        }
        shaderState.lightningPoints = pointsTuple
        rng = localRNG
    }

    private mutating func stepFireFlies(
        dt: Float,
        waveform: StereoWaveformFrame,
        features: AudioFeatureFrame,
        parameters: VisualParameters,
        influence: Float
    ) {
        let stepScale = (0.35 + parameters.warp * 0.95) * dt * (1.8 + features.bass * 2.0 + features.transient * 1.5)
        let l0 = waveform.leftSample(at: 0) * influence
        let l1 = waveform.leftSample(at: 160) * influence
        let r0 = waveform.rightSample(at: 0) * influence
        let r1 = waveform.rightSample(at: 160) * influence

        let ambientAngle = simSeconds * 2.1
        let ambientWeight = max(0.015, 0.07 * (1.0 - min(1.0, features.rms * 1.4)))
        let leftDelta = SIMD2<Float>(
            l0 * 1.15 + cos(ambientAngle) * ambientWeight,
            l1 * 1.15 + sin(ambientAngle * 1.3) * ambientWeight
        ) * stepScale
        let rightDelta = SIMD2<Float>(
            r0 * 1.15 - sin(ambientAngle * 1.1) * ambientWeight,
            r1 * 1.15 + cos(ambientAngle * 0.9) * ambientWeight
        ) * stepScale

        fireFlyLeft = wrapUnit(fireFlyLeft + leftDelta)
        fireFlyRight = wrapUnit(fireFlyRight + rightDelta)

        let leftBright = min(1.0, 0.14 + abs(l0) * 0.85 + features.rms * 0.55 + features.transient * 0.40)
        let rightBright = min(1.0, 0.14 + abs(r0) * 0.85 + features.rms * 0.55 + features.transient * 0.40)
        shaderState.fireFlies = (
            SIMD4<Float>(fireFlyLeft.x, fireFlyLeft.y, leftDelta.x, leftDelta.y),
            SIMD4<Float>(fireFlyRight.x, fireFlyRight.y, rightDelta.x, rightDelta.y)
        )

        withUnsafeMutableBytes(of: &shaderState.fireFlyTrail) { raw in
            let trail = raw.assumingMemoryBound(to: SIMD4<Float>.self)
            for i in stride(from: 7, through: 1, by: -1) {
                trail[i] = trail[i - 1]
                trail[i].z = 1.0 - Float(i) / 8.0
                trail[8 + i] = trail[8 + i - 1]
                trail[8 + i].z = 1.0 - Float(i) / 8.0
            }
            trail[0] = SIMD4<Float>(fireFlyLeft.x, fireFlyLeft.y, 1.0, leftBright)
            trail[8] = SIMD4<Float>(fireFlyRight.x, fireFlyRight.y, 1.0, rightBright)
        }
    }

    private mutating func stepZippy(
        dt: Float,
        waveform: StereoWaveformFrame,
        features: AudioFeatureFrame,
        parameters: VisualParameters,
        influence: Float
    ) {
        let scale = (0.45 + parameters.warp * 1.15) * dt * 3.0
        var sumDL: Float = 0
        var sumDR: Float = 0
        for i in stride(from: 4, to: 128, by: 8) {
            sumDL += waveform.leftSample(at: i) - waveform.leftSample(at: i - 4)
            sumDR += waveform.rightSample(at: i) - waveform.rightSample(at: i - 4)
        }
        let dL = (sumDL / 16.0) * influence
        let dR = (sumDR / 16.0) * influence
        let phase = simSeconds * 3.3
        let ambientWeight = max(0.02, 0.10 * (1.0 - min(1.0, features.rms * 1.4)))

        // Opposite handedness between left and right differential walkers (`CR-WAVE-01` Zippy).
        let stepL = SIMD2<Float>(
            dL * 1.65 + cos(phase) * ambientWeight,
            dR * 1.65 + sin(phase * 1.4) * ambientWeight
        ) * scale
        let stepR = SIMD2<Float>(
            -dR * 1.65 - cos(phase * 1.2) * ambientWeight,
            dL * 1.65 + sin(phase * 0.85) * ambientWeight
        ) * scale

        zippyLeft = wrapUnit(zippyLeft + stepL)
        zippyRight = wrapUnit(zippyRight + stepR)

        let leftBright = min(1.0, 0.14 + abs(dL) * 1.8 + features.flux * 0.55 + features.transient * 0.40)
        let rightBright = min(1.0, 0.14 + abs(dR) * 1.8 + features.flux * 0.55 + features.transient * 0.40)
        shaderState.zippy = (
            SIMD4<Float>(zippyLeft.x, zippyLeft.y, stepL.x, stepL.y),
            SIMD4<Float>(zippyRight.x, zippyRight.y, stepR.x, stepR.y)
        )

        withUnsafeMutableBytes(of: &shaderState.zippyTrail) { raw in
            let trail = raw.assumingMemoryBound(to: SIMD4<Float>.self)
            for i in stride(from: 7, through: 1, by: -1) {
                trail[i] = trail[i - 1]
                trail[i].z = 1.0 - Float(i) / 8.0
                trail[8 + i] = trail[8 + i - 1]
                trail[8 + i].z = 1.0 - Float(i) / 8.0
            }
            trail[0] = SIMD4<Float>(zippyLeft.x, zippyLeft.y, 1.0, leftBright)
            trail[8] = SIMD4<Float>(zippyRight.x, zippyRight.y, 1.0, rightBright)
        }
    }

    private mutating func stepPyro(
        dt: Float,
        beatEdge: Bool,
        features: AudioFeatureFrame,
        parameters: VisualParameters
    ) {
        let gravity: Float = 0.62 + parameters.warp * 0.45
        let count = Int(SHADER_PYRO_PARTICLES)
        let sinceLaunch = simSeconds - lastPyroLaunchTime

        let shouldLaunch = (beatEdge && sinceLaunch >= 0.14)
            || (features.rms > 0.08 && sinceLaunch >= 0.48)
            || (sinceLaunch >= 1.25)

        var localRNG = rng
        var localNextSlot = nextPyroSlot
        var particlesTuple = shaderState.pyroParticles
        var metaTuple = shaderState.pyroMeta

        withUnsafeMutableBytes(of: &particlesTuple) { pRaw in
            withUnsafeMutableBytes(of: &metaTuple) { mRaw in
                let particles = pRaw.assumingMemoryBound(to: SIMD4<Float>.self)
                let meta = mRaw.assumingMemoryBound(to: SIMD4<Float>.self)

                if shouldLaunch {
                    lastPyroLaunchTime = simSeconds
                    let burstCount = 8
                    let originX: Float = 0.18 + localRNG.unit() * 0.64
                    let originY: Float = 0.78 + localRNG.unit() * 0.14
                    let burstSpeed: Float = 0.32 + features.bass * 0.35 + features.transient * 0.35 + parameters.intensity * 0.18

                    for _ in 0..<burstCount {
                        let slot = localNextSlot % count
                        localNextSlot += 1
                        let angle = -Float.pi * (0.15 + localRNG.unit() * 0.70)
                        let speed = burstSpeed * (0.65 + localRNG.unit() * 0.55)
                        let vx = cos(angle) * speed * 1.15
                        let vy = sin(angle) * speed * 1.35
                        particles[slot] = SIMD4<Float>(originX, originY, vx, vy)
                        meta[slot] = SIMD4<Float>(
                            1.0,
                            min(1.0, 0.55 + features.peak * 0.45),
                            0.012 + localRNG.unit() * 0.010,
                            1.0
                        )
                    }
                }

                for i in 0..<count {
                    guard meta[i].w > 0.5 else { continue }
                    var p = particles[i]
                    var m = meta[i]

                    p.x += p.z * dt
                    p.y += p.w * dt
                    p.w += gravity * dt // Downward gravity in top-left UV

                    // Side-wall horizontal bounce
                    if p.x < 0.03 {
                        p.x = 0.03
                        p.z = abs(p.z) * 0.85
                    } else if p.x > 0.97 {
                        p.x = 0.97
                        p.z = -abs(p.z) * 0.85
                    }

                    // Gentle ceiling bounce if fast burst hits top
                    if p.y < 0.03 {
                        p.y = 0.03
                        p.w = abs(p.w) * 0.45
                    }

                    m.x -= dt * (0.48 + (1.0 - parameters.decay) * 0.45)
                    if m.x <= 0.0 || p.y > 1.05 {
                        m.x = 0
                        m.w = 0
                    }

                    particles[i] = p
                    meta[i] = m
                }
            }
        }
        shaderState.pyroParticles = particlesTuple
        shaderState.pyroMeta = metaTuple
        rng = localRNG
        nextPyroSlot = localNextSlot
    }

    private mutating func stepWarp(
        dt: Float,
        beatEdge: Bool,
        features: AudioFeatureFrame,
        parameters: VisualParameters
    ) {
        let count = Int(SHADER_WARP_RINGS)
        let sinceSpawn = simSeconds - lastWarpLaunchTime
        let shouldSpawn = (beatEdge && sinceSpawn >= 0.16)
            || (features.rms > 0.06 && sinceSpawn >= 0.55)
            || (sinceSpawn >= 1.10)

        var localRNG = rng
        var localNextSlot = nextWarpSlot
        var ringsTuple = shaderState.warpRings
        var metaTuple = shaderState.warpMeta

        withUnsafeMutableBytes(of: &ringsTuple) { rRaw in
            withUnsafeMutableBytes(of: &metaTuple) { mRaw in
                let rings = rRaw.assumingMemoryBound(to: SIMD4<Float>.self)
                let meta = mRaw.assumingMemoryBound(to: SIMD4<Float>.self)

                if shouldSpawn {
                    lastWarpLaunchTime = simSeconds
                    let slot = localNextSlot % count
                    localNextSlot += 1
                    let radialSpeed = 0.34 + features.transient * 0.42 + features.bass * 0.25 + parameters.warp * 0.20
                    let sign: Float = (localNextSlot & 1) == 0 ? 1.0 : -1.0
                    let angularSpeed = sign * (1.2 + parameters.rotation * 2.4 + features.mid * 1.8)
                    let spokes = Float(5 + (localNextSlot % 5))
                    rings[slot] = SIMD4<Float>(0.025, localRNG.unit() * 6.2831853, radialSpeed, angularSpeed)
                    meta[slot] = SIMD4<Float>(
                        min(1.0, 0.55 + features.peak * 0.45),
                        0.014 + features.bass * 0.010,
                        spokes,
                        1.0
                    )
                }

                let deceleration = pow(0.62, dt)
                for i in 0..<count {
                    guard meta[i].w > 0.5 else { continue }
                    var r = rings[i]
                    var m = meta[i]

                    r.x += r.z * dt
                    r.y += r.w * dt
                    r.z = max(0.08, r.z * deceleration)

                    if r.x > 0.78 {
                        m.w = 0
                        m.x = 0
                    } else {
                        let fade = 1.0 - max(0.0, (r.x - 0.50) / 0.28)
                        m.x = min(m.x, fade)
                    }

                    rings[i] = r
                    meta[i] = m
                }
            }
        }
        shaderState.warpRings = ringsTuple
        shaderState.warpMeta = metaTuple
        rng = localRNG
        nextWarpSlot = localNextSlot
    }

    private func wrapUnit(_ v: SIMD2<Float>) -> SIMD2<Float> {
        SIMD2<Float>(v.x - floor(v.x), v.y - floor(v.y))
    }

    private func clampUnit(_ value: Float, min low: Float, max high: Float) -> Float {
        Self.clampUnit(value, min: low, max: high)
    }

    private static func clampUnit(_ value: Float, min low: Float, max high: Float) -> Float {
        Swift.min(high, Swift.max(low, value.isFinite ? value : 0.5))
    }
}
