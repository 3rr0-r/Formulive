import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

enum HomeDriverGraph: String, CaseIterable, Sendable {
    case points = "Évolution des points"
    case wins = "Victoires"
    case podiums = "Podiums"
    case poles = "Poles / positions sur la grille"
    case finishes = "Positions à l’arrivée"
    case gains = "Places gagnées"
    case reliability = "Abandons"
    case championship = "Classement au championnat"
    case starts = "Départs par saison"
    case pace = "Médiane des tours · LiveTiming"
    case pit = "Temps d’arrêt · LiveTiming"

    var usesLiveTiming: Bool { self == .pace || self == .pit }
    var alwaysBySeason: Bool { self == .championship || self == .starts }

    var seasonResultMetric: HomeDriverMetric? {
        switch self {
        case .finishes: return .averageFinish
        case .gains: return .gains
        case .reliability: return .retirements
        default: return nil
        }
    }

    func seasonValue(_ season: HomeDriverArchive.Season, history: HomeDriverSportingHistory?) -> Double? {
        switch self {
        case .points: return season.totalPoints
        case .starts: return Double(season.totalRaceStarts)
        case .championship: return season.positionText.flatMap(Double.init)
        case .wins: return Double(season.totalRaceWins)
        case .podiums: return Double(season.totalPodiums)
        case .poles: return Double(season.totalPolePositions)
        default: return seasonResultMetric.flatMap { history?.numeric($0, year: season.year) }
        }
    }

    func raceValue(_ entry: HomeDriverArchive.Participation) -> Double? {
        let race = entry.sessions[.race]?.first(where: HomeDriverSportingHistory.isStart)
        let finish = HomeDriverSportingHistory.versusRank(entry, session: .race)
        let grid = entry.sessions[.grid]?.compactMap(\.positionNumber).filter { $0 > 0 }.min()
        switch self {
        case .points:
            let results = (entry.sessions[.race] ?? []) + (entry.sessions[.sprint] ?? [])
            return results.contains(where: HomeDriverSportingHistory.isStart)
                ? results.reduce(0) { $0 + ($1.points ?? 0) } : nil
        case .wins: return race.map { _ in finish == 1 ? 1 : 0 }
        case .podiums: return race.map { _ in (finish ?? Int.max) <= 3 ? 1 : 0 }
        case .poles: return grid.map { Double($0) }
        case .finishes: return finish.map { Double($0) }
        case .gains:
            guard let grid, let finish else { return nil }
            return Double(grid - finish)
        case .reliability: return race.map { finish == nil && ($0.positionText == "DNF" || $0.reasonRetired != nil) ? 1 : 0 }
        default: return nil
        }
    }
}

enum HomeDriverTelemetryCard: String, CaseIterable, Sendable {
    case bestStop = "Arrêt le plus rapide"
    case medianStop = "Arrêt médian"
    case bestLap = "Meilleur tour en course"
    case medianLap = "Meilleure médiane en course"

    var usesStops: Bool { self == .bestStop || self == .medianStop }
}

struct HomeDriverWidget: Codable, Identifiable, Sendable {
    let id: String
    var width: Int
    var height: Int
    var halfRows: Int?
    var anchor: HomeDriverDashboardAnchor?
    var opponents: [String: [String]]?
    var versusEnabled: [String: Bool]?
    var instanceID: String?
    var commonYearsOnly: [String: Bool]?

    var key: String { instanceID ?? id }

    init(id: String, width: Int? = nil, height: Int? = nil) {
        self.id = id
        self.width = width ?? Self.minimumWidth(id)
        self.height = height ?? Self.minimumHeight(id)
    }

    init(_ metric: HomeDriverMetric) { self.init(id: "metric:" + metric.rawValue) }

    var metric: HomeDriverMetric? { id.hasPrefix("metric:") ? HomeDriverMetric(rawValue: String(id.dropFirst(7))) : nil }
    var graph: HomeDriverGraph? { id.hasPrefix("graph:") ? HomeDriverGraph(rawValue: String(id.dropFirst(6))) : nil }
    var telemetry: HomeDriverTelemetryCard? {
        id.hasPrefix("telemetry:") ? HomeDriverTelemetryCard(rawValue: String(id.dropFirst(10))) : nil
    }
    var requiresLiveTiming: Bool { telemetry != nil || graph?.usesLiveTiming == true }
    var supportsVersus: Bool { metric != nil || graph != nil || telemetry != nil || id == "races" }
    var title: String { metric?.displayTitle ?? graph?.rawValue ?? telemetry?.rawValue ?? "Grands Prix" }
    var span: Int { max(Self.minimumWidth(id), (1...6).contains(width) ? width : 6) }
    var heightUnits: Int { min(8, max(Self.minimumHeight(id) * 2, halfRows ?? (min(4, max(1, height)) * 2))) }

    /// Duo ouvert : tuiles étroites (1/6, 5/6 de la largeur) en plus des formes du téléphone.
    /// shortcut: drapeau global posé par MainTabView (le modèle n'a pas accès à l'environnement) ; à passer en paramètre si un autre écran large apparaît.
    nonisolated(unsafe) static var compactShapes = false
    static var spans: [Int] { compactShapes ? [1, 2, 3, 4, 5, 6] : [2, 3, 4, 6] }
    static func minimumWidth(_ id: String) -> Int {
        if id == "team:roster" || id == "races" || id == "metric:" + HomeDriverMetric.duels.rawValue { return 6 }
        if id.hasPrefix("team:graph") || id == "team:circuit" || id == "team:affiliations" || id.hasPrefix("graph:") || id == "metric:" + HomeDriverMetric.circuit.rawValue { return 3 }
        return compactShapes ? 1 : 2
    }

