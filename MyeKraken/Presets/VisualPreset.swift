import Foundation

public enum PresetValidationError: Error, LocalizedError, Equatable {
    case invalidJSON
    case unsupportedSchema(Int)
    case invalidField(String)

    public var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "Preset data is invalid or unreadable."
        case let .unsupportedSchema(version):
            return "Preset schema version \(version) is newer than this app supports."
        case let .invalidField(field):
            return "Preset field '\(field)' is invalid."
        }
    }
}

public enum WaveEffect: String, Codable, CaseIterable, Sendable {
    case waveform
    case dots
    case spikes
    case lissajous
    case scanSweep
    case lightning
    case fireFlies
    case zippy
    case spiral
    case pyro
    case warp
    case filledRibbon

    public var shaderID: UInt32 {
        UInt32(Self.allCases.firstIndex(of: self)! + 1)
    }

    public var label: String {
        switch self {
        case .waveform: return "Waveform"
        case .dots: return "Dots"
        case .spikes: return "Spikes"
        case .lissajous: return "Lissajous"
        case .scanSweep: return "Scan Sweep"
        case .lightning: return "Lightning"
        case .fireFlies: return "FireFlies"
        case .zippy: return "Zippy"
        case .spiral: return "Spiral"
        case .pyro: return "Pyro"
        case .warp: return "Warp"
        case .filledRibbon: return "Filled Ribbon"
        }
    }
}

public enum FeedbackEffect: String, Codable, CaseIterable, Sendable {
    case flameUp
    case flameSide
    case water
    case skyline
    case weird
    case rippleShear
    case fade
    case solarFlame
    case oilShimmer
    case chromeCell

    public var shaderID: UInt32 {
        UInt32(Self.allCases.firstIndex(of: self)! + 1)
    }

    public var label: String {
        switch self {
        case .flameUp: return "Flame Up"
        case .flameSide: return "Flame Side"
        case .water: return "Water"
        case .skyline: return "Skyline"
        case .weird: return "Weird"
        case .rippleShear: return "Ripple Shear"
        case .fade: return "Fade"
        case .solarFlame: return "Solar Flame"
        case .oilShimmer: return "Oil Shimmer"
        case .chromeCell: return "Chrome Cellular"
        }
    }
}

public enum TranslationMap: String, Codable, CaseIterable, Sendable {
    case none
    case swirl
    case zoomOut
    case zoomIn
    case orbit
    case tunnel
    case ripple

    public var shaderID: UInt32 {
        UInt32(Self.allCases.firstIndex(of: self)!)
    }

    public var label: String {
        switch self {
        case .none: return "None"
        case .swirl: return "Swirl"
        case .zoomOut: return "Zoom Out"
        case .zoomIn: return "Zoom In"
        case .orbit: return "Orbit"
        case .tunnel: return "Tunnel"
        case .ripple: return "Ripple"
        }
    }
}

public enum DisplayTransform: String, Codable, CaseIterable, Sendable {
    case upwards
    case downwards
    case horizontalSplitOut
    case horizontalSplitIn
    case kaleidoscope
    case rotate90Mirror
    case rotate90MirrorReversed
    case kaleidoscope90
    case verticalSplitOut

    public var shaderID: UInt32 {
        UInt32(Self.allCases.firstIndex(of: self)! + 1)
    }

    public var label: String {
        switch self {
        case .upwards: return "Upwards"
        case .downwards: return "Downwards"
        case .horizontalSplitOut: return "Horizontal Split Out"
        case .horizontalSplitIn: return "Horizontal Split In"
        case .kaleidoscope: return "Kaleidoscope"
        case .rotate90Mirror: return "90° Mirror"
        case .rotate90MirrorReversed: return "90° Mirror Reversed"
        case .kaleidoscope90: return "90° Kaleidoscope"
        case .verticalSplitOut: return "Vertical Split Out"
        }
    }
}

public enum ColorTable: String, Codable, CaseIterable, Sendable {
    case identity
    case inverse
    case centerPeak
    case centerValley
    case threshold
    case harmonicPulse

    public var shaderID: UInt32 {
        UInt32(Self.allCases.firstIndex(of: self)! + 1)
    }

    public var label: String {
        switch self {
        case .identity: return "Identity"
        case .inverse: return "Inverse"
        case .centerPeak: return "Center Peak"
        case .centerValley: return "Center Valley"
        case .threshold: return "Threshold"
        case .harmonicPulse: return "Harmonic Pulse"
        }
    }
}

