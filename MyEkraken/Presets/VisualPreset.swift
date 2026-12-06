import Foundation
public enum PresetValidationError: Error, LocalizedError, Equatable { case invalidJSON, unsupportedSchema(Int), invalidField(String); public var errorDescription: String? { switch self { case .invalidJSON: "Preset data is invalid or unreadable."; case let .unsupportedSchema(v): "Preset schema version \(v) is newer than this app supports."; case let .invalidField(f): "Preset field '\(f)' is invalid." } } }

import Foundation
public enum WaveEffect: String, Codable, CaseIterable, Sendable { case dotHS,dotHL,lineVW,spikeS,spikeL,lineHS,lineHL,dotVL,spike,walking,falling,lissa,lineVS,lineVL,lineX,lightning1,lightning2,dotVS,fireFlies,pete,dotVSSine,zippy1,zippy2,zaphTest,lineageSpiral,lineagePyro,lineageWarp; public var shaderID: UInt32 { UInt32(Self.allCases.firstIndex(of: self)! + 1) }; public var label: String { switch self { case .lineageSpiral: "Lineage: Spiral"; case .lineagePyro: "Lineage: Pyro"; case .lineageWarp: "Lineage: Warp"; default: rawValue } } }

public enum FeedbackEffect: String, Codable, CaseIterable, Sendable { case leftSlow,leftSubtle,leftFast,upSlow,upSubtle,upFast,rightSlow,rightSubtle,rightFast,water,waterSubtle,skyline,weird,zzz,fade; public var shaderID: UInt32 { UInt32(Self.allCases.firstIndex(of: self)! + 1) } }
public enum DisplayTransform: String, Codable, CaseIterable, Sendable { case upwards,downwards,horizontalSplitOut,horizontalSplitIn,kaleidoscope,rotate90Mirror,rotate90MirrorReversed,kaleidoscope90; public var shaderID: UInt32 { UInt32(Self.allCases.firstIndex(of: self)! + 1) } }
public enum ColorTable: String, Codable, CaseIterable, Sendable { case absolute,absoluteInverse,identity,inverse,shiftedAbsoluteLow,shiftedAbsoluteHigh,threshold,lowRangeAbsolute,lowRangeInverse,pulseAbsolute; public var shaderID: UInt32 { UInt32(Self.allCases.firstIndex(of: self)! + 1) } }
public enum Palette: String, Codable, CaseIterable, Sendable { case fire,ice,electric,psychedelic,ember,ocean,neon,monochrome; public var shaderID: UInt32 { UInt32(Self.allCases.firstIndex(of: self)! + 1) } }

public struct RGBAStop: Codable, Equatable, Sendable { public var red: Float; public var green: Float; public var blue: Float; public var alpha: Float; public init(red: Float, green: Float, blue: Float, alpha: Float = 1) { self.red=red; self.green=green; self.blue=blue; self.alpha=alpha } }
public enum PaletteLibrary {
    public static func stops(_ palette: Palette) -> [RGBAStop] { (0..<256).map { i in let t=Float(i)/255; switch palette { case .monochrome: return RGBAStop(red:t,green:t,blue:t); case .ocean: return RGBAStop(red:0.05*t,green:0.35+0.45*t,blue:0.5+0.5*t); case .neon: return RGBAStop(red:t,green:1-t,blue:0.8); case .ember: return RGBAStop(red:0.2+0.8*t,green:0.04+0.3*t,blue:0.01); default: let h:Float = palette == .fire ? 0.02+0.1*t : palette == .ice ? 0.52+0.1*t : palette == .electric ? 0.58+0.24*t : t; return RGBAStop(hue:h,saturation:0.9,value:0.15+0.85*t) } } }
}
private extension RGBAStop { init(hue: Float, saturation: Float, value: Float) { let h=(hue-floor(hue))*6,c=value*saturation,x=c*(1-abs((h-floor(h)).truncatingRemainder(dividingBy:2)-1)),m=value-c; let r:(Float,Float,Float); switch Int(floor(h)){case 0:r=(c,x,0);case 1:r=(x,c,0);case 2:r=(0,c,x);case 3:r=(0,x,c);case 4:r=(x,0,c);default:r=(c,0,x)}; self.init(red:r.0+m,green:r.1+m,blue:r.2+m) } }

public struct AudioMapping: Codable, Equatable, Sendable { public var rms:Float=1,peak:Float=1,bass:Float=1,mid:Float=1,treble:Float=1,flux:Float=1,transient:Float=1; public init(){}; public func clamped()->AudioMapping { var x=self; x.rms=x.rms.clamped;x.peak=x.peak.clamped;x.bass=x.bass.clamped;x.mid=x.mid.clamped;x.treble=x.treble.clamped;x.flux=x.flux.clamped;x.transient=x.transient.clamped;return x } }
public struct VisualParameters: Codable, Equatable, Sendable { public var intensity:Float=0.8,warp:Float=0.35,rotation:Float=0.5,diffusion:Float=0.25,decay:Float=0.82,symmetry:Float=0.5; public init(){}; public func clamped()->VisualParameters { var x=self;x.intensity=x.intensity.clamped;x.warp=x.warp.clamped;x.rotation=x.rotation.clamped;x.diffusion=x.diffusion.clamped;x.decay=x.decay.clamped;x.symmetry=x.symmetry.clamped;return x } }
public enum PresetField: String, Codable, CaseIterable, Hashable, Sendable { case waveEffect,feedbackEffect,displayTransform,colorTable,palette,audioMapping,intensity,warp,rotation,diffusion,decay,symmetry }

