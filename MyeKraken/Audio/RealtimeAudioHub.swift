import Foundation
import ShaderTypes
import Synchronization

public struct StereoWaveformFrame: Sendable, Equatable {
    public static let sampleCount = Int(SHADER_WAVEFORM_SAMPLES)

    public var buffer: ShaderWaveformBuffer
    public var sampleRate: Double
    public var hostTime: UInt64
    public var sequence: UInt64
    public var discontinuitySequence: UInt64

    public init(
        buffer: ShaderWaveformBuffer = ShaderWaveformBuffer(),
        sampleRate: Double = 0,
        hostTime: UInt64 = 0,
        sequence: UInt64 = 0,
        discontinuitySequence: UInt64 = 0
    ) {
        self.buffer = buffer
        self.sampleRate = sampleRate
        self.hostTime = hostTime
        self.sequence = sequence
        self.discontinuitySequence = discontinuitySequence
    }

    public static let zero = StereoWaveformFrame()

    public func leftSample(at index: Int) -> Float {
        precondition(index >= 0 && index < Self.sampleCount, "Left sample index out of bounds")
        return withUnsafeBytes(of: buffer.left) { raw in
            raw.assumingMemoryBound(to: Float.self)[index]
        }
    }

    public func rightSample(at index: Int) -> Float {
        precondition(index >= 0 && index < Self.sampleCount, "Right sample index out of bounds")
        return withUnsafeBytes(of: buffer.right) { raw in
            raw.assumingMemoryBound(to: Float.self)[index]
        }
    }

    public static func == (lhs: StereoWaveformFrame, rhs: StereoWaveformFrame) -> Bool {
        guard lhs.sampleRate == rhs.sampleRate,
              lhs.hostTime == rhs.hostTime,
              lhs.sequence == rhs.sequence,
              lhs.discontinuitySequence == rhs.discontinuitySequence else {
            return false
        }
        return withUnsafeBytes(of: lhs.buffer) { lhsBytes in
            withUnsafeBytes(of: rhs.buffer) { rhsBytes in
                memcmp(lhsBytes.baseAddress!, rhsBytes.baseAddress!, MemoryLayout<ShaderWaveformBuffer>.size) == 0
            }
        }
    }
}

public final class StereoWaveformSnapshotStore: @unchecked Sendable {
    private static let sampleCount = StereoWaveformFrame.sampleCount
    private static let slotStride = sampleCount * 2 + 5
    private static let totalWords = slotStride * 2

    private let words = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: StereoWaveformSnapshotStore.totalWords)
    private let published = Atomic<Int>(0)
    private let minValidDiscontinuity = Atomic<UInt64>(0)

    public init() {
        for i in 0..<Self.totalWords {
            (words + i).initialize(to: Atomic<UInt64>(0))
        }
        (words + 0).pointee.store(2, ordering: .releasing)
    }

    deinit {
        for i in 0..<Self.totalWords {
            (words + i).deinitialize(count: 1)
        }
        words.deallocate()
    }

    /// Invalidates previously published waveform snapshots monotonically without writing from a non-producer thread.
    fileprivate func clear(minDiscontinuity: UInt64) {
        var current = minValidDiscontinuity.load(ordering: .acquiring)
        while minDiscontinuity > current {
            let (exchanged, observed) = minValidDiscontinuity.compareExchange(
                expected: current,
                desired: minDiscontinuity,
                ordering: .acquiringAndReleasing
            )
            if exchanged { return }
            current = observed
        }
    }

    fileprivate func publish(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        sampleRate: Double,
        hostTime: UInt64,
        sequence: UInt64,
        discontinuitySequence: UInt64
    ) {
        let slot = published.load(ordering: .acquiring) ^ 1
        let base = slot * Self.slotStride
        let prior = (words + base).pointee.load(ordering: .relaxed)
        let nextEven: UInt64 = (prior & ~UInt64(1)) &+ 2
        // Seqlock entry: store odd sequence then issue a release fence so ARM64 cannot reorder payload stores before it.
        (words + base).pointee.store(nextEven &- 1, ordering: .relaxed)
        myekraken_fence_release()

        for i in 0..<Self.sampleCount {
            (words + base + 1 + i).pointee.store(UInt64(left[i].bitPattern), ordering: .relaxed)
            (words + base + 1 + Self.sampleCount + i).pointee.store(UInt64(right[i].bitPattern), ordering: .relaxed)
        }

        let metaBase = base + 1 + Self.sampleCount * 2
        (words + metaBase + 0).pointee.store(sampleRate.bitPattern, ordering: .relaxed)
        (words + metaBase + 1).pointee.store(hostTime, ordering: .relaxed)
        (words + metaBase + 2).pointee.store(sequence, ordering: .relaxed)
        (words + metaBase + 3).pointee.store(discontinuitySequence, ordering: .relaxed)
        (words + base).pointee.store(nextEven, ordering: .releasing)
        published.store(slot, ordering: .releasing)
    }

    public func copy() -> StereoWaveformFrame {
        var result = StereoWaveformFrame()
        let requiredDiscontinuity = minValidDiscontinuity.load(ordering: .acquiring)
        while true {
            let slot = published.load(ordering: .acquiring)
            let base = slot * Self.slotStride
            let before = (words + base).pointee.load(ordering: .acquiring)
            guard before & 1 == 0 else { continue }

            withUnsafeMutableBytes(of: &result.buffer.left) { raw in
                let dst = raw.assumingMemoryBound(to: Float.self)
                for i in 0..<Self.sampleCount {
                    let bits = (words + base + 1 + i).pointee.load(ordering: .relaxed)
                    dst[i] = Float(bitPattern: UInt32(truncatingIfNeeded: bits))
                }
            }
            withUnsafeMutableBytes(of: &result.buffer.right) { raw in
                let dst = raw.assumingMemoryBound(to: Float.self)
                for i in 0..<Self.sampleCount {
                    let bits = (words + base + 1 + Self.sampleCount + i).pointee.load(ordering: .relaxed)
                    dst[i] = Float(bitPattern: UInt32(truncatingIfNeeded: bits))
                }
            }

            let metaBase = base + 1 + Self.sampleCount * 2
            result.sampleRate = Double(bitPattern: (words + metaBase + 0).pointee.load(ordering: .relaxed))
            result.hostTime = (words + metaBase + 1).pointee.load(ordering: .relaxed)
            result.sequence = (words + metaBase + 2).pointee.load(ordering: .relaxed)
            result.discontinuitySequence = (words + metaBase + 3).pointee.load(ordering: .relaxed)

            // Seqlock exit: acquire fence prevents ARM64 from reordering payload loads after the closing sequence check.
            myekraken_fence_acquire()
            let after = (words + base).pointee.load(ordering: .relaxed)
            if before == after && slot == published.load(ordering: .acquiring) {
                if result.discontinuitySequence < requiredDiscontinuity {
                    return StereoWaveformFrame()
                }
                return result
            }
        }
    }
}

