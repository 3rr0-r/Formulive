import Foundation

// UI keys live in Localizable.xcstrings. The app's selected language drives both
// resource lookup and formatting, including dates and plural rules.
nonisolated enum TechnicalL10n {
    static var locale: Locale { CircuitL10n.currentLocale }

    private static var bundle: Bundle {
        let available = Bundle.main.localizations.filter { $0 != "Base" }
        let language = Bundle.preferredLocalizations(from: available,
            forPreferences: [locale.identifier]).first
        if let language, let path = Bundle.main.path(forResource: language, ofType: "lproj"),
           let selected = Bundle(path: path) { return selected }
        return .main
    }

    static func string(_ key: String) -> String {
        String(localized: String.LocalizationValue(key), table: "Localizable",
               bundle: bundle, locale: locale)
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: string(key), locale: locale, arguments: arguments)
    }

    static func updates(_ count: Int) -> String {
        String(localized: "\(count) updates", table: "Localizable", bundle: bundle, locale: locale)
    }

}