public enum Palette: String, Codable, CaseIterable, Sendable {
    case fire
    case ice
    case electric
    case psychedelic
    case ember
    case ocean
    case neon
    case monochrome
    case blueFire
    case solar
    case metallic
    case oilSlick

    public var shaderID: UInt32 {
        UInt32(Self.allCases.firstIndex(of: self)! + 1)
    }

    public var label: String {
        switch self {
        case .fire: return "Fire"
        case .ice: return "Ice"
        case .electric: return "Electric"
        case .psychedelic: return "Psychedelic"
        case .ember: return "Ember"
        case .ocean: return "Ocean"
        case .neon: return "Neon"
        case .monochrome: return "Monochrome"
        case .blueFire: return "Blue Fire"
        case .solar: return "Solar"
        case .metallic: return "Metallic Chrome"
        case .oilSlick: return "Oil Slick"
        }
    }
}

public struct RGBAStop: Codable, Equatable, Sendable {
    public var red: Float
    public var green: Float
    public var blue: Float
    public var alpha: Float

    public init(red: Float, green: Float, blue: Float, alpha: Float = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let black = RGBAStop(red: 0, green: 0, blue: 0, alpha: 1)
}

public enum PaletteLibrary {
    public static func stops(_ palette: Palette) -> [RGBAStop] {
        (0..<256).map { index in
            guard index > 0 else { return .black }
            let t = Float(index) / 255.0
            switch palette {
            case .fire:
                return gradient(t, stops: [
                    (0.0, RGBAStop(red: 0.0, green: 0.0, blue: 0.0)),
                    (0.28, RGBAStop(red: 0.72, green: 0.05, blue: 0.01)),
                    (0.62, RGBAStop(red: 1.0, green: 0.42, blue: 0.03)),
                    (0.86, RGBAStop(red: 1.0, green: 0.84, blue: 0.22)),
                    (1.0, RGBAStop(red: 1.0, green: 0.98, blue: 0.88))
                ])
            case .ice:
                return gradient(t, stops: [
                    (0.0, RGBAStop(red: 0.0, green: 0.0, blue: 0.0)),
                    (0.30, RGBAStop(red: 0.03, green: 0.14, blue: 0.48)),
                    (0.66, RGBAStop(red: 0.12, green: 0.66, blue: 0.96)),
                    (1.0, RGBAStop(red: 0.90, green: 0.98, blue: 1.0))
                ])
            case .electric:
                let hue = 0.60 + 0.24 * t
                let saturation = 0.96 - 0.35 * t * t * t
                let value = pow(t, 0.82)
                return RGBAStop(hue: hue, saturation: saturation, value: value)
            case .psychedelic:
                let hue = 0.92 * t
                let value = pow(t, 0.68)
                return RGBAStop(hue: hue, saturation: 0.92, value: value)
            case .ember:
                return gradient(t, stops: [
                    (0.0, RGBAStop(red: 0.0, green: 0.0, blue: 0.0)),
                    (0.34, RGBAStop(red: 0.44, green: 0.04, blue: 0.01)),
                    (0.70, RGBAStop(red: 0.92, green: 0.28, blue: 0.03)),
                    (1.0, RGBAStop(red: 1.0, green: 0.78, blue: 0.30))
                ])
            case .ocean:
                return gradient(t, stops: [
                    (0.0, RGBAStop(red: 0.0, green: 0.0, blue: 0.0)),
                    (0.32, RGBAStop(red: 0.01, green: 0.16, blue: 0.36)),
                    (0.68, RGBAStop(red: 0.04, green: 0.58, blue: 0.68)),
                    (1.0, RGBAStop(red: 0.62, green: 0.97, blue: 0.92))
                ])
            case .neon:
                return gradient(t, stops: [
                    (0.0, RGBAStop(red: 0.0, green: 0.0, blue: 0.0)),
                    (0.30, RGBAStop(red: 0.38, green: 0.03, blue: 0.62)),
                    (0.65, RGBAStop(red: 0.96, green: 0.14, blue: 0.74)),
                    (1.0, RGBAStop(red: 0.40, green: 0.98, blue: 1.0))
                ])
            case .monochrome:
                return RGBAStop(red: t, green: t, blue: t)
            case .blueFire:
                // Classic backlit blue fire: cobalt -> electric blue -> ice-white halo -> saturated cyan core.
                return gradient(t, stops: [
                    (0.0, RGBAStop(red: 0.0, green: 0.0, blue: 0.0)),
                    (0.24, RGBAStop(red: 0.01, green: 0.08, blue: 0.48)),
                    (0.54, RGBAStop(red: 0.06, green: 0.42, blue: 0.96)),
                    (0.76, RGBAStop(red: 0.56, green: 0.86, blue: 1.0)),
                    (0.88, RGBAStop(red: 0.96, green: 0.99, blue: 1.0)),
                    (1.0, RGBAStop(red: 0.14, green: 0.98, blue: 0.98))
                ])
            case .solar:
                // Classic solar flare: muted smoky maroon tail -> crimson -> scarlet -> orange -> golden yellow -> white-hot.
                return gradient(t, stops: [
                    (0.0, RGBAStop(red: 0.0, green: 0.0, blue: 0.0)),
                    (0.14, RGBAStop(red: 0.24, green: 0.12, blue: 0.11)),
                    (0.32, RGBAStop(red: 0.62, green: 0.06, blue: 0.02)),
                    (0.54, RGBAStop(red: 0.94, green: 0.22, blue: 0.02)),
                    (0.74, RGBAStop(red: 1.0, green: 0.62, blue: 0.06)),
                    (0.89, RGBAStop(red: 1.0, green: 0.92, blue: 0.34)),
                    (1.0, RGBAStop(red: 1.0, green: 0.99, blue: 0.88))
                ])
            case .metallic:
                // Sculpted chrome/silver bevel ramps punctuated by sharp iridescent accents (magenta, neon green, cyan, crimson).
                return gradient(t, stops: [
                    (0.0, RGBAStop(red: 0.0, green: 0.0, blue: 0.0)),
                    (0.07, RGBAStop(red: 0.14, green: 0.15, blue: 0.18)),
                    (0.18, RGBAStop(red: 0.62, green: 0.65, blue: 0.70)),
                    (0.24, RGBAStop(red: 0.96, green: 0.98, blue: 1.0)),
                    (0.29, RGBAStop(red: 0.22, green: 0.24, blue: 0.28)),
                    (0.36, RGBAStop(red: 0.94, green: 0.12, blue: 0.42)),
                    (0.42, RGBAStop(red: 0.98, green: 0.86, blue: 0.20)),
                    (0.48, RGBAStop(red: 0.14, green: 0.92, blue: 0.36)),
                    (0.55, RGBAStop(red: 0.20, green: 0.22, blue: 0.26)),
                    (0.68, RGBAStop(red: 0.76, green: 0.80, blue: 0.86)),
                    (0.76, RGBAStop(red: 0.98, green: 0.99, blue: 1.0)),
                    (0.82, RGBAStop(red: 0.08, green: 0.78, blue: 0.98)),
                    (0.89, RGBAStop(red: 0.96, green: 0.18, blue: 0.84)),
                    (0.95, RGBAStop(red: 0.84, green: 0.88, blue: 0.92)),
                    (1.0, RGBAStop(red: 1.0, green: 1.0, blue: 1.0))
                ])
            case .oilSlick:
                // Multi-cycle iridescent rainbow / oil-sheen stratification across 1...255 with pure black at 0.
                let rampIn = min(1.0, t / 0.06)
                let hue = 0.76 + 2.35 * t
                let sat: Float = 0.94 - 0.14 * max(0.0, (t - 0.85) / 0.15)
                let val: Float = rampIn * (0.68 + 0.32 * sin(t * 2.35 * 2.0 * Float.pi + 0.5) * 0.5 + 0.16 * t)
                return RGBAStop(hue: hue, saturation: sat, value: min(1.0, max(0.0, val)))
            }
        }
    }

