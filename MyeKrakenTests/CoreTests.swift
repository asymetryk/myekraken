import XCTest
@testable import MyeKraken

final class CoreTests: XCTestCase {
    func testBuiltInPresetIsValid() throws {
        XCTAssertNoThrow(try VisualPreset.fallback.validated())
        XCTAssertEqual(VisualPreset.fallback.palette, .fire)
        XCTAssertEqual(VisualPreset.fallback.feedbackEffect, .flameUp)
        XCTAssertEqual(VisualPreset.builtIns.count, 11)
        XCTAssertEqual(VisualPreset.builtInIDs.count, VisualPreset.builtIns.count)
    }
}

final class RegistryMatrixTests: XCTestCase {
    func testCuratedRegistryCountsAndStableIDs() {
        XCTAssertEqual(WaveEffect.allCases.count, 12)
        XCTAssertEqual(FeedbackEffect.allCases.count, 10)
        XCTAssertEqual(TranslationMap.allCases.count, 7)
        XCTAssertEqual(DisplayTransform.allCases.count, 9)
        XCTAssertEqual(ColorTable.allCases.count, 6)
        XCTAssertEqual(Palette.allCases.count, 12)

        XCTAssertEqual(Set(WaveEffect.allCases.map(\.shaderID)), Set(1...12))
        XCTAssertEqual(Set(FeedbackEffect.allCases.map(\.shaderID)), Set(1...10))
        XCTAssertEqual(Set(TranslationMap.allCases.map(\.shaderID)), Set(0...6))
        XCTAssertEqual(TranslationMap.none.shaderID, 0)
        XCTAssertEqual(Set(DisplayTransform.allCases.map(\.shaderID)), Set(1...9))
        XCTAssertEqual(Set(ColorTable.allCases.map(\.shaderID)), Set(1...6))
        XCTAssertEqual(Set(Palette.allCases.map(\.shaderID)), Set(1...12))
    }
}
