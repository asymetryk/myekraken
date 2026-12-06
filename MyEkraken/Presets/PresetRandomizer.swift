import Foundation

public struct SplitMix64: Sendable {
    private var state: UInt64
    public init(seed: UInt64) { state = seed }
    public mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    public mutating func unit() -> Float { Float(next() >> 40) / Float(1 << 24) }
    public mutating func index(_ count: Int) -> Int { count == 0 ? 0 : Int(next() % UInt64(count)) }
}

public enum PresetRandomizer {
    /// Stable mutation: same input and seed produce identical Codable values.
    public static func mutate(_ preset: VisualPreset, seed: UInt64) -> VisualPreset {
        var rng = SplitMix64(seed: seed)
        var result = preset
        let effectFields: [PresetField] = [.waveEffect, .feedbackEffect, .displayTransform, .colorTable, .palette]
        let numericFields: [PresetField] = [.intensity, .warp, .rotation, .diffusion, .decay, .symmetry]
        let unlockedEffects = effectFields.filter { !preset.lockedFields.contains($0) }
        let unlockedNumbers = numericFields.filter { !preset.lockedFields.contains($0) }
        if let field = unlockedEffects.randomElement(using: &rng) { mutateEffect(&result, field: field, rng: &rng) }
        var numberPool = unlockedNumbers
        for _ in 0..<min(2, numberPool.count) {
            let field = numberPool.remove(at: rng.index(numberPool.count))
            mutateNumber(&result, field: field, random: rng.unit())
        }
        return result
    }

    private static func mutateEffect(_ p: inout VisualPreset, field: PresetField, rng: inout SplitMix64) {
        switch field {
        case .waveEffect: p.waveEffect = WaveEffect.allCases[rng.index(WaveEffect.allCases.count)]
        case .feedbackEffect: p.feedbackEffect = FeedbackEffect.allCases[rng.index(FeedbackEffect.allCases.count)]
        case .displayTransform: p.displayTransform = DisplayTransform.allCases[rng.index(DisplayTransform.allCases.count)]
        case .colorTable: p.colorTable = ColorTable.allCases[rng.index(ColorTable.allCases.count)]
        case .palette: p.palette = Palette.allCases[rng.index(Palette.allCases.count)]
        default: break
        }
    }

    private static func mutateNumber(_ p: inout VisualPreset, field: PresetField, random: Float) {
        let value = 0.1 + random * 0.8
        switch field {
        case .intensity: p.parameters.intensity=value
        case .warp: p.parameters.warp=value
        case .rotation: p.parameters.rotation=value
        case .diffusion: p.parameters.diffusion=value
        case .decay: p.parameters.decay=value
        case .symmetry: p.parameters.symmetry=value
        default: break
        }
    }
}

private extension Array {
    func randomElement(using rng: inout SplitMix64) -> Element? { isEmpty ? nil : self[rng.index(count)] }
}
