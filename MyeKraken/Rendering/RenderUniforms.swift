import Foundation
import ShaderTypes

public typealias RenderUniforms = ShaderRenderUniforms

extension RenderUniforms {
    public init(
        configuration: RenderConfiguration,
        frame: UInt64,
        viewportWidth: UInt32,
        viewportHeight: UInt32,
        features: AudioFeatureFrame,
        waveformSequence: UInt64,
        simTime: Float? = nil
    ) {
        let parameters = configuration.parameters
        let mapping = configuration.audioMapping
        let influence = Self.bounded(parameters.audioInfluence)
        let speedMultiplier = parameters.speedMultiplier
        let resolvedSimTime = simTime ?? (Float(frame) * speedMultiplier)
        var flags: UInt32 = 0
        if configuration.overwriteSeeding {
            flags |= UInt32(SHADER_FLAG_OVERWRITE_SEED)
        }
        if configuration.retroGrid {
            flags |= UInt32(SHADER_FLAG_RETRO_GRID)
        }
        self.init(
            frame: frame,
            waveformSequence: waveformSequence,
            viewportWidth: viewportWidth,
            viewportHeight: viewportHeight,
            waveID: configuration.waveEffect.shaderID,
            feedbackID: configuration.feedbackEffect.shaderID,
            translationID: configuration.translationMap.shaderID,
            displayID: configuration.displayTransform.shaderID,
            tableID: configuration.colorTable.shaderID,
            paletteID: configuration.palette.shaderID,
            paletteModulation: configuration.paletteModulation ? 1 : 0,
            renderFlags: flags,
            intensity: parameters.intensity,
            warp: parameters.warp,
            rotation: parameters.rotation,
            diffusion: parameters.diffusion,
            decay: parameters.decay,
            symmetry: parameters.symmetry,
            rms: Self.bounded(features.rms * mapping.rms * influence),
            peak: Self.bounded(features.peak * mapping.peak * influence),
            bass: Self.bounded(features.bass * mapping.bass * influence),
            mid: Self.bounded(features.mid * mapping.mid * influence),
            treble: Self.bounded(features.treble * mapping.treble * influence),
            flux: Self.bounded(features.flux * mapping.flux * influence),
            transient: Self.bounded(features.transient * mapping.transient * influence),
            centerX: Self.bounded(parameters.centerX),
            centerY: Self.bounded(parameters.centerY),
            audioInfluence: influence,
            speed: speedMultiplier,
            simTime: resolvedSimTime.isFinite ? resolvedSimTime : 0
        )
    }

    private static func bounded(_ value: Float) -> Float {
        value.isFinite ? min(1, max(0, value)) : 0
    }
}