    static func minimumHeight(_ id: String) -> Int {
        if id.hasPrefix("team:graph") || id == "team:circuit" || id == "team:roster" || id.hasPrefix("graph:") || id == "races" || id == "metric:" + HomeDriverMetric.circuit.rawValue
            || id == "metric:" + HomeDriverMetric.duels.rawValue { return 2 }
        return 1
    }

    static let catalogue = HomeDriverMetric.allCases.map { Self($0) }
        + HomeDriverGraph.allCases.map { Self(id: "graph:" + $0.rawValue) }
        + HomeDriverTelemetryCard.allCases.map { Self(id: "telemetry:" + $0.rawValue) }
        + [Self(id: "races")]

    static let defaults: [Self] = {
        let rows: [[HomeDriverMetric]] = [
            [.titles, .seasons, .rank], [.starts, .wins, .podiums], [.poles, .fastest, .slams],
            [.points, .standings, .modern], [.winRate, .podiumRate, .poleRate], [.pointsRate, .laps],
            [.sprints, .sprintWins, .driverOfDay], [.circuit], [.retirements, .scoringFinishes],
            [.averageGrid, .averageFinish, .gains], [.duels]
        ]
        return [Self(id: "graph:" + HomeDriverGraph.points.rawValue, width: 6)] + rows.flatMap { row in
            row.map { Self(id: "metric:" + $0.rawValue, width: 6 / row.count) }
        } + [Self(id: "races")]
    }()
}

struct HomeDriverVersusStyle: Equatable {
    let colour: Color
    var dash: [CGFloat] = []
}

struct HomeChartInspectionGesture: ViewModifier {
    let update: (CGFloat) -> Void
    let finish: () -> Void

    func body(content: Content) -> some View {
        content
            .gesture(HomeChartHorizontalPan(update: update, finish: finish))
            .simultaneousGesture(SpatialTapGesture().onEnded { value in
                update(value.location.x)
                finish()
            })
    }
}

struct HomeChartHorizontalPan: UIGestureRecognizerRepresentable {
    let update: (CGFloat) -> Void
    let finish: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            update(context.converter.location(in: .local).x)
        case .ended, .cancelled:
            finish()
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let travel = pan.translation(in: pan.view)
            return abs(travel.x) > abs(travel.y)
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let scroll = otherGestureRecognizer.view as? UIScrollView else { return false }
            return otherGestureRecognizer === scroll.panGestureRecognizer
        }
    }
}

enum HomeProfileChartAxis {
    // Keep the axis inside the viewport through the scroll mask and the graph animation.
    static let ordinateWidth: CGFloat = 46

    struct YearTick {
        let year: Int
        let fraction: CGFloat
    }

    static func yearTicks(_ labels: [String], width: CGFloat, spacing: CGFloat) -> [YearTick] {
        let years = labels.compactMap { Int($0) }
        guard years.count == labels.count, let first = years.first, let last = years.last else { return [] }
        if years.count == 1 { return [YearTick(year: first, fraction: 0.5)] }
        guard last > first, zip(years, years.dropFirst()).allSatisfy({ $0.0 < $0.1 }) else { return [] }
        let end = CGFloat(years.count - 1)
        let minGap = max(1, spacing)
        let intervals = max(1, Int(width / minGap))
        let minimumStep = max(1, (last - first + intervals - 1) / intervals)
        for step in minimumStep...(last - first) {
            var high = 1
            var ticks: [YearTick] = []
            for year in stride(from: first, through: last, by: step) {
                while years[high] < year { high += 1 }
                let offset = CGFloat(year - years[high - 1]) / CGFloat(years[high] - years[high - 1])
                let fraction = (CGFloat(high - 1) + offset) / end
                ticks.append(YearTick(year: year, fraction: fraction))
            }
            if zip(ticks, ticks.dropFirst()).allSatisfy({ ($0.1.fraction - $0.0.fraction) * width >= minGap - 0.01 }) {
                return ticks
            }
        }
        return [YearTick(year: first, fraction: 0)]
    }

    static func fittedLabel(_ label: String, in context: GraphicsContext, size: CGSize,
                            fontSize: CGFloat, maxWidth: CGFloat,
                            monospaced: Bool = false) -> GraphicsContext.ResolvedText {
        func resolve(at pointSize: CGFloat) -> GraphicsContext.ResolvedText {
            let font = Font.system(size: pointSize)
            return context.resolve(Text(verbatim: label).font(monospaced ? font.monospaced() : font)
                .foregroundColor(.secondary))
        }
        let resolved = resolve(at: fontSize)
        let width = resolved.measure(in: size).width
        guard width > maxWidth else { return resolved }
        return resolve(at: fontSize * maxWidth / width)
    }

    static func flag(_ label: String, in context: GraphicsContext, size: CGSize,
                     slotWidth: CGFloat) -> GraphicsContext.ResolvedText {
        let fontSize = min(14, max(1, slotWidth - 1))
        return fittedLabel(label, in: context, size: size, fontSize: fontSize,
                           maxWidth: max(1, slotWidth - 1))
    }
}