    private static func gradient(_ t: Float, stops: [(Float, RGBAStop)]) -> RGBAStop {
        guard let first = stops.first, let last = stops.last else { return .black }
        if t <= first.0 { return first.1 }
        if t >= last.0 { return last.1 }
        for index in 0..<(stops.count - 1) {
            let (t0, c0) = stops[index]
            let (t1, c1) = stops[index + 1]
            if t >= t0 && t <= t1 {
                let u = (t - t0) / max(0.0001, t1 - t0)
                return RGBAStop(
                    red: c0.red + (c1.red - c0.red) * u,
                    green: c0.green + (c1.green - c0.green) * u,
                    blue: c0.blue + (c1.blue - c0.blue) * u,
                    alpha: 1
                )
            }
        }
        return last.1
    }
}

private extension RGBAStop {
    init(hue: Float, saturation: Float, value: Float) {
        let wrappedHue = hue - floor(hue)
        let h = wrappedHue * 6.0
        let c = value * saturation
        let x = c * (1.0 - abs(h.truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = value - c
        let rgb: (Float, Float, Float)
        switch Int(floor(h)) % 6 {
        case 0: rgb = (c, x, 0)
        case 1: rgb = (x, c, 0)
        case 2: rgb = (0, c, x)
        case 3: rgb = (0, x, c)
        case 4: rgb = (x, 0, c)
        default: rgb = (c, 0, x)
        }
        self.init(red: rgb.0 + m, green: rgb.1 + m, blue: rgb.2 + m, alpha: 1)
    }
}

public struct AudioMapping: Codable, Equatable, Sendable {
    public var rms: Float = 1
    public var peak: Float = 1
    public var bass: Float = 1
    public var mid: Float = 1
    public var treble: Float = 1
    public var flux: Float = 1
    public var transient: Float = 1

    public init() {}

    public func clamped() -> AudioMapping {
        var copy = self
        copy.rms = copy.rms.clamped
        copy.peak = copy.peak.clamped
        copy.bass = copy.bass.clamped
        copy.mid = copy.mid.clamped
        copy.treble = copy.treble.clamped
        copy.flux = copy.flux.clamped
        copy.transient = copy.transient.clamped
        return copy
    }
}

public struct VisualParameters: Codable, Equatable, Sendable {
    public var intensity: Float = 0.8
    public var warp: Float = 0.35
    public var rotation: Float = 0.5
    public var diffusion: Float = 0.25
    public var decay: Float = 0.85
    public var symmetry: Float = 0.0
    public var centerX: Float = 0.5
    public var centerY: Float = 0.5
    public var audioInfluence: Float = 1.0
    public var speed: Float = 0.5

    /// Maps normalized `speed` (`0...1`) to an animation rate multiplier (`0.10x...2.00x`).
    /// Gives fine precision in the classic DOS range (`0.10x...0.60x`) while reaching `1.0x` around `0.69`
    /// and `2.0x` at `1.0`.
    public var speedMultiplier: Float {
        Self.speedMultiplier(for: speed)
    }

    public static func speedMultiplier(for normalized: Float) -> Float {
        let s = Swift.min(1, Swift.max(0, normalized.isFinite ? normalized : 0.5))
        return 0.10 + 1.90 * s * s
    }

    public init(
        intensity: Float = 0.8,
        warp: Float = 0.35,
        rotation: Float = 0.5,
        diffusion: Float = 0.25,
        decay: Float = 0.85,
        symmetry: Float = 0.0,
        centerX: Float = 0.5,
        centerY: Float = 0.5,
        audioInfluence: Float = 1.0,
        speed: Float = 0.5
    ) {
        self.intensity = intensity
        self.warp = warp
        self.rotation = rotation
        self.diffusion = diffusion
        self.decay = decay
        self.symmetry = symmetry
        self.centerX = centerX
        self.centerY = centerY
        self.audioInfluence = audioInfluence
        self.speed = speed
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        intensity = try container.decodeIfPresent(Float.self, forKey: .intensity) ?? 0.8
        warp = try container.decodeIfPresent(Float.self, forKey: .warp) ?? 0.35
        rotation = try container.decodeIfPresent(Float.self, forKey: .rotation) ?? 0.5
        diffusion = try container.decodeIfPresent(Float.self, forKey: .diffusion) ?? 0.25
        decay = try container.decodeIfPresent(Float.self, forKey: .decay) ?? 0.85
        symmetry = try container.decodeIfPresent(Float.self, forKey: .symmetry) ?? 0.0
        centerX = try container.decodeIfPresent(Float.self, forKey: .centerX) ?? 0.5
        centerY = try container.decodeIfPresent(Float.self, forKey: .centerY) ?? 0.5
        audioInfluence = try container.decodeIfPresent(Float.self, forKey: .audioInfluence) ?? 1.0
        speed = try container.decodeIfPresent(Float.self, forKey: .speed) ?? 0.5
    }

    public func clamped() -> VisualParameters {
        var copy = self
        copy.intensity = copy.intensity.clamped
        copy.warp = copy.warp.clamped
        copy.rotation = copy.rotation.clamped
        copy.diffusion = copy.diffusion.clamped
        copy.decay = copy.decay.clamped
        copy.symmetry = copy.symmetry.clamped
        copy.centerX = copy.centerX.clamped
        copy.centerY = copy.centerY.clamped
        copy.audioInfluence = copy.audioInfluence.clamped
        copy.speed = copy.speed.clamped
        return copy
    }
}

public enum PresetField: String, Codable, CaseIterable, Hashable, Sendable {
    case waveEffect
    case feedbackEffect
    case translationMap
    case displayTransform
    case colorTable
    case palette
    case paletteModulation
    case overwriteSeeding
    case retroGrid
    case audioMapping
    case intensity
    case warp
    case rotation
    case diffusion
    case decay
    case symmetry
    case centerX
    case centerY
    case audioInfluence
    case speed
}

public struct VisualPreset: Codable, Equatable, Identifiable, Sendable {
    public static let currentSchemaVersion = 3

    public var schemaVersion: Int
    public var id: UUID
    public var name: String
    public var waveEffect: WaveEffect
    public var feedbackEffect: FeedbackEffect
    public var translationMap: TranslationMap
    public var displayTransform: DisplayTransform
    public var colorTable: ColorTable
    public var palette: Palette
    public var paletteModulation: Bool
    public var overwriteSeeding: Bool
    public var retroGrid: Bool
    public var audioMapping: AudioMapping
    public var parameters: VisualParameters
    public var lockedFields: Set<PresetField>

    public init(
        schemaVersion: Int = VisualPreset.currentSchemaVersion,
        id: UUID = UUID(),
        name: String,
        waveEffect: WaveEffect = .waveform,
        feedbackEffect: FeedbackEffect = .flameUp,
        translationMap: TranslationMap = .none,
        displayTransform: DisplayTransform = .upwards,
        colorTable: ColorTable = .identity,
        palette: Palette = .fire,
        paletteModulation: Bool = false,
        overwriteSeeding: Bool = false,
        retroGrid: Bool = false,
        audioMapping: AudioMapping = AudioMapping(),
        parameters: VisualParameters = VisualParameters(),
        lockedFields: Set<PresetField> = []
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.waveEffect = waveEffect
        self.feedbackEffect = feedbackEffect
        self.translationMap = translationMap
        self.displayTransform = displayTransform
        self.colorTable = colorTable
        self.palette = palette
        self.paletteModulation = paletteModulation
        self.overwriteSeeding = overwriteSeeding
        self.retroGrid = retroGrid
        self.audioMapping = audioMapping
        self.parameters = parameters
        self.lockedFields = lockedFields
    }

    public func validated() throws -> VisualPreset {
        guard schemaVersion <= Self.currentSchemaVersion else {
            throw PresetValidationError.unsupportedSchema(schemaVersion)
        }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PresetValidationError.invalidField("name")
        }
        var copy = self
        copy.schemaVersion = Self.currentSchemaVersion
        copy.parameters = parameters.clamped()
        copy.audioMapping = audioMapping.clamped()
        return copy
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        guard version <= Self.currentSchemaVersion else {
            throw PresetValidationError.unsupportedSchema(version)
        }

        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)

        let waveRaw = try container.decode(String.self, forKey: .waveEffect)
        let feedbackRaw = try container.decode(String.self, forKey: .feedbackEffect)
        let translationRaw = try container.decodeIfPresent(String.self, forKey: .translationMap)
        let displayRaw = try container.decode(String.self, forKey: .displayTransform)
        let tableRaw = try container.decode(String.self, forKey: .colorTable)

        waveEffect = Self.migrateWave(waveRaw)
        feedbackEffect = Self.migrateFeedback(feedbackRaw)
        translationMap = translationRaw.flatMap(TranslationMap.init(rawValue:)) ?? .none
        displayTransform = Self.migrateDisplay(displayRaw, schemaVersion: version)
        colorTable = Self.migrateColorTable(tableRaw)
        palette = try container.decode(Palette.self, forKey: .palette)
        paletteModulation = try container.decodeIfPresent(Bool.self, forKey: .paletteModulation) ?? false
        overwriteSeeding = try container.decodeIfPresent(Bool.self, forKey: .overwriteSeeding) ?? false
        retroGrid = try container.decodeIfPresent(Bool.self, forKey: .retroGrid) ?? false
        audioMapping = try container.decodeIfPresent(AudioMapping.self, forKey: .audioMapping) ?? AudioMapping()
        parameters = try container.decodeIfPresent(VisualParameters.self, forKey: .parameters) ?? VisualParameters()
        lockedFields = try container.decodeIfPresent(Set<PresetField>.self, forKey: .lockedFields) ?? []
        schemaVersion = version
        self = try validated()
    }

