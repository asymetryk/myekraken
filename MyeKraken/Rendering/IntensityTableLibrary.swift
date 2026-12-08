import Foundation

public enum IntensityTableLibrary {
    /// Canonical 256-entry seed-time intensity lookup curves (`CR-TABLE-01`), clamped to `[0, 1]`.
    public static func values(_ table: ColorTable) -> [Float] {
        (0..<256).map { index in
            let x = Float(index) / 255.0
            let raw: Float
            switch table {
            case .identity:
                raw = x
            case .inverse:
                raw = 1.0 - x
            case .centerPeak:
                raw = 1.0 - abs(2.0 * x - 1.0)
            case .centerValley:
                raw = abs(2.0 * x - 1.0)
            case .threshold:
                raw = x >= 0.45 ? 1.0 : 0.12
            case .harmonicPulse:
                raw = 0.5 + 0.5 * sin(4.0 * Float.pi * x)
            }
            return min(1.0, max(0.0, raw))
        }
    }
}
