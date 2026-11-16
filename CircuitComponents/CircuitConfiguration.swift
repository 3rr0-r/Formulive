// CircuitConfiguration.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

// ============================================================
// MARK: - SERVEUR : configuration globale dans FormuliveApp.swift
// AppServerConfig fournit l'adresse et les ports de tous les services.
// Set false for archive-only tests, or add Xcode launch arguments:
// -CircuitDisableOpenF1Fallback YES
nonisolated let CIRCUIT_ALLOW_OPENF1_FALLBACK = false
// Plusieurs essais avant de considérer une réponse archives comme indisponible.
nonisolated let CIRCUIT_ARCHIVE_REQUEST_ATTEMPTS = 5
// Les catalogues échoués reprennent tant que la vue est visible et active.
nonisolated let CIRCUIT_METADATA_RETRY_MAX_SECONDS: Double = 60

nonisolated enum CircuitDataPolicy {
    static var allowsOpenF1Fallback: Bool {
        CIRCUIT_ALLOW_OPENF1_FALLBACK && !UserDefaults.standard.bool(forKey: "CircuitDisableOpenF1Fallback")
    }
}

nonisolated enum CircuitSourceRoutingError: LocalizedError, Sendable {
    case sourceChanged
    case archivesOnly(String)
    var errorDescription: String? {
        switch self {
        case .sourceChanged: return CircuitL10n.text("Switching this session entirely to local OpenF1.")
        case .archivesOnly(let detail): return CircuitL10n.format("Archives unavailable; OpenF1 fallback disabled: %@", detail)
        }
    }
}


// Fond géographique exporté par BuildCircuitMaps.py (aucun accès réseau).
nonisolated let CIRCUIT_MAP_BACKGROUND_ENABLED = true
nonisolated let CIRCUIT_MAP_OPACITY: Double = 0.9
// Temps relatifs au début du dessin du circuit : fond de 25 % à 125 %.
nonisolated let CIRCUIT_MAP_REVEAL_START_TIME_FRACTION: Double = 0.25
nonisolated let CIRCUIT_MAP_COMPLETE_TIME_FRACTION: Double = 1.25
// Départs des routes proches -> éloignées ; plusieurs routes se tracent ensemble.
nonisolated let CIRCUIT_MAP_ROAD_STAGGER: Double = 0.25
// true permet de tester les calages ambigus, signalés needs_review par le script.
nonisolated let CIRCUIT_MAP_ALLOW_NEEDS_REVIEW = false
nonisolated let CIRCUIT_MAP_COLORS: [String: Color] = [
    "water": Color(red: 0.055, green: 0.13, blue: 0.18),
    "forest": Color(red: 0.045, green: 0.085, blue: 0.058),
    "green": Color(red: 0.078, green: 0.12, blue: 0.077),
    "agriculture": Color(red: 0.15, green: 0.13, blue: 0.075),
    "building": Color(white: 0.075),
    "road": Color(white: 0.14),
    "raceway": Color(white: 0.17),
    "other": Color(white: 0.025)
]

// Fond noir/gris animé en trame de points ; false revient au fond noir uni.
nonisolated let CIRCUIT_HALFTONE_BACKGROUND_ENABLED = false
// Taille des points : 1 = taille normale, 0.5 = plus petits, 1.5 = plus grands.
nonisolated let CIRCUIT_HALFTONE_DOT_SIZE: Double = 1.0
// Espacement entre les centres, en points à l'échelle de référence du circuit.
nonisolated let CIRCUIT_HALFTONE_DOT_SPACING: Double = 15.0
// Couleurs SwiftUI : Color(white: 0...1), .black, .gray ou Color(red:green:blue:).
nonisolated let CIRCUIT_HALFTONE_BACKGROUND_COLOR = Color(white: 0.012)
nonisolated let CIRCUIT_HALFTONE_DOT_COLOR = Color(white: 0.135)
// Vitesse : 0 = motif fixe, 0.5 = deux fois plus lent, 2 = deux fois plus rapide.
nonisolated let CIRCUIT_HALFTONE_SPEED: Double = 1.0
// Debug uniquement dans le code : afficher le compteur des minutes chargées.
nonisolated let CIRCUIT_DEBUG_LOADING = false
// Console Xcode : débit par réponse HTTP, uniquement dans les builds DEBUG.
nonisolated let CIRCUIT_DEBUG_NETWORK_SPEED = true
// true: cycle through every driver-information page, using labelled empty placeholders.
nonisolated let CIRCUIT_DEBUG_DRIVER_PAGES = false
// Display duration per information page, in real seconds (also used in debug mode).
nonisolated let CIRCUIT_DRIVER_PAGE_DURATION_SECONDS: Double = 30
// nil: bundled forecasts. StrategyServer: send the exact visible cursor, also
// when the session is live but the app shows it with a short data delay.
// Supported placeholders: {session_key}, {at}, {lap}, {driver_number}.
var CIRCUIT_STRATEGY_FORECAST_URL_TEMPLATE: String? {
    PrototypeArchiveMode.enabled ? nil : AppServerConfig.strategyForecastURLTemplate
}
nonisolated let CIRCUIT_STRATEGY_REFRESH_SECONDS: Double = 10

// Common completed laps used to compare the current tyre stints.
nonisolated let CIRCUIT_PACE_LAP_WINDOW = 5

// ============================================================
// MARK: - DISPLAY SETTINGS
// ============================================================

enum CircuitDisplaySettings {
    static let overviewInset: CGFloat = 24
}

// ============================================================
// MARK: - FILTERS
// ============================================================

enum CircuitOverlayFilter: String, CaseIterable, Identifiable, Hashable {
    case controlLine
    case sectors
    case corners
    case speedTrap
    case overtake
    case straightMode

    var id: String { rawValue }

    var title: String {
        switch self {
        case .controlLine: return "Control Line"
        case .sectors: return "Sectors"
        case .corners: return "Corners"
        case .speedTrap: return "Speed Trap"
        case .overtake: return "Overtake"
        case .straightMode: return "Straight Mode"
        }
    }

    var icon: String {
        switch self {
        case .controlLine: return "flag.checkered"
        case .sectors: return "square.split.3x1"
        case .corners: return "arrow.turn.down.right"
        case .speedTrap: return "speedometer"
        case .overtake: return "arrow.right.arrow.left"
        case .straightMode: return "road.lanes"
        }
    }
}

// ============================================================
// MARK: - JSON MODELS
// ============================================================

// Shared Canvas/RealityKit dimensions, expressed in UI points.
nonisolated struct CircuitStrokeWidths: Sendable, Equatable {
    let track: CGFloat
    let pit: CGFloat
    var sector: CGFloat { track / 1.05 }
    var straight: CGFloat { 3.2 }
}
nonisolated enum CircuitDrawingStyle {
    static let trackColor = Color(white: 0.82)
    static let pitColor = Color(white: 0.42)
    static func widths(magnification: CGFloat) -> CircuitStrokeWidths {
        CircuitStrokeWidths(track: max(4.725,5*magnification),pit: 3*magnification)
    }
}

nonisolated enum CircuitSceneTransition {
    static let handoffDuration: Double = 0.45
    static let reliefDuration: Double = 1.35
}

nonisolated enum Circuit3DBuildingStyle {
    static let brightness: CGFloat = 1.25
    static let trackOpacity: Float = 0.35 // 65% transparent.
}
