import XCTest
@testable import MyeKraken

final class CoreTests: XCTestCase {
    func testBuiltInPresetIsValid() throws {
        XCTAssertNoThrow(try VisualPreset.fallback.validated())
        XCTAssertEqual(VisualPreset.fallback.palette, .fire)
        XCTAssertEqual(VisualPreset.fallback.feedbackEffect, .flameUp)
        XCTAssertEqual(VisualPreset.builtIns.count, 7)
        XCTAssertEqual(VisualPreset.builtInIDs.count, VisualPreset.builtIns.count)
    }
}

final class RegistryMatrixTests: XCTestCase {
    func testCuratedRegistryCountsAndStableIDs() {
        XCTAssertEqual(WaveEffect.allCases.count, 11)
        XCTAssertEqual(FeedbackEffect.allCases.count, 7)
        XCTAssertEqual(TranslationMap.allCases.count, 7)
        XCTAssertEqual(DisplayTransform.allCases.count, 8)
        XCTAssertEqual(ColorTable.allCases.count, 6)
        XCTAssertEqual(Palette.allCases.count, 8)

        XCTAssertEqual(Set(WaveEffect.allCases.map(\.shaderID)), Set(1...11))
        XCTAssertEqual(Set(FeedbackEffect.allCases.map(\.shaderID)), Set(1...7))
        XCTAssertEqual(Set(TranslationMap.allCases.map(\.shaderID)), Set(0...6))
        XCTAssertEqual(TranslationMap.none.shaderID, 0)
        XCTAssertEqual(Set(DisplayTransform.allCases.map(\.shaderID)), Set(1...8))
        XCTAssertEqual(Set(ColorTable.allCases.map(\.shaderID)), Set(1...6))
        XCTAssertEqual(Set(Palette.allCases.map(\.shaderID)), Set(1...8))
    }
}