public struct VisualPreset: Codable, Equatable, Identifiable, Sendable {
    public static let currentSchemaVersion=2
    public var schemaVersion:Int; public var id:UUID; public var name:String; public var waveEffect:WaveEffect; public var feedbackEffect:FeedbackEffect; public var displayTransform:DisplayTransform; public var colorTable:ColorTable; public var palette:Palette; public var audioMapping:AudioMapping; public var parameters:VisualParameters; public var lockedFields:Set<PresetField>
    public init(schemaVersion: Int = 2, id: UUID = UUID(), name: String, waveEffect: WaveEffect = .lineHS, feedbackEffect: FeedbackEffect = .fade, displayTransform: DisplayTransform = .upwards, colorTable: ColorTable = .identity, palette: Palette = .fire, audioMapping: AudioMapping = AudioMapping(), parameters: VisualParameters = VisualParameters(), lockedFields: Set<PresetField> = []) {
        self.schemaVersion=schemaVersion; self.id=id; self.name=name; self.waveEffect=waveEffect; self.feedbackEffect=feedbackEffect; self.displayTransform=displayTransform; self.colorTable=colorTable; self.palette=palette; self.audioMapping=audioMapping; self.parameters=parameters; self.lockedFields=lockedFields
    }
    public func validated() throws -> VisualPreset { guard schemaVersion <= Self.currentSchemaVersion else { throw PresetValidationError.unsupportedSchema(schemaVersion) }; guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PresetValidationError.invalidField("name") }; var x=self; x.schemaVersion=2; x.parameters=parameters.clamped(); x.audioMapping=audioMapping.clamped(); return x }
    public init(from decoder: Decoder) throws {
        let c=try decoder.container(keyedBy: CodingKeys.self); let v=try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        id=try c.decode(UUID.self, forKey: .id); name=try c.decode(String.self, forKey: .name)
        let w=try c.decode(String.self, forKey: .waveEffect); let f=try c.decode(String.self, forKey: .feedbackEffect); let d=try c.decode(String.self, forKey: .displayTransform); let t=try c.decode(String.self, forKey: .colorTable)
        let waveMap: [String: WaveEffect] = ["line": .lineHS, "radial": .lissa, "spark": .lightning1, "plasma": .pete]
        let feedbackMap: [String: FeedbackEffect] = ["flame": .upSlow, "smear": .leftSubtle, "vortex": .water, "diffuse": .fade]
        let displayMap: [String: DisplayTransform] = ["normal": .upwards, "mirrorHorizontal": .horizontalSplitOut, "mirrorQuad": .kaleidoscope, "kaleidoscope": .kaleidoscope90]
        let tableMap: [String: ColorTable] = ["linear": .identity, "bands": .threshold, "solarize": .absoluteInverse, "pulse": .pulseAbsolute]
        waveEffect=WaveEffect(rawValue: w) ?? waveMap[w] ?? .lineHS; feedbackEffect=FeedbackEffect(rawValue: f) ?? feedbackMap[f] ?? .fade; displayTransform=DisplayTransform(rawValue: d) ?? displayMap[d] ?? .upwards; colorTable=ColorTable(rawValue: t) ?? tableMap[t] ?? .identity; palette=try c.decode(Palette.self, forKey: .palette); audioMapping=try c.decodeIfPresent(AudioMapping.self, forKey: .audioMapping) ?? AudioMapping(); parameters=try c.decodeIfPresent(VisualParameters.self, forKey: .parameters) ?? VisualParameters(); lockedFields=try c.decodeIfPresent(Set<PresetField>.self, forKey: .lockedFields) ?? []; schemaVersion=v; self=try validated()
    }
}
public struct RenderConfiguration: Equatable, Sendable {
    public let waveEffect: WaveEffect; public let feedbackEffect: FeedbackEffect; public let displayTransform: DisplayTransform; public let colorTable: ColorTable; public let palette: Palette; public let parameters: VisualParameters; public let audioMapping: AudioMapping; public let paletteStops: [RGBAStop]
    public init(preset: VisualPreset) { waveEffect=preset.waveEffect; feedbackEffect=preset.feedbackEffect; displayTransform=preset.displayTransform; colorTable=preset.colorTable; palette=preset.palette; parameters=preset.parameters.clamped(); audioMapping=preset.audioMapping.clamped(); paletteStops=PaletteLibrary.stops(preset.palette) }
}
public extension VisualPreset { var renderConfiguration: RenderConfiguration { RenderConfiguration(preset: self) } }
public extension VisualPreset {
    static var builtIns: [VisualPreset] { [VisualPreset(name: "Fire"), VisualPreset(name: "Ice", waveEffect: .lissa, feedbackEffect: .water, palette: .ice), VisualPreset(name: "Electric", waveEffect: .lightning1, palette: .electric) ] }
    static var fallback: VisualPreset { builtIns[0] }
}
private extension Float { var clamped: Float { Swift.min(1, Swift.max(0, isFinite ? self : 0)) } }
