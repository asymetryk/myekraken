import Accelerate
import Foundation
import os.lock
import simd
import Synchronization

/// Two SIMD vectors avoid heap allocation when a feature frame is copied by renderer.
public struct BandSpectrum: Sendable, Equatable {
    public var low: SIMD16<Float>
    public var high: SIMD16<Float>

    public init(low: SIMD16<Float> = .zero, high: SIMD16<Float> = .zero) {
        self.low = low
        self.high = high
    }

    public static let zero = BandSpectrum()

    public subscript(index: Int) -> Float {
        precondition(index >= 0 && index < 32, "Band index out of range")
        return index < 16 ? low[index] : high[index - 16]
    }
}

public struct AudioFeatureFrame: Sendable, Equatable {
    public var sequence: UInt64
    public var hostTime: UInt64
    public var sampleRate: Double
    public var bands: BandSpectrum
    public var rms: Float
    public var peak: Float
    public var bass: Float
    public var mid: Float
    public var treble: Float
    public var flux: Float
    public var transient: Float

    public init(
        sequence: UInt64 = 0,
        hostTime: UInt64 = 0,
        sampleRate: Double = 0,
        bands: BandSpectrum = .zero,
        rms: Float = 0,
        peak: Float = 0,
        bass: Float = 0,
        mid: Float = 0,
        treble: Float = 0,
        flux: Float = 0,
        transient: Float = 0
    ) {
        self.sequence = sequence
        self.hostTime = hostTime
        self.sampleRate = sampleRate
        self.bands = bands
        self.rms = rms
        self.peak = peak
        self.bass = bass
        self.mid = mid
        self.treble = treble
        self.flux = flux
        self.transient = transient
    }

    public static let zero = AudioFeatureFrame()
}

/// Protocol lets analyzer consume any SPSC ring implementation without coupling its worker to capture code.
public protocol AudioAnalyzerSampleSource: AnyObject {
    func readSamples(into destination: UnsafeMutablePointer<Float>, maxCount: Int) -> Int
    var analyzerSampleRate: Double { get }
    var analyzerHostTime: UInt64 { get }
    var analyzerDiscontinuitySequence: UInt64 { get }
    var analyzerBacklog: Int { get }
    var analyzerDroppedSamples: UInt64 { get }
}

/// Lock is held only while publishing/copying one value; capture code never touches this store.
public final class AudioFeatureSnapshotStore: @unchecked Sendable {
    private var slots = [AudioFeatureFrame.zero, AudioFeatureFrame.zero]
    private var published = 0
    private var lock = os_unfair_lock_s()

    public init() {}

    public func publish(_ frame: AudioFeatureFrame) {
        os_unfair_lock_lock(&lock)
        let target = published ^ 1
        slots[target] = frame
        published = target
        os_unfair_lock_unlock(&lock)
    }

    public func copy() -> AudioFeatureFrame {
        os_unfair_lock_lock(&lock)
        let value = slots[published]
        os_unfair_lock_unlock(&lock)
        return value
    }
}

public struct AudioAnalyzerMetrics: Sendable, Equatable {
    public var latencySeconds: Double = 0
    public var overruns: UInt64 = 0
    public var droppedSamples: UInt64 = 0
    public var currentLevel: Float = 0
    public var discontinuitySequence: UInt64 = 0
    public var sampleRate: Double = 0
    public var hostTime: UInt64 = 0
    public var backlogSamples: Int = 0

    public init() {}
}

/// Fixed 2048-point, Hann-windowed analyzer. Call start/stop from a non-realtime context.
public final class AudioAnalyzer: @unchecked Sendable {
    public static let fftSize = 2048
    public static let hopSize = 1024
    private static let fluxBaselineWindow = 8

    public let snapshots: AudioFeatureSnapshotStore

    private let source: AudioAnalyzerSampleSource?
    private let workerQueue = DispatchQueue(label: "com.myekraken.audio-analyzer", qos: .userInitiated)
    private let isRunningFlag = Atomic<Bool>(false)
    private let loopGeneration = Atomic<UInt64>(0)
    private let pendingResetGeneration = Atomic<UInt64>(0)
    private let pendingResetSequence = Atomic<UInt64>(0)