    private static func migrateWave(_ raw: String) -> WaveEffect {
        if let direct = WaveEffect(rawValue: raw) {
            return direct
        }
        let legacyMap: [String: WaveEffect] = [
            // v1 raw values
            "line": .waveform,
            "radial": .lissajous,
            "spark": .lightning,
            "plasma": .waveform,
            // v2 raw values
            "dotHS": .dots,
            "dotHL": .dots,
            "dotVL": .dots,
            "dotVS": .dots,
            "dotVSSine": .dots,
            "lineVW": .waveform,
            "lineHS": .waveform,
            "lineHL": .waveform,
            "lineVS": .waveform,
            "lineVL": .waveform,
            "lineX": .waveform,
            "pete": .waveform,
            "zaphTest": .waveform,
            "spikeS": .spikes,
            "spikeL": .spikes,
            "spike": .spikes,
            "lissa": .lissajous,
            "walking": .scanSweep,
            "falling": .scanSweep,
            "lightning1": .lightning,
            "lightning2": .lightning,
            "fireFlies": .fireFlies,
            "zippy1": .zippy,
            "zippy2": .zippy,
            "lineageSpiral": .spiral,
            "lineagePyro": .pyro,
            "lineageWarp": .warp
        ]
        return legacyMap[raw] ?? .waveform
    }

