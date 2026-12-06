import XCTest
@testable import MyEkraken

final class CoreTests: XCTestCase {
    func testBuiltInPresetIsValid() throws {
        XCTAssertNoThrow(try VisualPreset.fallback.validated())
        XCTAssertEqual(VisualPreset.fallback.palette == .fire, true)
    }
final class RegistryMatrixTests: XCTestCase {
    func testBroadRegistryCountsAndStableIDs() {
        XCTAssertEqual(WaveEffect.allCases.filter { !$0.rawValue.hasPrefix("lineage") }.count, 24); XCTAssertEqual(FeedbackEffect.allCases.count, 15); XCTAssertEqual(DisplayTransform.allCases.count, 8); XCTAssertEqual(ColorTable.allCases.count, 10); XCTAssertEqual(Palette.allCases.count, 8)
        XCTAssertEqual(Set(WaveEffect.allCases.map(\.shaderID)).count, 27); XCTAssertEqual(Set(FeedbackEffect.allCases.map(\.shaderID)).count, 15); XCTAssertEqual(Set(DisplayTransform.allCases.map(\.shaderID)).count, 8); XCTAssertEqual(Set(ColorTable.allCases.map(\.shaderID)).count, 10); XCTAssertEqual(Set(Palette.allCases.map(\.shaderID)).count, 8)
    }
}
}
