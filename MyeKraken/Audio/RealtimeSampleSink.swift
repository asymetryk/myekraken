import Foundation

/// Destination for normalized non-interleaved PCM samples produced by an audio callback.
///
/// Implementations must keep this method real-time safe: callers may invoke it from
/// an audio render thread and expect no allocation, locking, logging, or UI work.
public protocol RealtimeSampleSink: AnyObject, Sendable {
    func writeStereo(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>?,
        frameCount: Int,
        sampleRate: Double,
        hostTime: UInt64
    )
}
public protocol AudioDiscontinuitySink: AnyObject {
    func reset(reason: AudioDiscontinuityReason)
}
