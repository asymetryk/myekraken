import Foundation
import Synchronization

/// Fixed-storage single-producer/single-consumer PCM ring buffer.
///
public final class AudioRingBuffer: AudioAnalyzerSampleSource, @unchecked Sendable {
    public struct Metadata: Sendable, Equatable {
        public let sampleRate: Double
        public let hostTime: UInt64

        public init(sampleRate: Double = 0, hostTime: UInt64 = 0) {
            self.sampleRate = sampleRate
            self.hostTime = hostTime
        }
    }

    public let capacity: Int
    private let storage: UnsafeMutablePointer<Float>
    private let readCounter = Atomic<Int>(0)
    private let writeCounter = Atomic<Int>(0)
    private let droppedCounter = Atomic<UInt64>(0)
    // Double has no AtomicRepresentable conformance. Keep its bit pattern atomic.
    private let sampleRateBits = Atomic<UInt64>(0)
    private let hostTimeCounter = Atomic<UInt64>(0)
    private let discontinuityCounter = Atomic<UInt64>(0)
    public init(capacity: Int) {
        precondition(capacity > 0, "AudioRingBuffer capacity must be positive")
        self.capacity = capacity
        self.storage = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
    }

    /// Number of samples available to the consumer at this instant.
    public var availableCount: Int {
        let write = writeCounter.load(ordering: .acquiring)
        let read = readCounter.load(ordering: .acquiring)
        return max(0, write &- read)
    }

    public var droppedSamples: UInt64 {
        droppedCounter.load(ordering: .acquiring)
    }

    public var metadata: Metadata {
        let bits = sampleRateBits.load(ordering: .acquiring)
        return Metadata(sampleRate: Double(bitPattern: bits),
                        hostTime: hostTimeCounter.load(ordering: .acquiring))
    }

    public var analyzerSampleRate: Double { metadata.sampleRate }
    public var analyzerHostTime: UInt64 { metadata.hostTime }
    public var analyzerDiscontinuitySequence: UInt64 { discontinuityCounter.load(ordering: .acquiring) }
    public var analyzerBacklog: Int { availableCount }
    public var analyzerDroppedSamples: UInt64 { droppedSamples }
    @discardableResult
    public func readSamples(into destination: UnsafeMutablePointer<Float>, maxCount: Int) -> Int {
        read(into: destination, maxCount: maxCount)
    }

    public func writeMono(_ samples: UnsafePointer<Float>, count: Int, sampleRate: Double, hostTime: UInt64) {
        let write = writeCounter.load(ordering: .relaxed)
        let newRateBits = sampleRate.bitPattern
        let oldRateBits = sampleRateBits.load(ordering: .acquiring)
        if oldRateBits != 0 && oldRateBits != newRateBits {
            readCounter.store(write, ordering: .releasing)
            discontinuityCounter.wrappingAdd(1, ordering: .relaxed)
        }
        guard count > 0 else { publishMetadata(sampleRate: sampleRate, hostTime: hostTime); return }
        let read = readCounter.load(ordering: .acquiring)
        let unread = max(0, write &- read)
        let overflow = max(0, count - capacity)
        let overwritten = max(0, unread + count - capacity)
        if overwritten > 0 {
            readCounter.store(write &+ count &- capacity, ordering: .releasing)
            droppedCounter.wrappingAdd(UInt64(overwritten), ordering: .relaxed)
            discontinuityCounter.wrappingAdd(1, ordering: .relaxed)
        }
        let sourceOffset = overflow
        let copied = count - sourceOffset
        var destination = write &+ sourceOffset
        var source = samples.advanced(by: sourceOffset)
        var remaining = copied
        while remaining > 0 {
            let index = destination % capacity
            let chunk = min(remaining, capacity - index)
            storage.advanced(by: index).update(from: source, count: chunk)
            destination &+= chunk
            source = source.advanced(by: chunk)
            remaining -= chunk
        }
        writeCounter.store(write &+ count, ordering: .releasing)
        publishMetadata(sampleRate: sampleRate, hostTime: hostTime)
    }

    /// Copies available samples into caller-owned storage. Returns copied count.
    @discardableResult
    public func read(into destination: UnsafeMutablePointer<Float>, maxCount: Int) -> Int {
        guard maxCount > 0 else { return 0 }
        let read = readCounter.load(ordering: .relaxed)
        let write = writeCounter.load(ordering: .acquiring)
        let count = min(maxCount, max(0, write &- read))
        guard count > 0 else { return 0 }

        var sourceIndex = read % capacity
        var target = destination
        var remaining = count
        while remaining > 0 {
            let chunk = min(remaining, capacity - sourceIndex)
            target.update(from: storage.advanced(by: sourceIndex), count: chunk)
            target = target.advanced(by: chunk)
            sourceIndex = (sourceIndex + chunk) % capacity
            remaining -= chunk
        }
        readCounter.store(read &+ count, ordering: .releasing)
        return count
    }

    /// Convenience consumer API. Real-time consumers should use `read(into:maxCount:)`.
    public func read(maxCount: Int) -> [Float] {
        guard maxCount > 0 else { return [] }
        var result = [Float](repeating: 0, count: maxCount)
        let count = result.withUnsafeMutableBufferPointer {
            read(into: $0.baseAddress!, maxCount: maxCount)
        }
        if count < result.count { result.removeLast(result.count - count) }
        return result
    }

    public func reset() {
        let write = writeCounter.load(ordering: .acquiring)
        readCounter.store(write, ordering: .releasing)
        discontinuityCounter.wrappingAdd(1, ordering: .releasing)
        publishMetadata(sampleRate: 0, hostTime: 0)
    }
    private func publishMetadata(sampleRate: Double, hostTime: UInt64) {
        sampleRateBits.store(sampleRate.bitPattern, ordering: .releasing)
        hostTimeCounter.store(hostTime, ordering: .releasing)
    }
}
