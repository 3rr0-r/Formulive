//
//  AppDebug.swift
//  Formulive
//
//  Réglages debug à l'exécution (interrupteurs dans Réglages > Debug), l'overlay global
//  (performances, partout) et l'affichage des erreurs (bas gauche, sans interaction).
//  APP_DEBUG (FormuliveApp.swift) reste l'interrupteur général : false = tout est inactif.
//

import SwiftUI
import UIKit
import Observation

nonisolated enum AppDebug {
    enum Key {
        static let menuSlow = "debug.menuSlow"
        static let performance = "debug.performance"
        static let performanceLogs = "debug.performanceLogs"
        static let network = "debug.network"
        static let loading = "debug.loading"
        static let driverPages = "debug.driverPages"
        static let homeDashboard = "debug.homeDashboard"
        static let fakeTrack = "debugFakeTrack"
        static let errors = "debug.errors"
        static let predStaticBackground = "debug.predStaticBackground"
        static let trackGround = "debug.trackGround"
        static let freeCamera = "debug.freeCamera3D"
    }

    static func isOn(_ key: String) -> Bool { APP_DEBUG && UserDefaults.standard.bool(forKey: key) }
    static var menuSlowdown: Double { isOn(Key.menuSlow) ? APP_DEBUG_MENU_SLOWDOWN : 1 }
}

// MARK: - Erreurs

/// Dernières erreurs (réseau surtout), affichées 8 s en bas à gauche.
@MainActor @Observable
final class AppErrorCenter {
    struct Entry: Identifiable { let id = UUID(); let text: String }
    static let shared = AppErrorCenter()
    private(set) var entries: [Entry] = []

    func add(_ text: String) {
        let entry = Entry(text: text)
        entries = Array((entries + [entry]).suffix(3))
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(8))
            entries.removeAll { $0.id == entry.id }
        }
    }
}

/// Appelable depuis n'importe quel thread ; sans effet si l'affichage des erreurs est coupé.
nonisolated func appReportError(_ text: String) {
    guard AppDebug.isOn(AppDebug.Key.errors) else { return }
    Task { @MainActor in AppErrorCenter.shared.add(text) }
}

/// Journal console réservé aux builds DEBUG : en Release l'appel disparaît et son argument n'est jamais évalué.
@inline(__always)
nonisolated func appLog(_ message: @autoclosure () -> Any) {
    #if DEBUG
    print(message())
    #endif
}

// MARK: - Overlay global

private struct DebugOverlayRoot: View {
    @AppStorage(AppDebug.Key.performance) private var performance = false
    @AppStorage(AppDebug.Key.errors) private var errors = false
    private let center = AppErrorCenter.shared

    var body: some View {
        ZStack {
            if APP_DEBUG && performance {
                CircuitPerformanceOverlay()
                    .padding(.leading, 8).padding(.top, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if APP_DEBUG && errors {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(center.entries) { entry in
                        Text(verbatim: entry.text)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.red)
                            .shadow(color: .black, radius: 2)
                            .lineLimit(2)
                    }
                }
                .padding(.leading, 8).padding(.bottom, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .animation(.easeOut(duration: 0.2), value: center.entries.count)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Fenêtre transparente au-dessus de tout (feuilles comprises) ; tous les toucher traversent.
private final class PassthroughWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
}

@MainActor
enum DebugOverlay {
    private static var window: PassthroughWindow?

    static func install() {
        guard APP_DEBUG, window == nil,
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let host = UIHostingController(rootView: DebugOverlayRoot())
        host.view.backgroundColor = .clear
        let window = PassthroughWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        window.rootViewController = host
        window.isHidden = false
        self.window = window
    }
}

// MARK: - Réglages

struct DebugSettingsSection: View {
    @AppStorage(AppDebug.Key.menuSlow) private var menuSlow = false
    @AppStorage(AppDebug.Key.performance) private var performance = false
    @AppStorage(AppDebug.Key.performanceLogs) private var performanceLogs = false
    @AppStorage(AppDebug.Key.network) private var network = false
    @AppStorage(AppDebug.Key.loading) private var loading = false
    @AppStorage(AppDebug.Key.driverPages) private var driverPages = false
    @AppStorage(AppDebug.Key.homeDashboard) private var homeDashboard = false
    @AppStorage(AppDebug.Key.fakeTrack) private var fakeTrack = false
    @AppStorage(AppDebug.Key.errors) private var errors = false
    @AppStorage(AppDebug.Key.predStaticBackground) private var predStatic = false
    @AppStorage(AppDebug.Key.trackGround) private var trackGround = false
    @AppStorage(AppDebug.Key.freeCamera) private var freeCamera = false

    var body: some View {
        if APP_DEBUG {
            Section {
                Group {
                    Toggle("Afficher les erreurs (bas gauche)", isOn: $errors)
                    Toggle("Performances (partout)", isOn: $performance)
                    #if DEBUG
                    Toggle("Journal des performances", isOn: $performanceLogs)
                    #endif
                    Toggle("Menu du bas ralenti ×10", isOn: $menuSlow)
                    Toggle("Débit réseau (console)", isOn: $network)
                    Toggle("Compteur de chargement du circuit", isOn: $loading)
                    Toggle("Pages pilote factices", isOn: $driverPages)
                    Toggle("Accueil : tableau de bord factice", isOn: $homeDashboard)
                    Toggle("Accueil : tracé synthétique", isOn: $fakeTrack)
                    Toggle("Prédictions : fond fixe (sinon animé)", isOn: $predStatic)
                    #if DEBUG
                    Toggle("3D : sol de piste réel (rouvrir le circuit)", isOn: $trackGround)
                    Toggle("3D : caméra libre sur les stands", isOn: $freeCamera)
                    #endif
                    PDebugActions()
                    HomeDebugSettings()
                }
            }
        }
    }
}
