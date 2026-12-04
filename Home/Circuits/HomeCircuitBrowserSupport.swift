import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

// MARK: - Calendrier des circuits

nonisolated struct FormuliveHomeCircuit: Identifiable, Codable, Equatable, Sendable {
    nonisolated struct Information: Identifiable, Codable, Equatable, Sendable {
        let id: String
        let label: String
        let value: String
    }

    let id: String
    let title: String
    let subtitle: String
    let shortCode: String
    let points: [CGPoint]
    var information: [Information] = []
    var startsAt: Date?
    var endsAt: Date?
    var countryCode: String?
    var fiaDocumentFolder: String?

    var hasData: Bool {
        points.count > 1 && (startsAt.map { $0 <= Date() } ?? true)
    }

    var dateLabel: String? {
        guard let startsAt else { return nil }
        let format = Date.FormatStyle().day().month(.abbreviated)
        guard let endsAt, !Calendar.current.isDate(startsAt, inSameDayAs: endsAt) else {
            return startsAt.formatted(format)
        }
        return "\(startsAt.formatted(format)) – \(endsAt.formatted(format))"
    }
}

nonisolated struct HomeCircuitListSnap: ScrollTargetBehavior {
    static let pitch: CGFloat = 72
    let count: Int
    /// Espace ajouté sous la première ligne (favori mis en tête) : les lignes suivantes sont décalées d'autant.
    var gap: CGFloat = 0

    /// Position fractionnaire dans la liste (0 = première ligne) pour un décalage de défilement.
    static func position(_ offset: CGFloat, gap: CGFloat) -> CGFloat {
        offset <= pitch ? offset / pitch : 1 + max(0, offset - pitch - gap) / pitch
    }

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard count > 0 else { return }
        let y = target.rect.minY
        let index = (Self.position(y, gap: gap)).rounded()
        let clamped = min(max(0, index), CGFloat(max(0, count - 1)))
        target.rect.origin.y = clamped * Self.pitch + (clamped >= 1 ? gap : 0)
    }
}

struct HomeLapChartEntrance {
    var axes: Date?
    var legend: Date?
    var sessionKey: Int?
    var traces: Date?
    var performance: Date?
    var tyres: Date?
}

enum HomeCircuitDetailPage: Int, CaseIterable, Hashable {
    case results, lapTimes, performance, tyreEvolution, trackPositions, decisions

    var usesCompactPreview: Bool { self != .results && self != .decisions }

    var title: LocalizedStringKey {
        switch self {
        case .results: "Résultats"
        case .decisions: "Décisions FIA"
        case .lapTimes: "Chronos par pilote"
        case .performance: "Comparatif des performances"
        case .tyreEvolution: "Évolution des gommes"
        case .trackPositions: "Positions en piste"
        }
    }

    var icon: String {
        switch self {
        case .results: "list.number"
        case .decisions: "flag.checkered"
        case .lapTimes: "stopwatch"
        case .performance: "chart.bar.xaxis"
        case .tyreEvolution: "circle.dotted"
        case .trackPositions: "arrow.up.arrow.down"
        }
    }
}

struct HomeCircuitPagePickerMetrics: DynamicProperty {
    @Environment(\.appBottomMenuTrailingSpace) private var menuTrailingSpace
    @Environment(\.appBottomControlsOffset) private var menuControlsOffset

    private let clearance: CGFloat = 2
    private let preferredHeight: CGFloat = 24

    var centerInset: CGFloat {
        guard menuTrailingSpace > 8 else { return 16 }
        // MainTabView reserves the collapsed diameter plus its 8-point gap.
        let menuRadius = (menuTrailingSpace - 8) / 2
        return max(7, 16 + menuRadius - menuControlsOffset)
    }

    var height: CGFloat { min(preferredHeight, 2 * (centerInset - clearance)) }
    var compactCenterInset: CGFloat { max(centerInset, height + clearance) }
    var controlsBottomInset: CGFloat { compactCenterInset + height + 3 }
}

struct HomeCircuitFooterClearance: ViewModifier {
    private var picker = HomeCircuitPagePickerMetrics()

    func body(content: Content) -> some View {
        content.padding(.bottom, picker.controlsBottomInset)
    }
}

/// Fond d'une carte de Grand Prix, au format de la carte principale de l'accueil : dégradé aux couleurs du pays,
/// paysage et cannelures de verre. Translucide : le fond de la page reste visible à travers.
struct HomeCircuitCardBackdrop: View {
    let circuit: FormuliveHomeCircuit
    let radius: CGFloat

    var body: some View {
        let theme = HomeCountryTheme.theme(iso: circuit.countryCode)
        ZStack {
            LinearGradient(colors: [theme.primary.opacity(0.5), theme.secondary.opacity(0.42)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            HomeLandscape(code: theme.code, location: circuit.subtitle, tint: theme.secondary)
                .opacity(0.45)
        }
        .opacity(circuit.hasData ? 1 : 0.5)
        .clipShape(RoundedRectangle(cornerRadius: radius))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
