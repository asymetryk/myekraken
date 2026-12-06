import Foundation
public enum IntensityTableLibrary {
    public static func values(_ table: ColorTable) -> [Float] { (0..<256).map { i in let x=Float(i)/255; switch table { case .absolute: return abs(2*x-1); case .absoluteInverse: return 1-abs(2*x-1); case .identity: return x; case .inverse: return 1-x; case .shiftedAbsoluteLow: return abs(2*((x+0.25).truncatingRemainder(dividingBy: 1))-1); case .shiftedAbsoluteHigh: return abs(2*((x+0.75).truncatingRemainder(dividingBy: 1))-1); case .threshold: return x >= 0.5 ? 1 : 0; case .lowRangeAbsolute: return min(1,2*abs(2*x-1)); case .lowRangeInverse: return 1-min(1,2*abs(2*x-1)); case .pulseAbsolute: return 0.5+0.5*sin(2*Float.pi*x) } } }
}