    private var observedResetGeneration: UInt64 = 0
    private var samples = [Float](repeating: 0, count: AudioAnalyzer.fftSize)
    private var readBuffer = [Float](repeating: 0, count: AudioAnalyzer.fftSize)
    private var windowedBuffer = [Float](repeating: 0, count: AudioAnalyzer.fftSize)
    private var window = [Float](repeating: 0, count: AudioAnalyzer.fftSize)
    private var fftInputReal = [Float](repeating: 0, count: AudioAnalyzer.fftSize / 2)
    private var fftInputImag = [Float](repeating: 0, count: AudioAnalyzer.fftSize / 2)
    private var fftResultReal = [Float](repeating: 0, count: AudioAnalyzer.fftSize / 2)
    private var fftResultImag = [Float](repeating: 0, count: AudioAnalyzer.fftSize / 2)
    private var magnitudes = [Float](repeating: 0, count: AudioAnalyzer.fftSize / 2)
    private var previousMagnitudes = [Float](repeating: 0, count: AudioAnalyzer.fftSize / 2)
    private var bands = [Float](repeating: 0, count: 32)
    private var smoothedBands = [Float](repeating: 0, count: 32)
    private var fluxHistory = [Float](repeating: 0, count: AudioAnalyzer.fluxBaselineWindow)
    private var fluxHistoryIndex = 0
    private var fluxHistoryCount = 0

    private var fft: vDSP.FFT<DSPSplitComplex>?
    private var sampleRate = 48_000.0
    private var sequence: UInt64 = 0
    private var sampleCursor = 0
    private var envelope: Float = 0
    private var agcEnvelope: Float = 0.08
    private var lastDiscontinuitySequence: UInt64 = 0
    private var smoothed = [Float](repeating: 0, count: 7)
    private var metrics = AudioAnalyzerMetrics()
    private var metricsLock = os_unfair_lock_s()
    private var lastHostTime: UInt64 = 0

    public var isRunning: Bool {
        isRunningFlag.load(ordering: .acquiring)
    }

