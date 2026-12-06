import Foundation
public struct RenderUniforms: Sendable, Equatable {
    public var frame: UInt64 = 0
    public var viewportWidth: UInt32 = 0
    public var viewportHeight: UInt32 = 0
    public var waveID: UInt32 = 1
    public var feedbackID: UInt32 = 15
    public var displayID: UInt32 = 1
    public var tableID: UInt32 = 3
    public var paletteID: UInt32 = 1
    public var intensity: Float = 0
    public var warp: Float = 0
    public var rotation: Float = 0
    public var diffusion: Float = 0
    public var decay: Float = 0
    public var symmetry: Float = 0
    public var rms: Float = 0
    public var peak: Float = 0
    public var bass: Float = 0
    public var mid: Float = 0
    public var treble: Float = 0
    public var flux: Float = 0
    public var transient: Float = 0
    public var waveformSequence: UInt64 = 0
}
