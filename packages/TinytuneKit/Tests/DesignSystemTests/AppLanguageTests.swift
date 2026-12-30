import DesignSystem
import Foundation
import XCTest

final class AppLanguageTests: XCTestCase {
    @MainActor
    func testDefaultsToSimplifiedChineseAndPersistsOnlyAppChoice() async throws {
        let suite = UUID().uuidString
        let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        preferences.set(["en"], forKey: "AppleLanguages")
        let language = AppLanguage(defaults: preferences)
        XCTAssertEqual(language.selection, .simplifiedChinese)
        language.selection = .english
        let restored = AppLanguage(defaults: preferences)
        XCTAssertEqual(restored.selection, .english)
        restored.selection = .simplifiedChinese
        XCTAssertEqual(AppLanguage(defaults: preferences).selection, .simplifiedChinese)
        preferences.set("unsupported", forKey: "interface.language")
        XCTAssertEqual(AppLanguage(defaults: preferences).selection, .simplifiedChinese)
        XCTAssertEqual(preferences.stringArray(forKey: "AppleLanguages"), ["en"])
    }
}
