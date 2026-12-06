import Foundation
import Synchronization

public struct StereoWaveformFrame: Sendable, Equatable {
    public static let sampleCount = 320
    public var left0: SIMD16<Float>; public var left1: SIMD16<Float>; public var left2: SIMD16<Float>; public var left3: SIMD16<Float>; public var left4: SIMD16<Float>; public var left5: SIMD16<Float>; public var left6: SIMD16<Float>; public var left7: SIMD16<Float>; public var left8: SIMD16<Float>; public var left9: SIMD16<Float>; public var left10: SIMD16<Float>; public var left11: SIMD16<Float>; public var left12: SIMD16<Float>; public var left13: SIMD16<Float>; public var left14: SIMD16<Float>; public var left15: SIMD16<Float>; public var left16: SIMD16<Float>; public var left17: SIMD16<Float>; public var left18: SIMD16<Float>; public var left19: SIMD16<Float>
    public var right0: SIMD16<Float>; public var right1: SIMD16<Float>; public var right2: SIMD16<Float>; public var right3: SIMD16<Float>; public var right4: SIMD16<Float>; public var right5: SIMD16<Float>; public var right6: SIMD16<Float>; public var right7: SIMD16<Float>; public var right8: SIMD16<Float>; public var right9: SIMD16<Float>; public var right10: SIMD16<Float>; public var right11: SIMD16<Float>; public var right12: SIMD16<Float>; public var right13: SIMD16<Float>; public var right14: SIMD16<Float>; public var right15: SIMD16<Float>; public var right16: SIMD16<Float>; public var right17: SIMD16<Float>; public var right18: SIMD16<Float>; public var right19: SIMD16<Float>
    public var sampleRate: Double; public var hostTime: UInt64; public var sequence: UInt64; public var discontinuitySequence: UInt64

    public init(sampleRate: Double = 0, hostTime: UInt64 = 0, sequence: UInt64 = 0, discontinuitySequence: UInt64 = 0) {
        let z = SIMD16<Float>.zero
        left0=z; left1=z; left2=z; left3=z; left4=z; left5=z; left6=z; left7=z; left8=z; left9=z; left10=z; left11=z; left12=z; left13=z; left14=z; left15=z; left16=z; left17=z; left18=z; left19=z
        right0=z; right1=z; right2=z; right3=z; right4=z; right5=z; right6=z; right7=z; right8=z; right9=z; right10=z; right11=z; right12=z; right13=z; right14=z; right15=z; right16=z; right17=z; right18=z; right19=z
        self.sampleRate=sampleRate; self.hostTime=hostTime; self.sequence=sequence; self.discontinuitySequence=discontinuitySequence
    }
    public static let zero = StereoWaveformFrame()
}