    private static func migrateFeedback(_ raw: String) -> FeedbackEffect {
        if let direct = FeedbackEffect(rawValue: raw) {
            return direct
        }
        let legacyMap: [String: FeedbackEffect] = [
            // v1 raw values
            "flame": .flameUp,
            "smear": .flameSide,
            "vortex": .water,
            "diffuse": .fade,
            // v2 raw values
            "upSlow": .flameUp,
            "upSubtle": .flameUp,
            "upFast": .flameUp,
            "leftSlow": .flameSide,
            "leftSubtle": .flameSide,
            "leftFast": .flameSide,
            "rightSlow": .flameSide,
            "rightSubtle": .flameSide,
            "rightFast": .flameSide,
            "waterSubtle": .water,
            "zzz": .rippleShear
        ]
        return legacyMap[raw] ?? .flameUp
    }

    private static func migrateDisplay(_ raw: String, schemaVersion: Int) -> DisplayTransform {
        if schemaVersion == 1 && raw == "kaleidoscope" {
            return .kaleidoscope90
        }
        if let direct = DisplayTransform(rawValue: raw) {
            return direct
        }
        let legacyMap: [String: DisplayTransform] = [
            "normal": .upwards,
            "mirrorHorizontal": .horizontalSplitOut,
            "mirrorQuad": .kaleidoscope
        ]
        return legacyMap[raw] ?? .upwards
    }

