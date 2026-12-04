//
// FormuliveApp.swift
// Formulive
//

import SwiftUI
import Observation
import Foundation

// La configuration du serveur est dans Server/ServerConfig.swift.
// Interrupteur général du debug : active tous les réglages debug ci-dessous
// (overlay/journal de performance, débit réseau, pages pilote, chargement,
// données factices de l'accueil, ralenti x10 du menu du bas).
#if DEBUG
nonisolated let APP_DEBUG = true
#else
nonisolated let APP_DEBUG = false
#endif
// Facteur de ralenti de l'animation du menu quand APP_DEBUG est actif.
nonisolated let APP_DEBUG_MENU_SLOWDOWN: Double = 10

@Observable
final class F1Selection {
    var selectedYear: Int = 2026
    var selectedSessionKey: Int? = nil
}

@main
struct FormuliveApp: App {
    @State private var f1Selection = F1Selection()

    init() {
        HomeCountryTheme.registerFonts()
        URLProtocol.registerClass(ServerRequestProtocol.self) // URLSession.shared
        URLProtocol.registerClass(ServerEnvelopeProtocol.self)
    }

    var body: some Scene {
        WindowGroup {
            MainTabView()
                .modifier(AppPreferencesEnvironment())
                .environment(f1Selection)
                .task { DebugOverlay.install() }
                .task { await ServerBootstrap.start() }
        }
    }
}


/// Réglages globaux : animations réduites (toute l'app) et fuseau horaire des heures affichées.
private struct AppPreferencesEnvironment: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @AppStorage(AppPreferenceKey.lowAnimation) private var lowAnimation = false
    @AppStorage(AppPreferenceKey.timeZone) private var timeZoneID = AppTimeZone.automatic

    func body(content: Content) -> some View {
        let zone = timeZoneID == AppTimeZone.automatic ? TimeZone.autoupdatingCurrent
            : (TimeZone(identifier: timeZoneID) ?? .autoupdatingCurrent)
        var calendar = Calendar.autoupdatingCurrent
        calendar.timeZone = zone
        return content
            // Les vues qui testent « réduire les animations » suivent aussi ce réglage.
            .environment(\._accessibilityReduceMotion, systemReduceMotion || lowAnimation)
            .transaction { if lowAnimation { $0.animation = nil } }
            .onChange(of: lowAnimation, initial: true) { _, low in UIView.setAnimationsEnabled(!low) }
            .environment(\.timeZone, zone)
            .environment(\.calendar, calendar)
            .onChange(of: timeZoneID, initial: true) { _, id in
                if id == AppTimeZone.automatic { NSTimeZone.resetSystemTimeZone(); NSTimeZone.default = NSTimeZone.system }
                else if let chosen = TimeZone(identifier: id) { NSTimeZone.default = chosen }
            }
    }
}
