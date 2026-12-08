import Foundation

public struct SplitMix64: Sendable {
    private var state: UInt64

    public init(seed: UInt64) {
        state = seed
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    public mutating func unit() -> Float {
        Float(next() >> 40) / Float(1 << 24)
    }

    public mutating func index(_ count: Int) -> Int {
        count == 0 ? 0 : Int(next() % UInt64(count))
    }
}

public enum PresetRandomizer {
    /// Stable mutation: same input and seed produce identical Codable values.
    public static func mutate(_ preset: VisualPreset, seed: UInt64) -> VisualPreset {
        var rng = SplitMix64(seed: seed)
        var result = preset

        let effectFields: [PresetField] = [
            .waveEffect,
            .feedbackEffect,
            .translationMap,
            .displayTransform,
            .colorTable,
            .palette,
            .paletteModulation
        ]
        let numericFields: [PresetField] = [
            .intensity,
            .warp,
            .rotation,
            .diffusion,
            .decay,
            .symmetry
        ]

        let unlockedEffects = effectFields.filter { !preset.lockedFields.contains($0) }
        let unlockedNumbers = numericFields.filter { !preset.lockedFields.contains($0) }

        var effectPool = unlockedEffects
        let effectMutations = min(2, effectPool.count)
        for _ in 0..<effectMutations {
            let field = effectPool.remove(at: rng.index(effectPool.count))
            mutateEffect(&result, field: field, rng: &rng)
        }

        var numberPool = unlockedNumbers
        let numberMutations = min(2, numberPool.count)
        for _ in 0..<numberMutations {
            let field = numberPool.remove(at: rng.index(numberPool.count))
            mutateNumber(&result, field: field, random: rng.unit())
        }

        return result
    }

    private static func mutateEffect(_ preset: inout VisualPreset, field: PresetField, rng: inout SplitMix64) {
        switch field {
        case .waveEffect:
            preset.waveEffect = WaveEffect.allCases[rng.index(WaveEffect.allCases.count)]
        case .feedbackEffect:
            preset.feedbackEffect = FeedbackEffect.allCases[rng.index(FeedbackEffect.allCases.count)]
        case .translationMap:
            preset.translationMap = TranslationMap.allCases[rng.index(TranslationMap.allCases.count)]
        case .displayTransform:
            preset.displayTransform = DisplayTransform.allCases[rng.index(DisplayTransform.allCases.count)]
        case .colorTable:
            preset.colorTable = ColorTable.allCases[rng.index(ColorTable.allCases.count)]
        case .palette:
            preset.palette = Palette.allCases[rng.index(Palette.allCases.count)]
        case .paletteModulation:
            preset.paletteModulation = rng.unit() > 0.65
        default:
            break
        }
    }

    private static func mutateNumber(_ preset: inout VisualPreset, field: PresetField, random: Float) {
        switch field {
        case .intensity:
            preset.parameters.intensity = 0.45 + random * 0.50
        case .warp:
            preset.parameters.warp = 0.15 + random * 0.70
        case .rotation:
            preset.parameters.rotation = random
        case .diffusion:
            preset.parameters.diffusion = 0.10 + random * 0.65
        case .decay:
            preset.parameters.decay = 0.65 + random * 0.30
        case .symmetry:
            preset.parameters.symmetry = random * 0.75
        default:
            break
        }
    }
}