public final class StereoWaveformSnapshotStore: @unchecked Sendable {
    private let words = UnsafeMutablePointer<Atomic<UInt64>>.allocate(capacity: 1290)
    private let published = Atomic<Int>(0)
    private let stride = 645
    public init() { for i in 0..<1290 { (words + i).initialize(to: Atomic<UInt64>(0)) }; (words + 0).pointee.store(2, ordering: .releasing) }
    deinit { for i in 0..<1290 { (words + i).deinitialize(count: 1) }; words.deallocate() }
    fileprivate func publish(left: UnsafePointer<Float>, right: UnsafePointer<Float>, sampleRate: Double, hostTime: UInt64, sequence: UInt64, discontinuitySequence: UInt64) {
        let slot = published.load(ordering: .acquiring) ^ 1
        let base = slot * stride
        let prior = (words + base).pointee.load(ordering: .acquiring)
        let nextEven: UInt64 = (prior & ~UInt64(1)) &+ 2
        (words + base).pointee.store(nextEven &- 1, ordering: .releasing)
        for i in 0..<320 { (words + base + 1 + i).pointee.store(UInt64(left[i].bitPattern), ordering: .relaxed); (words + base + 321 + i).pointee.store(UInt64(right[i].bitPattern), ordering: .relaxed) }
        (words + base + 641).pointee.store(sampleRate.bitPattern, ordering: .relaxed); (words + base + 642).pointee.store(hostTime, ordering: .relaxed); (words + base + 643).pointee.store(sequence, ordering: .relaxed); (words + base + 644).pointee.store(discontinuitySequence, ordering: .relaxed)
        (words + base).pointee.store(nextEven, ordering: .releasing)
        published.store(slot, ordering: .releasing)
    }
    public func copy() -> StereoWaveformFrame {
        var result = StereoWaveformFrame()
        while true {
            let slot = published.load(ordering: .acquiring); let base = slot * stride
            let before = (words + base).pointee.load(ordering: .acquiring)
            guard before & 1 == 0 else { continue }
            withUnsafeMutablePointer(to: &result.left0) { lp in
                let dst = UnsafeMutableRawPointer(lp).assumingMemoryBound(to: SIMD16<Float>.self)
                for i in 0..<20 { var v = SIMD16<Float>.zero; for j in 0..<16 { let wordIndex = base + 1 + i * 16 + j; let bits = (words + wordIndex).pointee.load(ordering: .relaxed); v[j] = Float(bitPattern: UInt32(truncatingIfNeeded: bits)) }; dst[i] = v }
            }
            withUnsafeMutablePointer(to: &result.right0) { rp in
                let dst = UnsafeMutableRawPointer(rp).assumingMemoryBound(to: SIMD16<Float>.self)
                for i in 0..<20 { var v = SIMD16<Float>.zero; for j in 0..<16 { let wordIndex = base + 321 + i * 16 + j; let bits = (words + wordIndex).pointee.load(ordering: .relaxed); v[j] = Float(bitPattern: UInt32(truncatingIfNeeded: bits)) }; dst[i] = v }
            }
            result.sampleRate = Double(bitPattern: (words + base + 641).pointee.load(ordering: .relaxed))
            result.hostTime = (words + base + 642).pointee.load(ordering: .relaxed)
            result.sequence = (words + base + 643).pointee.load(ordering: .relaxed)
            result.discontinuitySequence = (words + base + 644).pointee.load(ordering: .relaxed)
            let after = (words + base).pointee.load(ordering: .acquiring)
            if before == after && slot == published.load(ordering: .acquiring) { return result }
        }
    }

}
public final class RealtimeAudioHub: RealtimeSampleSink, AudioDiscontinuitySink, @unchecked Sendable {
    public func reset(reason: AudioDiscontinuityReason) { reset() }
    public let analysisRing: AudioRingBuffer
    public let waveforms = StereoWaveformSnapshotStore()
    private let left = UnsafeMutablePointer<Float>.allocate(capacity: 320)
    private let right = UnsafeMutablePointer<Float>.allocate(capacity: 320)
    private let analysisScratch = UnsafeMutablePointer<Float>.allocate(capacity: 8192)
    private let discontinuitySequence = Atomic<UInt64>(0)
    private var pending = 0
    private var sequence: UInt64 = 0
    public var currentDiscontinuitySequence: UInt64 { discontinuitySequence.load(ordering: .acquiring) }
    public init(capacity: Int = 384_000) {
        analysisRing = AudioRingBuffer(capacity: capacity); left.initialize(repeating: 0, count: 320); right.initialize(repeating: 0, count: 320); analysisScratch.initialize(repeating: 0, count: 8192)
    }
    deinit { left.deinitialize(count: 320); right.deinitialize(count: 320); analysisScratch.deinitialize(count: 8192); left.deallocate(); right.deallocate(); analysisScratch.deallocate() }
    public func reset() { analysisRing.reset(); pending = 0; discontinuitySequence.wrappingAdd(1, ordering: .releasing) }
    public func writeStereo(left inputLeft: UnsafePointer<Float>, right inputRight: UnsafePointer<Float>?, frameCount: Int, sampleRate: Double, hostTime: UInt64) {
        guard frameCount > 0 else { return }
        var offset = 0
        while offset < frameCount {
            let count = min(frameCount - offset, 8192)
            for i in 0..<count { let index = offset + i; let l=inputLeft[index].isFinite ? inputLeft[index] : 0; let r=inputRight.map { $0[index].isFinite ? $0[index] : 0 } ?? l; analysisScratch[i]=(l+r)*0.5 }
            analysisRing.writeMono(analysisScratch, count: count, sampleRate: sampleRate, hostTime: hostTime); offset += count
        }
        for offset in 0..<frameCount {
            let l = inputLeft[offset].isFinite ? inputLeft[offset] : 0
            let r = inputRight.map { $0[offset].isFinite ? $0[offset] : 0 } ?? l
            left[pending] = l; right[pending] = r; pending += 1
            if pending == 320 {
                sequence &+= 1
                waveforms.publish(left: left, right: right, sampleRate: sampleRate, hostTime: hostTime, sequence: sequence, discontinuitySequence: discontinuitySequence.load(ordering: .acquiring))
                pending = 0
            }
        }
}
}
