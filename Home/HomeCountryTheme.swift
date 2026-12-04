import SwiftUI
import CoreText

/// Habillage de la carte principale selon le pays du Grand Prix : couleurs du drapeau, police propre au pays, drapeau.
/// Clé = `Session.countryCode` (codes CIO : AUS, KSA, BRN…).
struct HomeCountryTheme: Equatable {
    let code: String
    let primary: Color
    let secondary: Color
    let fontName: String
    let flag: String

    /// Thème neutre (aucun pays connu).
    static let neutral = HomeCountryTheme(code: "", primary: .cyan, secondary: Color(red: 0.1, green: 0.25, blue: 0.5),
                                          fontName: "", flag: "🏁")

    /// Corps du titre pour qu'il tienne sur une ligne de `width` points (au plus `maxSize`).
    func titleSize(_ text: String, fitting width: CGFloat, maxSize: CGFloat = 96) -> CGFloat {
        let probe = 100.0
        var font = fontName.isEmpty ? nil : UIFont(name: fontName, size: probe)
        if font == nil {
            let base = UIFont.systemFont(ofSize: probe, weight: .bold)
            font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: probe) } ?? base
        }
        let measured = (text as NSString).size(withAttributes: [.font: font as Any]).width
        guard measured > 0 else { return maxSize }
        return max(24, min(maxSize, probe * width / measured * 0.97))
    }

    func title(_ size: CGFloat) -> Font {
        fontName.isEmpty || UIFont(name: fontName, size: size) == nil
            ? .system(size: size, weight: .bold, design: .rounded) : .custom(fontName, size: size)
    }

    private static func c(_ r: Double, _ g: Double, _ b: Double) -> Color { Color(red: r, green: g, blue: b) }
    private static let table: [String: HomeCountryTheme] = {
        let red = c(0.84, 0.12, 0.17), white = c(0.93, 0.94, 0.96), navy = c(0.05, 0.16, 0.45), green = c(0.0, 0.55, 0.30)
        func t(_ code: String, _ p: Color, _ s: Color, _ font: String, _ flag: String) -> (String, HomeCountryTheme) {
            (code, HomeCountryTheme(code: code, primary: p, secondary: s, fontName: font, flag: flag))
        }
        return Dictionary(lastWins: [
            t("AUS", navy, red, "RubikLight-Bold", "🇦🇺"), t("CHN", red, c(1, 0.85, 0.1), "Staatliches-Regular", "🇨🇳"),
            t("JPN", red, white, "Orbitron-Bold", "🇯🇵"), t("BRN", c(0.72, 0.05, 0.2), white, "Cairo-Bold", "🇧🇭"),
            t("KSA", green, white, "Tajawal-Bold", "🇸🇦"), t("USA", navy, red, "BebasNeue-Regular", "🇺🇸"),
            t("CAN", red, white, "Oswald-Bold", "🇨🇦"), t("MON", red, white, "PlayfairDisplay-Bold", "🇲🇨"),
            t("ESP", c(0.75, 0.05, 0.1), c(1, 0.76, 0.0), "AbrilFatface-Regular", "🇪🇸"),
            t("AUT", red, white, "Cinzel-Bold", "🇦🇹"), t("GBR", navy, red, "RobotoSlab-Bold", "🇬🇧"),
            t("BEL", c(0.98, 0.82, 0.08), red, "BowlbyOne-Regular", "🇧🇪"), t("HUN", red, c(0.28, 0.6, 0.38), "PTSerif-Bold", "🇭🇺"),
            t("NED", c(0.9, 0.35, 0.05), navy, "FredokaLight-Bold", "🇳🇱"), t("ITA", green, red, "CormorantGaramondLight-Bold", "🇮🇹"),
            t("AZE", c(0.0, 0.58, 0.78), green, "Exo2-Bold", "🇦🇿"), t("SGP", red, white, "Audiowide-Regular", "🇸🇬"),
            t("MEX", green, red, "AlfaSlabOne-Regular", "🇲🇽"), t("BRA", c(0.0, 0.6, 0.25), c(1, 0.85, 0.0), "Bungee-Regular", "🇧🇷"),
            t("QAT", c(0.54, 0.08, 0.25), white, "Almarai-Bold", "🇶🇦"), t("UAE", red, green, "MontserratThin-Bold", "🇦🇪"),
        ])
    }()

    private static let lastKey = "homeLastCountryCode"

    /// Thème d'un code pays ISO à deux lettres (annuaire des circuits) ; neutre si le pays est inconnu. Ne touche pas au dernier thème mémorisé.
    static func theme(iso: String?) -> HomeCountryTheme {
        let cio = ["AU": "AUS", "CN": "CHN", "JP": "JPN", "BH": "BRN", "SA": "KSA", "US": "USA", "CA": "CAN", "MC": "MON", "ES": "ESP",
                   "AT": "AUT", "GB": "GBR", "BE": "BEL", "HU": "HUN", "NL": "NED", "IT": "ITA", "AZ": "AZE", "SG": "SGP", "MX": "MEX",
                   "BR": "BRA", "QA": "QAT", "AE": "UAE", "FR": "FRA", "DE": "GER", "MY": "MAS", "PT": "POR"]
        return iso.flatMap { cio[$0.uppercased()] }.flatMap { table[$0] } ?? .neutral
    }

    /// Thème du pays ; sinon dernier thème connu (mémorisé au lancement précédent) ; sinon neutre.
    static func resolve(_ code: String?) -> HomeCountryTheme {
        if let code, let theme = table[code.uppercased()] {
            UserDefaults.standard.set(theme.code, forKey: lastKey)
            return theme
        }
        if let last = UserDefaults.standard.string(forKey: lastKey), let theme = table[last] { return theme }
        return .neutral
    }

    /// Enregistre les polices embarquées (dossier Fonts/) : indépendant de leur emplacement dans le bundle.
    @MainActor static func registerFonts() {
        guard let root = Bundle.main.resourceURL,
              let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return }
        for case let url as URL in files where url.pathExtension.lowercased() == "ttf" {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }
}