    private static func migrateColorTable(_ raw: String) -> ColorTable {
        if let direct = ColorTable(rawValue: raw) {
            return direct
        }
        let legacyMap: [String: ColorTable] = [
            // v1 raw values
            "linear": .identity,
            "bands": .threshold,
            "solarize": .centerPeak,
            "pulse": .harmonicPulse,
            // v2 raw values
            "absolute": .centerValley,
            "absoluteInverse": .centerPeak,
            "shiftedAbsoluteLow": .centerValley,
            "shiftedAbsoluteHigh": .centerValley,
            "lowRangeAbsolute": .centerValley,
            "lowRangeInverse": .centerPeak,
            "pulseAbsolute": .harmonicPulse
        ]
        return legacyMap[raw] ?? .identity
    }
}

public struct RenderConfiguration: Equatable, Sendable {
    public let waveEffect: WaveEffect
    public let feedbackEffect: FeedbackEffect
    public let translationMap: TranslationMap
    public let displayTransform: DisplayTransform
    public let colorTable: ColorTable
    public let palette: Palette
    public let paletteModulation: Bool
    public let overwriteSeeding: Bool
    public let retroGrid: Bool
    public let parameters: VisualParameters
    public let audioMapping: AudioMapping
    public let paletteStops: [RGBAStop]
    public let intensityTableValues: [Float]

