import Foundation

public struct AutomaticSelectionController: Sendable {
    public var nextExpiry: UInt64 = 0
    public var previousTransient: Float = 0
    public var silenceFrames: Int = 0
    public var lastBeat: UInt64 = 0

    public init() {}

    public mutating func update(
        frame: UInt64,
        features: AudioFeatureFrame,
        locked: Bool,
        seed: inout UInt64
    ) -> Bool {
        let beat = previousTransient < 0.65 && features.transient >= 0.65 && frame >= lastBeat + 16
        if beat {
            lastBeat = frame
            nextExpiry = min(nextExpiry == 0 ? frame + 900 : nextExpiry, frame + 15)
        }

        silenceFrames = features.rms < 0.01 ? silenceFrames + 1 : 0
        if silenceFrames >= 180 {
            nextExpiry = min(nextExpiry == 0 ? frame + 900 : nextExpiry, frame + 15)
        }

        previousTransient = features.transient
        if nextExpiry == 0 {
            nextExpiry = frame + 200
        }

        guard !locked, frame >= nextExpiry else { return false }

        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        nextExpiry = frame + 200 + (seed % 750)
        silenceFrames = 0
        return true
    }
}
