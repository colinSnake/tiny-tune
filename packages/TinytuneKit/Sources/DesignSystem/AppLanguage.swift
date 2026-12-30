import Foundation
import Observation

@MainActor @Observable
public final class AppLanguage {
    public enum Choice: String, CaseIterable, Sendable {
        case simplifiedChinese = "zh-Hans"
        case english = "en"
    }

    public static let shared = AppLanguage()
    private static let preference = "interface.language"
    private let defaults: UserDefaults

    public var selection: Choice {
        didSet { defaults.set(selection.rawValue, forKey: Self.preference) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        selection = defaults.string(forKey: Self.preference).flatMap(Choice.init(rawValue:)) ?? .simplifiedChinese
    }

    public static var locale: Locale { Locale(identifier: shared.selection.rawValue) }
    public static var bundle: Bundle {
        shared.resources(in: .main)
    }

    public func resources(in app: Bundle) -> Bundle {
        app.url(forResource: selection.rawValue, withExtension: "lproj").flatMap(Bundle.init(url:)) ?? app
    }

    public static func text(_ key: String.LocalizationValue) -> String {
        String(localized: key, bundle: bundle, locale: locale)
    }
}