    public init(preset: VisualPreset) {
        waveEffect = preset.waveEffect
        feedbackEffect = preset.feedbackEffect
        translationMap = preset.translationMap
        displayTransform = preset.displayTransform
        colorTable = preset.colorTable
        palette = preset.palette
        paletteModulation = preset.paletteModulation
        overwriteSeeding = preset.overwriteSeeding
        retroGrid = preset.retroGrid
        parameters = preset.parameters.clamped()
        audioMapping = preset.audioMapping.clamped()
        paletteStops = PaletteLibrary.stops(preset.palette)
        intensityTableValues = IntensityTableLibrary.values(preset.colorTable)
    }
}

public extension VisualPreset {
    var renderConfiguration: RenderConfiguration {
        RenderConfiguration(preset: self)
    }

    private static let builtInClassicFireID = UUID(uuidString: "11111111-1111-4111-8111-111111111101")!
    private static let builtInOrbitalVortexID = UUID(uuidString: "11111111-1111-4111-8111-111111111102")!
    private static let builtInLissajousKaleidoscopeID = UUID(uuidString: "11111111-1111-4111-8111-111111111103")!
    private static let builtInPyroBurstID = UUID(uuidString: "11111111-1111-4111-8111-111111111104")!
    private static let builtInWarpTunnelID = UUID(uuidString: "11111111-1111-4111-8111-111111111105")!
    private static let builtInZippyPlasmaID = UUID(uuidString: "11111111-1111-4111-8111-111111111106")!
    private static let builtInSkylineLightningID = UUID(uuidString: "11111111-1111-4111-8111-111111111107")!
    private static let builtInBlueFireID = UUID(uuidString: "11111111-1111-4111-8111-111111111108")!
    private static let builtInMetallicLightningID = UUID(uuidString: "11111111-1111-4111-8111-111111111109")!
    private static let builtInSolarFlareID = UUID(uuidString: "11111111-1111-4111-8111-111111111110")!
    private static let builtInOilShimmerID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!

