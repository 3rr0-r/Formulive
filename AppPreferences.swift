import Foundation

import SwiftUI

/// Vrai quand le panneau Réglages recouvre la page : les défilements automatiques s'arrêtent.
private struct AppSettingsPresentedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var appSettingsPresented: Bool {
        get { self[AppSettingsPresentedKey.self] }
        set { self[AppSettingsPresentedKey.self] = newValue }
    }
}

nonisolated enum AppPreferenceKey {
    static let language = "appLanguage"
    static let distance = "appDistanceUnit"
    static let temperature = "appTemperatureUnit"
    static let timeZone = "appTimeZone"
    static let lowAnimation = "appLowAnimation"
    static let analysisBlur = "appAnalysisBackgroundBlur"
}

/// Fuseau choisi pour les heures affichées : « auto » suit l'appareil, sinon un identifiant IANA.
nonisolated enum AppTimeZone {
    static let automatic = "auto"
    static var current: TimeZone {
        let id = UserDefaults.standard.string(forKey: AppPreferenceKey.timeZone) ?? automatic
        return id == automatic ? .autoupdatingCurrent : (TimeZone(identifier: id) ?? .autoupdatingCurrent)
    }
    /// Un `Date.FormatStyle` de base réglé sur le fuseau choisi.
    static var dateTime: Date.FormatStyle { Date.FormatStyle(timeZone: current) }
    /// Calendrier de l'app : celui de l'appareil, réglé sur le fuseau choisi.
    static var calendar: Calendar { var c = Calendar.autoupdatingCurrent; c.timeZone = current; return c }
}

nonisolated enum AppDistanceUnit: String, CaseIterable, Identifiable {
    case kilometres = "km"
    case miles = "mi"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .kilometres: return "Kilometres (km, km/h)"
        case .miles: return "Miles (mi, mph)"
        }
    }
    var distanceSymbol: String { rawValue }
    var speedSymbol: String { self == .miles ? "mph" : "km/h" }

    // API values stay in km / km/h. Convert only at the display boundary.
    func converted(_ kilometres: Double) -> Double {
        self == .miles ? kilometres / 1.609344 : kilometres
    }
    func speedText(_ kilometresPerHour: Double?) -> String {
        formatted(kilometresPerHour, decimals: 0)
    }
    func distanceText(_ kilometres: Double?) -> String {
        formatted(kilometres, decimals: 3)
    }
    func distanceLabel(_ kilometres: Double?) -> String {
        guard let kilometres, kilometres.isFinite else { return "—" }
        return distanceText(kilometres) + " " + distanceSymbol
    }
    private func formatted(_ value: Double?, decimals: Int) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.*f", locale: CircuitL10n.currentLocale, decimals, converted(value))
    }
}

nonisolated enum AppTemperatureUnit: String, CaseIterable, Identifiable {
    case celsius = "celsius"
    case fahrenheit = "fahrenheit"

    var id: String { rawValue }
    var title: String { self == .celsius ? "Celsius (°C)" : "Fahrenheit (°F)" }
    var symbol: String { self == .celsius ? "°C" : "°F" }
    func converted(_ celsius: Double) -> Double {
        self == .fahrenheit ? celsius * 9 / 5 + 32 : celsius
    }
    // Shared entry point for future weather / track temperature views.
    func temperatureLabel(_ celsius: Double?) -> String {
        guard let celsius, celsius.isFinite else { return "—" }
        return String(format: "%.1f", locale: CircuitL10n.currentLocale, converted(celsius)) + " " + symbol
    }
}