    public init(
        source: AudioAnalyzerSampleSource? = nil,
        snapshots: AudioFeatureSnapshotStore = .init()
    ) {
        self.source = source
        self.snapshots = snapshots
        vDSP_hann_window(&window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        fft = vDSP.FFT(log2n: 11, radix: .radix2, ofType: DSPSplitComplex.self)
    }

    public func start() {
        guard source != nil else { return }
        let (exchanged, _) = isRunningFlag.compareExchange(
            expected: false,
            desired: true,
            ordering: .acquiringAndReleasing
        )
        guard exchanged else { return }
        let generation = loopGeneration.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
        workerQueue.async { [weak self] in
            self?.pollStep(generation: generation)
        }
    }

    public func stop() {
        isRunningFlag.store(false, ordering: .releasing)
        loopGeneration.wrappingAdd(1, ordering: .releasing)
    }

    public func reset(discontinuitySequence: UInt64) {
        pendingResetSequence.store(discontinuitySequence, ordering: .releasing)
        pendingResetGeneration.wrappingAdd(1, ordering: .releasing)
        workerQueue.async { [weak self] in
            self?.applyPendingResetIfNeeded()
        }
    }

    /// Feed a frame from tests or a coordinator worker. Never call from capture callback.
    public func append(_ input: UnsafeBufferPointer<Float>, sampleRate: Double, hostTime: UInt64) {
        let owned = [Float](input)
        workerQueue.async { [weak self] in
            guard let self else { return }
            self.applyPendingResetIfNeeded()
            owned.withUnsafeBufferPointer { buffer in
                self.ingest(buffer, sampleRate: sampleRate, hostTime: hostTime)
            }
        }
    }

    public func latestMetrics() -> AudioAnalyzerMetrics {
        os_unfair_lock_lock(&metricsLock)
        let value = metrics
        os_unfair_lock_unlock(&metricsLock)
        return value
    }

    private func applyPendingResetIfNeeded() {
        let requestedGeneration = pendingResetGeneration.load(ordering: .acquiring)
        guard requestedGeneration != observedResetGeneration else { return }
        observedResetGeneration = requestedGeneration
        let requestedSequence = pendingResetSequence.load(ordering: .acquiring)
        resetState(discontinuitySequence: requestedSequence)
    }

    private func pollStep(generation: UInt64) {
        guard isRunningFlag.load(ordering: .acquiring),
              loopGeneration.load(ordering: .acquiring) == generation,
              let source else {
            isRunningFlag.store(false, ordering: .releasing)
            return
        }

        applyPendingResetIfNeeded()

        let discontinuity = source.analyzerDiscontinuitySequence
        if discontinuity != lastDiscontinuitySequence {
            resetState(discontinuitySequence: discontinuity)
        }

        let rate = source.analyzerSampleRate
        let hostTime = source.analyzerHostTime
        let backlog = source.analyzerBacklog
        let dropped = source.analyzerDroppedSamples

        os_unfair_lock_lock(&metricsLock)
        metrics.droppedSamples = dropped
        metrics.backlogSamples = backlog
        metrics.discontinuitySequence = discontinuity
        metrics.sampleRate = rate
        metrics.hostTime = hostTime
        metrics.latencySeconds = Double(Self.fftSize + backlog) / max(1, rate)
        os_unfair_lock_unlock(&metricsLock)

        var processedChunks = 0
        var drained = false
        while processedChunks < 4 &&
              isRunningFlag.load(ordering: .acquiring) &&
              loopGeneration.load(ordering: .acquiring) == generation {
            let currentDiscontinuity = source.analyzerDiscontinuitySequence
            if currentDiscontinuity != lastDiscontinuitySequence {
                resetState(discontinuitySequence: currentDiscontinuity)
            }
            let count = readBuffer.withUnsafeMutableBufferPointer { buffer in
                source.readSamples(into: buffer.baseAddress!, maxCount: buffer.count)
            }
            if count > 0 {
                let postDiscontinuity = source.analyzerDiscontinuitySequence
                if postDiscontinuity != lastDiscontinuitySequence {
                    resetState(discontinuitySequence: postDiscontinuity)
                }
                let currentRate = source.analyzerSampleRate
                let currentHostTime = source.analyzerHostTime
                let currentBacklog = source.analyzerBacklog
                let currentDropped = source.analyzerDroppedSamples
                os_unfair_lock_lock(&metricsLock)
                metrics.droppedSamples = currentDropped
                metrics.backlogSamples = currentBacklog
                metrics.discontinuitySequence = lastDiscontinuitySequence
                metrics.sampleRate = currentRate
                metrics.hostTime = currentHostTime
                metrics.latencySeconds = Double(Self.fftSize + currentBacklog) / max(1, currentRate)
                os_unfair_lock_unlock(&metricsLock)

                readBuffer.withUnsafeBufferPointer { buffer in
                    ingest(
                        UnsafeBufferPointer(start: buffer.baseAddress!, count: count),
                        sampleRate: currentRate,
                        hostTime: currentHostTime
                    )
                }
                processedChunks += 1
            } else {
                drained = true
                break
            }
        }

        guard isRunningFlag.load(ordering: .acquiring),
              loopGeneration.load(ordering: .acquiring) == generation else {
            return
        }

        if drained {
            workerQueue.asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self] in
                self?.pollStep(generation: generation)
            }
        } else {
            workerQueue.async { [weak self] in
                self?.pollStep(generation: generation)
            }
        }
    }

    private func resetState(discontinuitySequence value: UInt64) {
        lastDiscontinuitySequence = value
        sampleCursor = 0
        for i in samples.indices { samples[i] = 0 }
        for i in windowedBuffer.indices { windowedBuffer[i] = 0 }
        for i in magnitudes.indices { magnitudes[i] = 0 }
        for i in previousMagnitudes.indices { previousMagnitudes[i] = 0 }
        for i in bands.indices { bands[i] = 0 }
        for i in smoothedBands.indices { smoothedBands[i] = 0 }
        for i in smoothed.indices { smoothed[i] = 0 }
        for i in fluxHistory.indices { fluxHistory[i] = 0 }
        fluxHistoryIndex = 0
        fluxHistoryCount = 0
        envelope = 0
        agcEnvelope = 0.08
        lastHostTime = 0
        snapshots.publish(.zero)
    }

    private func ingest(_ input: UnsafeBufferPointer<Float>, sampleRate rate: Double, hostTime: UInt64) {
        guard rate.isFinite, rate > 0 else { return }
        if rate != sampleRate {
            resetState(discontinuitySequence: lastDiscontinuitySequence)
            sampleRate = rate
        }

        for value in input {
            samples[sampleCursor] = value.isFinite ? value : 0
            sampleCursor += 1
            if sampleCursor == Self.fftSize {
                analyze(hostTime: hostTime)
                samples.withUnsafeMutableBufferPointer { pointer in
                    memmove(
                        pointer.baseAddress!,
                        pointer.baseAddress!.advanced(by: Self.hopSize),
                        Self.hopSize * MemoryLayout<Float>.stride
                    )
                }
                sampleCursor = Self.hopSize
            }
        }
    }

    private func analyze(hostTime: UInt64) {
        // Compute unwindowed time-domain RMS and peak before applying the Hann window.
        var rawRMS: Float = 0
        var rawPeak: Float = 0
        samples.withUnsafeBufferPointer { src in
            vDSP_rmsqv(src.baseAddress!, 1, &rawRMS, vDSP_Length(Self.fftSize))
            vDSP_maxmgv(src.baseAddress!, 1, &rawPeak, vDSP_Length(Self.fftSize))
        }

        let hopDuration = Double(Self.hopSize) / max(1.0, sampleRate)
        let agcRelease = Float(exp(-hopDuration / 2.2))
        let noiseGate: Float = 0.002 // ~ -54 dBFS
        let isAudible = rawPeak >= noiseGate
        if isAudible {
            agcEnvelope = max(rawPeak, agcEnvelope * agcRelease)
        } else {
            agcEnvelope = max(0.04, agcEnvelope * agcRelease)
        }
        let agcGain = isAudible ? min(14.0, 0.85 / max(0.04, agcEnvelope)) : 0.0

        let rms = isAudible ? clamp(pow(clamp(rawRMS * agcGain * 1.45), 0.90)) : 0
        let peak = isAudible ? clamp(rawPeak * agcGain) : 0

        windowedBuffer.withUnsafeMutableBufferPointer { dst in
            samples.withUnsafeBufferPointer { src in
                vDSP_vmul(
                    src.baseAddress!,
                    1,
                    window,
                    1,
                    dst.baseAddress!,
                    1,
                    vDSP_Length(Self.fftSize)
                )
            }
        }

        windowedBuffer.withUnsafeBufferPointer { buffer in
            fftInputReal.withUnsafeMutableBufferPointer { real in
                fftInputImag.withUnsafeMutableBufferPointer { imag in
                    fftResultReal.withUnsafeMutableBufferPointer { resultReal in
                        fftResultImag.withUnsafeMutableBufferPointer { resultImag in
                            var inputSplit = DSPSplitComplex(
                                realp: real.baseAddress!,
                                imagp: imag.baseAddress!
                            )
                            var outputSplit = DSPSplitComplex(
                                realp: resultReal.baseAddress!,
                                imagp: resultImag.baseAddress!
                            )
                            buffer.baseAddress!.withMemoryRebound(
                                to: DSPComplex.self,
                                capacity: Self.fftSize / 2
                            ) { complex in
                                vDSP_ctoz(complex, 2, &inputSplit, 1, vDSP_Length(Self.fftSize / 2))
                            }
                            fft?.forward(input: inputSplit, output: &outputSplit)
                            magnitudes.withUnsafeMutableBufferPointer { output in
                                vDSP_zvmags(
                                    &outputSplit,
                                    1,
                                    output.baseAddress!,
                                    1,
                                    vDSP_Length(output.count)
                                )
                            }
                        }
                    }
                }
            }
        }

        let scale = 1.0 / Float(Self.fftSize)
        for i in magnitudes.indices {
            magnitudes[i] = sqrt(max(0, magnitudes[i])) * scale
        }

        var flux: Float = 0
        for i in 1..<magnitudes.count {
            let delta = magnitudes[i] - previousMagnitudes[i]
            if delta > 0 {
                flux += delta
            }
        }

        // Onset/transient detection: positive spectral flux above a short moving baseline.
        let baseline: Float
        if fluxHistoryCount > 0 {
            var sum: Float = 0
            for i in 0..<fluxHistoryCount {
                sum += fluxHistory[i]
            }
            baseline = sum / Float(fluxHistoryCount)
        } else {
            baseline = 0
        }
        let onsetFlux = max(0, flux - baseline * 1.25)
        fluxHistory[fluxHistoryIndex] = flux
        fluxHistoryIndex = (fluxHistoryIndex + 1) % Self.fluxBaselineWindow
        if fluxHistoryCount < Self.fluxBaselineWindow {
            fluxHistoryCount += 1
        }

        let spectralScale = agcGain * 3.1

        for band in 0..<32 {
            let lowHz = 30.0 * pow(600.0, Double(band) / 32.0)
            let highHz = 30.0 * pow(600.0, Double(band + 1) / 32.0)
            let lo = max(1, Int(lowHz * Double(Self.fftSize) / sampleRate))
            let hi = min(magnitudes.count - 1, max(lo, Int(highHz * Double(Self.fftSize) / sampleRate)))
            if isAudible && hi >= lo {
                var sumSquares: Float = 0
                for idx in lo...hi {
                    let m = magnitudes[idx]
                    sumSquares += m * m
                }
                let bandRMS = sqrt(sumSquares)
                let tilt: Float = 1.0 + 2.2 * (Float(band) / 31.0)
                let scaled = clamp(bandRMS * spectralScale * tilt * 1.15)
                bands[band] = pow(scaled, 0.65)
            } else {
                bands[band] = 0
            }
        }

        for i in magnitudes.indices {
            previousMagnitudes[i] = magnitudes[i]
        }

        let rawBass = bandEnergy(magnitudes, low: 30, high: 250)
        let rawMid = bandEnergy(magnitudes, low: 250, high: 4_000)
        let rawTreble = bandEnergy(magnitudes, low: 4_000, high: min(18_000, sampleRate / 2))

        // Perceptual tilt + AGC scaling so real broadband music (-26 to -6 dBFS) drives full 0...1 range.
        let bass = isAudible ? clamp(rawBass * spectralScale * 1.05) : 0
        let mid = isAudible ? clamp(rawMid * spectralScale * 1.55) : 0
        let treble = isAudible ? clamp(rawTreble * spectralScale * 2.60) : 0

        let scaledFlux = isAudible ? clamp(flux * max(2.5, agcGain * 3.8)) : 0
        let onsetRatio = onsetFlux / max(0.0035, baseline)
        let scaledTransient = isAudible ? clamp(max(onsetFlux * agcGain * 9.0, onsetRatio * 0.55)) : 0

        let rawValues: (Float, Float, Float, Float, Float, Float, Float) = (
            rms,
            peak,
            bass,
            mid,
            treble,
            scaledFlux,
            scaledTransient
        )

        // Compute attack/release alphas from actual hop duration.
        let attackAlpha = Float(1.0 - exp(-hopDuration / 0.012))
        let releaseAlpha = Float(1.0 - exp(-hopDuration / 0.16))
        let transientAttack = Float(1.0 - exp(-hopDuration / 0.007))
        let transientRelease = Float(1.0 - exp(-hopDuration / 0.09))

        func smooth(_ target: Float, index: Int, attack: Float, release: Float) {
            let alpha = target > smoothed[index] ? attack : release
            smoothed[index] += (target - smoothed[index]) * alpha
        }

        smooth(rawValues.0, index: 0, attack: attackAlpha, release: releaseAlpha)
        smooth(rawValues.1, index: 1, attack: attackAlpha, release: releaseAlpha)
        smooth(rawValues.2, index: 2, attack: attackAlpha, release: releaseAlpha)
        smooth(rawValues.3, index: 3, attack: attackAlpha, release: releaseAlpha)
        smooth(rawValues.4, index: 4, attack: attackAlpha, release: releaseAlpha)
        smooth(rawValues.5, index: 5, attack: attackAlpha, release: releaseAlpha)
        smooth(rawValues.6, index: 6, attack: transientAttack, release: transientRelease)

        let envelopeRelease = Float(exp(-hopDuration / 1.5))
        let peakLevel = smoothed.max() ?? 0
        envelope = max(peakLevel, envelope * envelopeRelease)

        for i in 0..<32 {
            let target = bands[i]
            let alpha = target > smoothedBands[i] ? attackAlpha : releaseAlpha
            smoothedBands[i] += (target - smoothedBands[i]) * alpha
        }

        var low = SIMD16<Float>.zero
        var high = SIMD16<Float>.zero
        for i in 0..<16 {
            low[i] = clamp(smoothedBands[i])
            high[i] = clamp(smoothedBands[i + 16])
        }

        sequence &+= 1
        snapshots.publish(
            AudioFeatureFrame(
                sequence: sequence,
                hostTime: hostTime,
                sampleRate: sampleRate,
                bands: BandSpectrum(low: low, high: high),
                rms: smoothed[0],
                peak: smoothed[1],
                bass: smoothed[2],
                mid: smoothed[3],
                treble: smoothed[4],
                flux: smoothed[5],
                transient: smoothed[6]
            )
        )

        os_unfair_lock_lock(&metricsLock)
        metrics.currentLevel = smoothed[0]
        metrics.sampleRate = sampleRate
        metrics.hostTime = hostTime
        metrics.latencySeconds = Double(Self.fftSize + metrics.backlogSamples) / max(1, sampleRate)
        lastHostTime = hostTime
        os_unfair_lock_unlock(&metricsLock)
    }

    private func bandEnergy(_ values: [Float], low: Double, high: Double) -> Float {
        let a = max(1, Int(low * Double(Self.fftSize) / sampleRate))
        let b = min(values.count - 1, Int(high * Double(Self.fftSize) / sampleRate))
        guard b >= a else { return 0 }
        var sumSquares: Float = 0
        for i in a...b {
            let v = values[i]
            sumSquares += v * v
        }
        return sqrt(sumSquares)
    }

    private func clamp(_ x: Float) -> Float {
        x.isFinite ? min(1, max(0, x)) : 0
    }
}