    static let builtIns: [VisualPreset] = [
        VisualPreset(
            id: builtInClassicFireID,
            name: "Classic Fire",
            waveEffect: .waveform,
            feedbackEffect: .flameUp,
            translationMap: .none,
            displayTransform: .upwards,
            colorTable: .identity,
            palette: .fire,
            paletteModulation: false,
            parameters: VisualParameters(intensity: 0.85, warp: 0.42, rotation: 0.5, diffusion: 0.35, decay: 0.88, symmetry: 0.0)
        ),
        VisualPreset(
            id: builtInOrbitalVortexID,
            name: "Orbital Vortex",
            waveEffect: .fireFlies,
            feedbackEffect: .flameUp,
            translationMap: .orbit,
            displayTransform: .upwards,
            colorTable: .identity,
            palette: .electric,
            paletteModulation: false,
            parameters: VisualParameters(intensity: 0.88, warp: 0.48, rotation: 0.5, diffusion: 0.30, decay: 0.90, symmetry: 0.0)
        ),
        VisualPreset(
            id: builtInLissajousKaleidoscopeID,
            name: "Lissajous Kaleidoscope",
            waveEffect: .lissajous,
            feedbackEffect: .water,
            translationMap: .none,
            displayTransform: .kaleidoscope90,
            colorTable: .centerPeak,
            palette: .ice,
            paletteModulation: false,
            parameters: VisualParameters(intensity: 0.85, warp: 0.38, rotation: 0.5, diffusion: 0.32, decay: 0.87, symmetry: 0.2)
        ),
        VisualPreset(
            id: builtInPyroBurstID,
            name: "Pyro Burst",
            waveEffect: .pyro,
            feedbackEffect: .flameUp,
            translationMap: .zoomOut,
            displayTransform: .upwards,
            colorTable: .identity,
            palette: .ember,
            paletteModulation: false,
            parameters: VisualParameters(intensity: 0.90, warp: 0.35, rotation: 0.5, diffusion: 0.28, decay: 0.89, symmetry: 0.0)
        ),
        VisualPreset(
            id: builtInWarpTunnelID,
            name: "Warp Tunnel",
            waveEffect: .warp,
            feedbackEffect: .fade,
            translationMap: .tunnel,
            displayTransform: .upwards,
            colorTable: .harmonicPulse,
            palette: .neon,
            paletteModulation: true,
            parameters: VisualParameters(intensity: 0.86, warp: 0.55, rotation: 0.5, diffusion: 0.20, decay: 0.91, symmetry: 0.0)
        ),
        VisualPreset(
            id: builtInZippyPlasmaID,
            name: "Zippy Plasma",
            waveEffect: .zippy,
            feedbackEffect: .weird,
            translationMap: .swirl,
            displayTransform: .kaleidoscope,
            colorTable: .centerValley,
            palette: .psychedelic,
            paletteModulation: true,
            parameters: VisualParameters(intensity: 0.84, warp: 0.45, rotation: 0.5, diffusion: 0.35, decay: 0.88, symmetry: 0.0)
        ),
        VisualPreset(
            id: builtInSkylineLightningID,
            name: "Skyline Lightning",
            waveEffect: .lightning,
            feedbackEffect: .skyline,
            translationMap: .ripple,
            displayTransform: .horizontalSplitOut,
            colorTable: .threshold,
            palette: .ocean,
            paletteModulation: false,
            parameters: VisualParameters(intensity: 0.86, warp: 0.40, rotation: 0.5, diffusion: 0.40, decay: 0.86, symmetry: 0.0)
        ),
        VisualPreset(
            id: builtInBlueFireID,
            name: "Blue Fire",
            waveEffect: .filledRibbon,
            feedbackEffect: .flameUp,
            translationMap: .none,
            displayTransform: .kaleidoscope,
            colorTable: .identity,
            palette: .blueFire,
            paletteModulation: false,
            overwriteSeeding: true,
            retroGrid: false,
            parameters: VisualParameters(
                intensity: 0.92,
                warp: 0.45,
                rotation: 0.5,
                diffusion: 0.36,
                decay: 0.91,
                symmetry: 0.0,
                centerX: 0.5,
                centerY: 0.5,
                audioInfluence: 1.0,
                speed: 0.46
            )
        ),
        VisualPreset(
            id: builtInMetallicLightningID,
            name: "Metallic Lightning",
            waveEffect: .lightning,
            feedbackEffect: .chromeCell,
            translationMap: .zoomOut,
            displayTransform: .kaleidoscope,
            colorTable: .harmonicPulse,
            palette: .metallic,
            paletteModulation: false,
            overwriteSeeding: true,
            retroGrid: true,
            parameters: VisualParameters(
                intensity: 0.90,
                warp: 0.42,
                rotation: 0.5,
                diffusion: 0.12,
                decay: 0.92,
                symmetry: 0.0,
                centerX: 0.5,
                centerY: 0.5,
                audioInfluence: 1.0,
                speed: 0.48
            )
        ),
        VisualPreset(
            id: builtInSolarFlareID,
            name: "Solar Flare",
            waveEffect: .spikes,
            feedbackEffect: .solarFlame,
            translationMap: .none,
            displayTransform: .upwards,
            colorTable: .inverse,
            palette: .solar,
            paletteModulation: false,
            overwriteSeeding: true,
            retroGrid: false,
            parameters: VisualParameters(
                intensity: 0.92,
                warp: 0.52,
                rotation: 0.5,
                diffusion: 0.34,
                decay: 0.92,
                symmetry: 0.0,
                centerX: 0.5,
                centerY: 0.70,
                audioInfluence: 1.0,
                speed: 0.44
            )
        ),
        VisualPreset(
            id: builtInOilShimmerID,
            name: "Oil Shimmer",
            waveEffect: .spikes,
            feedbackEffect: .oilShimmer,
            translationMap: .none,
            displayTransform: .upwards,
            colorTable: .harmonicPulse,
            palette: .oilSlick,
            paletteModulation: false,
            overwriteSeeding: true,
            retroGrid: true,
            parameters: VisualParameters(
                intensity: 0.92,
                warp: 0.55,
                rotation: 0.5,
                diffusion: 0.42,
                decay: 0.93,
                symmetry: 0.0,
                centerX: 0.5,
                centerY: 0.92,
                audioInfluence: 1.0,
                speed: 0.42
            )
        )
    ]

    static let builtInIDs: Set<UUID> = Set(builtIns.map(\.id))

    static var fallback: VisualPreset { builtIns[0] }
}

private extension Float {
    var clamped: Float {
        Swift.min(1, Swift.max(0, isFinite ? self : 0))
    }
}