public final class RealtimeAudioHub: RealtimeSampleSink, AudioDiscontinuitySink, @unchecked Sendable {
    public let analysisRing: AudioRingBuffer
    public let waveforms = StereoWaveformSnapshotStore()

    private let left = UnsafeMutablePointer<Float>.allocate(capacity: StereoWaveformFrame.sampleCount)
    private let right = UnsafeMutablePointer<Float>.allocate(capacity: StereoWaveformFrame.sampleCount)
    private let analysisScratch = UnsafeMutablePointer<Float>.allocate(capacity: 8192)
    private let discontinuitySequence = Atomic<UInt64>(0)
    private let resetGeneration = Atomic<UInt64>(0)

    // Producer-thread-only state (synchronized with reset() via resetGeneration).
    private var observedResetGeneration: UInt64 = 0
    private var pending = 0
    private var sequence: UInt64 = 0

    public var currentDiscontinuitySequence: UInt64 {
        discontinuitySequence.load(ordering: .acquiring)
    }

    public init(capacity: Int = 384_000) {
        analysisRing = AudioRingBuffer(capacity: capacity)
        left.initialize(repeating: 0, count: StereoWaveformFrame.sampleCount)
        right.initialize(repeating: 0, count: StereoWaveformFrame.sampleCount)
        analysisScratch.initialize(repeating: 0, count: 8192)
    }

    deinit {
        left.deinitialize(count: StereoWaveformFrame.sampleCount)
        right.deinitialize(count: StereoWaveformFrame.sampleCount)
        analysisScratch.deinitialize(count: 8192)
        left.deallocate()
        right.deallocate()
        analysisScratch.deallocate()
    }

    public func reset(reason: AudioDiscontinuityReason) {
        reset()
    }

    public func reset() {
        analysisRing.reset()
        resetGeneration.wrappingAdd(1, ordering: .releasing)
        let nextDiscontinuity = discontinuitySequence.wrappingAdd(1, ordering: .acquiringAndReleasing).newValue
        waveforms.clear(minDiscontinuity: nextDiscontinuity)
    }

    public func writeStereo(
        left inputLeft: UnsafePointer<Float>,
        right inputRight: UnsafePointer<Float>?,
        frameCount: Int,
        sampleRate: Double,
        hostTime: UInt64
    ) {
        guard frameCount > 0 else { return }

        let currentResetGeneration = resetGeneration.load(ordering: .acquiring)
        if currentResetGeneration != observedResetGeneration {
            observedResetGeneration = currentResetGeneration
            pending = 0
        }

        var offset = 0
        while offset < frameCount {
            let count = min(frameCount - offset, 8192)
            for i in 0..<count {
                let index = offset + i
                let l = inputLeft[index].isFinite ? inputLeft[index] : 0
                let r = inputRight.map { $0[index].isFinite ? $0[index] : 0 } ?? l
                analysisScratch[i] = (l + r) * 0.5
            }
            analysisRing.writeMono(analysisScratch, count: count, sampleRate: sampleRate, hostTime: hostTime)
            offset += count
        }

        for index in 0..<frameCount {
            let l = inputLeft[index].isFinite ? inputLeft[index] : 0
            let r = inputRight.map { $0[index].isFinite ? $0[index] : 0 } ?? l
            left[pending] = l
            right[pending] = r
            pending += 1
            if pending == StereoWaveformFrame.sampleCount {
                sequence &+= 1
                waveforms.publish(
                    left: left,
                    right: right,
                    sampleRate: sampleRate,
                    hostTime: hostTime,
                    sequence: sequence,
                    discontinuitySequence: discontinuitySequence.load(ordering: .acquiring)
                )
                pending = 0
            }
        }
    }
}
