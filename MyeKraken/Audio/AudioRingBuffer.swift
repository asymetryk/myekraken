import Foundation
import Synchronization

/// Fixed-storage single-producer/single-consumer PCM ring buffer.
///
/// Ownership contract:
/// - `writeCounter` is written only by the producer (`writeMono`).
/// - `readCounter` is written only by the consumer (`read`).
/// - Overflow drops newest samples so the producer never races `readCounter` or overwrites unread storage.
/// - Resets and sample-rate discontinuities advance a monotonic `discardFloor` index that the consumer
///   adopts on its next read, keeping `availableCount` accurate immediately without violating SPSC ownership.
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
    private let discardFloor = Atomic<Int>(0)
    private let droppedCounter = Atomic<UInt64>(0)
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
        let floor = discardFloor.load(ordering: .acquiring)
        let startRead = effectiveRead(read: read, write: write, floor: floor)
        return max(0, write &- startRead)
    }

    public var droppedSamples: UInt64 {
        droppedCounter.load(ordering: .acquiring)
    }

    public var metadata: Metadata {
        let bits = sampleRateBits.load(ordering: .acquiring)
        return Metadata(
            sampleRate: Double(bitPattern: bits),
            hostTime: hostTimeCounter.load(ordering: .acquiring)
        )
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

    /// Producer-only entry point. Real-time safe (no locks, no allocations).
    public func writeMono(_ samples: UnsafePointer<Float>, count: Int, sampleRate: Double, hostTime: UInt64) {
        let write = writeCounter.load(ordering: .relaxed)
        let newRateBits = sampleRate.bitPattern
        let oldRateBits = sampleRateBits.load(ordering: .acquiring)
        if oldRateBits != 0 && oldRateBits != newRateBits {
            advanceDiscardFloor(to: write)
            discontinuityCounter.wrappingAdd(1, ordering: .releasing)
        }

        guard count > 0 else {
            publishMetadata(sampleRate: sampleRate, hostTime: hostTime)
            return
        }

        let read = readCounter.load(ordering: .acquiring)
        let unread = max(0, write &- read)
        let freeSpace = max(0, capacity - unread)
        let writable = min(count, freeSpace)
        let dropped = count - writable

        if dropped > 0 {
            droppedCounter.wrappingAdd(UInt64(dropped), ordering: .relaxed)
            discontinuityCounter.wrappingAdd(1, ordering: .releasing)
        }

        var destination = write
        var source = samples
        var remaining = writable
        while remaining > 0 {
            let index = slotIndex(for: destination)
            let chunk = min(remaining, capacity - index)
            storage.advanced(by: index).update(from: source, count: chunk)
            destination &+= chunk
            source = source.advanced(by: chunk)
            remaining -= chunk
        }

        writeCounter.store(write &+ writable, ordering: .releasing)
        publishMetadata(sampleRate: sampleRate, hostTime: hostTime)
    }

    /// Consumer-only entry point. Copies available samples into caller-owned storage.
    @discardableResult
    public func read(into destination: UnsafeMutablePointer<Float>, maxCount: Int) -> Int {
        guard maxCount > 0 else { return 0 }
        let read = readCounter.load(ordering: .relaxed)
        let write = writeCounter.load(ordering: .acquiring)
        let floor = discardFloor.load(ordering: .acquiring)
        let startRead = effectiveRead(read: read, write: write, floor: floor)
        let available = max(0, write &- startRead)
        let count = min(maxCount, available)

        guard count > 0 else {
            if startRead != read {
                readCounter.store(startRead, ordering: .releasing)
            }
            return 0
        }

        var sourceCursor = startRead
        var target = destination
        var remaining = count
        while remaining > 0 {
            let index = slotIndex(for: sourceCursor)
            let chunk = min(remaining, capacity - index)
            target.update(from: storage.advanced(by: index), count: chunk)
            target = target.advanced(by: chunk)
            sourceCursor &+= chunk
            remaining -= chunk
        }

        readCounter.store(startRead &+ count, ordering: .releasing)
        return count
    }

    /// Convenience consumer API. Real-time consumers should use `read(into:maxCount:)`.
    public func read(maxCount: Int) -> [Float] {
        guard maxCount > 0 else { return [] }
        var result = [Float](repeating: 0, count: maxCount)
        let count = result.withUnsafeMutableBufferPointer {
            read(into: $0.baseAddress!, maxCount: maxCount)
        }
        if count < result.count {
            result.removeLast(result.count - count)
        }
        return result
    }

    /// Marks all currently buffered samples as discarded without racing the consumer's `readCounter`.
    public func reset() {
        let write = writeCounter.load(ordering: .acquiring)
        advanceDiscardFloor(to: write)
        discontinuityCounter.wrappingAdd(1, ordering: .releasing)
        publishMetadata(sampleRate: 0, hostTime: 0)
    }

    private func advanceDiscardFloor(to target: Int) {
        var current = discardFloor.load(ordering: .acquiring)
        while (target &- current) > 0 {
            let (exchanged, original) = discardFloor.compareExchange(
                expected: current,
                desired: target,
                ordering: .acquiringAndReleasing
            )
            if exchanged {
                return
            }
            current = original
        }
    }

    private func effectiveRead(read: Int, write: Int, floor: Int) -> Int {
        guard (floor &- read) > 0 else { return read }
        return (write &- floor) >= 0 ? floor : write
    }

    private func slotIndex(for counter: Int) -> Int {
        Int(UInt(bitPattern: counter) % UInt(capacity))
    }

    private func publishMetadata(sampleRate: Double, hostTime: UInt64) {
        sampleRateBits.store(sampleRate.bitPattern, ordering: .releasing)
        hostTimeCounter.store(hostTime, ordering: .releasing)
    }
}
