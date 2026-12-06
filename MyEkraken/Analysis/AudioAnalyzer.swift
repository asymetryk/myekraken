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

    public init(sequence: UInt64 = 0, hostTime: UInt64 = 0, sampleRate: Double = 0,
                bands: BandSpectrum = .zero, rms: Float = 0, peak: Float = 0,
                bass: Float = 0, mid: Float = 0, treble: Float = 0,
                flux: Float = 0, transient: Float = 0) {
        self.sequence = sequence; self.hostTime = hostTime; self.sampleRate = sampleRate
        self.bands = bands; self.rms = rms; self.peak = peak; self.bass = bass
        self.mid = mid; self.treble = treble; self.flux = flux; self.transient = transient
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
    public let snapshots: AudioFeatureSnapshotStore

    private let source: AudioAnalyzerSampleSource?
    private let workerQueue = DispatchQueue(label: "com.myekraken.audio-analyzer", qos: .userInitiated)
    private var running = false
    private var samples = [Float](repeating: 0, count: AudioAnalyzer.fftSize * 3)
    private var frameBuffer = [Float](repeating: 0, count: AudioAnalyzer.fftSize)
    private var window = [Float](repeating: 0, count: AudioAnalyzer.fftSize)
    private var fftInput = [Float](repeating: 0, count: AudioAnalyzer.fftSize / 2)
    private var fftOutput = [Float](repeating: 0, count: AudioAnalyzer.fftSize / 2)
    private var fftResultReal = [Float](repeating: 0, count: AudioAnalyzer.fftSize / 2)
    private var fftResultImag = [Float](repeating: 0, count: AudioAnalyzer.fftSize / 2)
    private var previousMagnitudes = [Float](repeating: 0, count: AudioAnalyzer.fftSize / 2)
    private var fft: vDSP.FFT<DSPSplitComplex>?
    private var sampleRate = 48_000.0
    private var sequence: UInt64 = 0
    private var sampleCursor = 0
    private var envelope: Float = 0
    private var lastDiscontinuitySequence: UInt64 = 0
    private let pendingResetSequence = Atomic<UInt64>(0)
    private var smoothed = [Float](repeating: 0, count: 7)
    private var metrics = AudioAnalyzerMetrics()
    private var metricsLock = os_unfair_lock_s()
    private var lastHostTime: UInt64 = 0

    public init(source: AudioAnalyzerSampleSource? = nil, snapshots: AudioFeatureSnapshotStore = .init()) {
        self.source = source
        self.snapshots = snapshots
        vDSP_hann_window(&window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        fft = vDSP.FFT(log2n: 11, radix: .radix2, ofType: DSPSplitComplex.self)
    }

    public func start() {
        workerQueue.async { [weak self] in
            guard let self, !self.running else { return }
            self.running = true
            self.consumeLoop()
        }
    }
    public func stop() { workerQueue.async { [weak self] in self?.running = false } }
    public func reset(discontinuitySequence: UInt64) { pendingResetSequence.store(discontinuitySequence, ordering: .releasing); workerQueue.async { [weak self] in guard let self, !self.running else { return }; self.resetState(discontinuitySequence: discontinuitySequence) } }
    /// Feed a frame from tests or a coordinator worker. Never call from capture callback.
    public func append(_ input: UnsafeBufferPointer<Float>, sampleRate: Double, hostTime: UInt64) {
        let owned = [Float](input)
        workerQueue.async { [weak self] in
            owned.withUnsafeBufferPointer { self?.ingest($0, sampleRate: sampleRate, hostTime: hostTime) }
        }
    }
    public func latestMetrics() -> AudioAnalyzerMetrics {
        os_unfair_lock_lock(&metricsLock); let value = metrics; os_unfair_lock_unlock(&metricsLock); return value
    }

    private func consumeLoop() {
        while running {
            if let source {
                let requestedReset = pendingResetSequence.load(ordering: .acquiring)
                if requestedReset != 0 { if requestedReset != lastDiscontinuitySequence { resetState(discontinuitySequence: requestedReset) }; pendingResetSequence.store(0, ordering: .releasing) }
                let discontinuity = source.analyzerDiscontinuitySequence
                if discontinuity != lastDiscontinuitySequence { resetState(discontinuitySequence: discontinuity) }
                let rate = source.analyzerSampleRate
                let hostTime = source.analyzerHostTime
                let backlog = source.analyzerBacklog
                let dropped = source.analyzerDroppedSamples
                os_unfair_lock_lock(&metricsLock); metrics.droppedSamples=dropped; metrics.backlogSamples=backlog; metrics.discontinuitySequence=discontinuity; metrics.sampleRate=rate; metrics.hostTime=hostTime; metrics.latencySeconds=Double(Self.fftSize + backlog) / max(1, rate); os_unfair_lock_unlock(&metricsLock)
                let n = frameBuffer.withUnsafeMutableBufferPointer { buffer in source.readSamples(into: buffer.baseAddress!, maxCount: buffer.count) }
                if n > 0 { frameBuffer.withUnsafeBufferPointer { buffer in ingest(UnsafeBufferPointer(start: buffer.baseAddress!, count: n), sampleRate: rate, hostTime: hostTime) } }
                else { usleep(2_000) }
            } else { running = false }
        }
    }
    private func resetState(discontinuitySequence value: UInt64) { lastDiscontinuitySequence=value; sampleCursor=0; samples=Array(repeating:0,count:samples.count); frameBuffer=Array(repeating:0,count:frameBuffer.count); previousMagnitudes=Array(repeating:0,count:previousMagnitudes.count); smoothed=Array(repeating:0,count:smoothed.count); envelope=0; lastHostTime=0; snapshots.publish(.zero) }

    private func ingest(_ input: UnsafeBufferPointer<Float>, sampleRate rate: Double, hostTime: UInt64) {
        guard rate.isFinite, rate > 0 else { return }
        if rate != sampleRate { resetState(discontinuitySequence: lastDiscontinuitySequence); sampleRate = rate }
        for value in input {
            samples[sampleCursor] = value.isFinite ? value : 0
            sampleCursor += 1
            if sampleCursor == Self.fftSize { analyze(hostTime: hostTime); samples.withUnsafeMutableBufferPointer { p in memmove(p.baseAddress!, p.baseAddress!.advanced(by: Self.hopSize), Self.hopSize * MemoryLayout<Float>.stride) }; sampleCursor = Self.hopSize }
        }
}

    private func analyze(hostTime: UInt64) {
        frameBuffer.withUnsafeMutableBufferPointer { dst in
            samples.withUnsafeBufferPointer { src in
                vDSP_vmul(src.baseAddress!, 1, window, 1, dst.baseAddress!, 1, vDSP_Length(Self.fftSize))
            }
        }
        var magnitudes = [Float](repeating: 0, count: Self.fftSize / 2)
        frameBuffer.withUnsafeBufferPointer { buffer in
            fftInput.withUnsafeMutableBufferPointer { real in
                fftOutput.withUnsafeMutableBufferPointer { imag in
                    fftResultReal.withUnsafeMutableBufferPointer { resultReal in
                        fftResultImag.withUnsafeMutableBufferPointer { resultImag in
                            var inputSplit = DSPSplitComplex(realp: real.baseAddress!, imagp: imag.baseAddress!)
                            var outputSplit = DSPSplitComplex(realp: resultReal.baseAddress!, imagp: resultImag.baseAddress!)
                            buffer.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.fftSize / 2) { complex in
                                vDSP_ctoz(complex, 2, &inputSplit, 1, vDSP_Length(Self.fftSize / 2))
                            }
                            fft?.forward(input: inputSplit, output: &outputSplit)
                            magnitudes.withUnsafeMutableBufferPointer { output in
                                vDSP_zvmags(&outputSplit, 1, output.baseAddress!, 1, vDSP_Length(output.count))
                            }
                        }
                    }
                }
            }
        }
        let scale = 1 / Float(Self.fftSize)
        for i in magnitudes.indices { magnitudes[i] = sqrt(max(0, magnitudes[i])) * scale }
        let rms = clamp(sqrt(frameBuffer.reduce(0) { $0 + $1 * $1 } / Float(Self.fftSize)) * 2)
        let peak = clamp(frameBuffer.reduce(0) { max($0, abs($1)) })
        var bands = [Float](repeating: 0, count: 32)
        var flux: Float = 0
        for i in 1..<magnitudes.count { flux += max(0, magnitudes[i] - previousMagnitudes[i]) }
        for band in 0..<32 {
            let lowHz = 30 * pow(600, Double(band) / 32)
            let highHz = 30 * pow(600, Double(band + 1) / 32)
            let lo = max(1, Int(lowHz * Double(Self.fftSize) / sampleRate))
            let hi = min(magnitudes.count - 1, max(lo, Int(highHz * Double(Self.fftSize) / sampleRate)))
            if hi >= lo { bands[band] = magnitudes[lo...hi].reduce(0, +) / Float(hi - lo + 1) }
        }
        previousMagnitudes = magnitudes
        let bass = aggregate(magnitudes, low: 30, high: 250), mid = aggregate(magnitudes, low: 250, high: 4_000), treble = aggregate(magnitudes, low: 4_000, high: min(18_000, sampleRate / 2))
        let raw = [rms, peak, bass, mid, treble, clamp(flux * 12), clamp(flux * 30)]
        for i in 0..<7 { let attack: Float = 0.02 / 0.02; let alpha = raw[i] > smoothed[i] ? min(1, attack) : min(1, 0.02 / 0.18); smoothed[i] += (raw[i] - smoothed[i]) * alpha }
        let release = Float(exp(-1.0 / (1.5 * sampleRate / Double(Self.hopSize))))
        let peakLevel: Float = smoothed.max() ?? 0
        envelope = max(peakLevel, envelope * release)
        var low = SIMD16<Float>.zero, high = SIMD16<Float>.zero
        for i in 0..<16 { low[i] = clamp(bands[i] / max(0.0001, envelope)); high[i] = clamp(bands[i + 16] / max(0.0001, envelope)) }
        sequence &+= 1
        snapshots.publish(AudioFeatureFrame(sequence: sequence, hostTime: hostTime, sampleRate: sampleRate, bands: BandSpectrum(low: low, high: high), rms: smoothed[0], peak: smoothed[1], bass: smoothed[2], mid: smoothed[3], treble: smoothed[4], flux: smoothed[5], transient: smoothed[6]))
        os_unfair_lock_lock(&metricsLock); metrics.currentLevel = smoothed[0]; metrics.sampleRate = sampleRate; metrics.hostTime = hostTime; metrics.latencySeconds = Double(Self.fftSize + metrics.backlogSamples) / max(1, sampleRate); lastHostTime = hostTime; os_unfair_lock_unlock(&metricsLock)
}

    private func aggregate(_ values: [Float], low: Double, high: Double) -> Float {
        let a = max(1, Int(low * Double(Self.fftSize) / sampleRate))
        let b = min(values.count - 1, Int(high * Double(Self.fftSize) / sampleRate))
        guard b >= a else { return 0 }
        return clamp(values[a...b].max() ?? 0)
    }
    private func clamp(_ x: Float) -> Float { x.isFinite ? min(1, max(0, x)) : 0 }
}
