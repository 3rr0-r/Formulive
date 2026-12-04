import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeDriverMetricDetail: View {
    let metric: HomeDriverMetric
    let driver: HomeDriverArchive.Driver
    let archive: HomeDriverArchive
    let season: HomeDriverArchive.Season?
    let circuit: HomeDriverSportingHistory.Circuit?
    let duels: [HomeDriverSportingHistory.Duel]

    let panelDrag: HomePanelDrag
    let scrollDrag: HomePanelDrag
    @Binding var atTop: Bool
    let openDriver: (String) -> Void

    @State private var rows: [HomeDriverSportingHistory.RankedDriver]?

    var body: some View {
        if metric == .rank {
            HomeDriverChampionshipDetail(driver: driver, archive: archive, season: season,
                                         panelDrag: panelDrag, scrollDrag: scrollDrag, atTop: $atTop, openDriver: openDriver)
        } else {
            metricDetail
        }
    }

    private var metricDetail: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: metric.displayTitle).font(.headline)
                Text(verbatim: metric.explanation)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let circuit, metric == .circuit {
                    Text(verbatim: circuit.name).font(.headline)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .contentShape(Rectangle())
            .gesture(panelDrag)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if metric == .duels {
                        Text("Toutes les saisons communes").font(.headline)
                        ForEach(duels) { duel in
                            HomeDriverDuelRow(duel: duel, openDriver: openDriver)
                            Divider()
                        }
                    } else {
                        rankingContent
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y <= -geometry.contentInsets.top + 1
            } action: { _, top in
                atTop = top
            }
            .simultaneousGesture(scrollDrag)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            guard metric != .duels, rows == nil else { return }
            let results = await HomeDriverSportingHistory.ranking(metric, archive: archive, circuit: circuit?.id)
            if !Task.isCancelled { rows = results }
        }
    }

    @ViewBuilder
    private var rankingContent: some View {
        Text("Classement historique").font(.headline)
        if let rows {
            if rows.isEmpty {
                Text("Données comparables indisponibles.").foregroundStyle(.secondary)
            } else {
                if let own = rows.first(where: { $0.id == driver.id }) {
                    LabeledContent("Rang de \(driver.name)", value: "\(own.rank) / \(rows.count)")
                } else {
                    Text("Pas de rang pour \(driver.name).").foregroundStyle(.secondary)
                }
                HStack {
                    Text("Rang").frame(width: 39, alignment: .leading)
                    Text("Pilote")
                    Spacer()
                    Text(metric == .circuit ? "V · P · Pts" : "Valeur")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                ForEach(rows) { row in
                    HStack {
                        rankLabel(row.rank)
                            .frame(width: 39, alignment: .leading)
                        driverName(row.name, id: row.id)
                        Spacer(minLength: 6)
                        Text(verbatim: row.display).monospacedDigit()
                    }
                    .font(.subheadline)
                    .padding(.vertical, 4)
                    Divider()
                }
            }
        } else {
            ProgressView()
        }
    }

    private func driverName(_ name: String, id: String) -> some View {
        Button { openDriver(id) } label: {
            Text(verbatim: name).fontWeight(id == driver.id ? .bold : .regular)
        }
        .buttonStyle(.plain)
        .disabled(id == driver.id)
    }

    @ViewBuilder
    private func rankLabel(_ rank: Int) -> some View {
        if (1...3).contains(rank) {
            let colour: Color = rank == 1 ? .yellow : rank == 2 ? Color(white: 0.80)
                : Color(red: 0.85, green: 0.55, blue: 0.32)
            Image(systemName: "trophy.fill")
                .foregroundStyle(colour)
                .accessibilityLabel("Rang \(rank)")
        } else {
            Text(rank.formatted()).monospacedDigit()
        }
    }
}

struct HomeDriverChampionshipDetail: View {
    let driver: HomeDriverArchive.Driver
    let archive: HomeDriverArchive
    let season: HomeDriverArchive.Season?
    let panelDrag: HomePanelDrag
    let scrollDrag: HomePanelDrag
    @Binding var atTop: Bool
    let openDriver: (String) -> Void

    @State private var results: [Result] = []
    @State private var availablePositions: [Int] = []
    @State private var position = 1
    @State private var fourthPosition = 4

    private struct Result: Identifiable {
        let driverID: String
        let name: String
        let counts: [Int: Int]
        var id: String { driverID }

        func count(at rank: Int) -> Int { counts[rank, default: 0] }
    }

    private var columns: [Int] { [1, 2, 3, fourthPosition] }

    var body: some View {
        let rows = results.filter { $0.count(at: position) > 0 }.sorted { lhs, rhs in
            let left = lhs.count(at: position), right = rhs.count(at: position)
            if left != right { return left > right }
            return (lhs.name, lhs.id) < (rhs.name, rhs.id)
        }
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Classement du championnat").font(.headline)
                Text("Nombre de saisons terminées à chaque position")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            .contentShape(Rectangle())
            .gesture(panelDrag)

            GeometryReader { geometry in
                let columnWidth = floor(geometry.size.width * 0.155)
                VStack(spacing: 4) {
                    HStack(spacing: 0) {
                        Text("Pilote")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(1...3, id: \.self) { rank in
                            Button {
                                select(rank)
                            } label: {
                                positionLabel(rank)
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(position == rank ? .isSelected : [])
                            .frame(width: columnWidth)
                        }
                        fourthColumn.frame(width: columnWidth)
                    }

                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(rows) { result in
                                resultRow(result, columnWidth: columnWidth)
                                Divider()
                            }
                            if rows.isEmpty {
                                Text("Aucun pilote à cette position.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.bottom, 8)
                    }
                    .id(position)
                    .onScrollGeometryChange(for: Bool.self) { geometry in
                        geometry.contentOffset.y <= -geometry.contentInsets.top + 1
                    } action: { _, top in
                        atTop = top
                    }
                    .simultaneousGesture(scrollDrag)
                }
            }
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { loadStandings() }
    }

    private func resultRow(_ result: Result, columnWidth: CGFloat) -> some View {
        return HStack(spacing: 0) {
            driverName(result.name, id: result.id)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(columns, id: \.self) { rank in
                let count = result.count(at: rank)
                Text(count.formatted())
                    .monospacedDigit()
                    .foregroundStyle(count == 0 ? Color.secondary : Color.primary)
                    .frame(width: columnWidth)
                    .accessibilityLabel("P\(rank), \(count) saisons")
            }
        }
        .font(.subheadline)
        .padding(.vertical, 6)
    }

    private func driverName(_ name: String, id: String) -> some View {
        Button { openDriver(id) } label: {
            Text(verbatim: name).fontWeight(id == driver.id ? .bold : .regular)
        }
        .buttonStyle(.plain)
        .disabled(id == driver.id)
    }

    @ViewBuilder
    private var fourthColumn: some View {
        if position == fourthPosition {
            Menu {
                ForEach(availablePositions.filter { $0 >= 4 }, id: \.self) { rank in
                    Button {
                        fourthPosition = rank
                        select(rank)
                    } label: {
                        if rank == fourthPosition { Label("P\(rank)", systemImage: "checkmark") }
                        else { Text("P\(rank)") }
                    }
                }
            } label: {
                positionLabel(fourthPosition)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Changer la quatrième position affichée")
            .accessibilityAddTraits(.isSelected)
        } else {
            Button { select(fourthPosition) } label: {
                positionLabel(fourthPosition)
            }
            .buttonStyle(.plain)
        }
    }

    private func positionLabel(_ rank: Int) -> some View {
        HStack(spacing: 3) {
            Text("P\(rank)").monospacedDigit().fontWeight(.semibold)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Image(systemName: "chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .opacity(position == rank ? 1 : 0)
                .accessibilityHidden(true)
        }
        .font(.subheadline)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(positionBackground(rank), in: RoundedRectangle(cornerRadius: 12))
        .contentShape(RoundedRectangle(cornerRadius: 12))
    }

    private func positionBackground(_ rank: Int) -> Color {
        .white.opacity(position == rank ? 0.15 : 0.05)
    }

    private func select(_ rank: Int) {
        guard rank != position else { return }
        HomeHaptics.selection()
        atTop = true
        position = rank
    }

    private func loadStandings() {
        guard results.isEmpty else { return }
        var ranks = Set<Int>()
        // Current-year standings may still be provisional in the bundled archive.
        let currentYear = Calendar.current.component(.year, from: .now)
        results = archive.drivers.compactMap { driver in
            var counts: [Int: Int] = [:]
            for season in driver.seasons where season.totalRaceStarts > 0 && season.year < currentYear {
                guard let rank = championshipPosition(season) else { continue }
                counts[rank, default: 0] += 1
            }
            guard !counts.isEmpty else { return nil }
            ranks.formUnion(counts.keys)
            return Result(driverID: driver.id, name: driver.name, counts: counts)
        }
        availablePositions = ranks.sorted()
        let initial = season.flatMap(championshipPosition) ?? driver.bestChampionshipPosition ?? 1
        if initial >= 4 { fourthPosition = initial }
        position = initial
    }

    private func championshipPosition(_ season: HomeDriverArchive.Season) -> Int? {
        guard let text = season.positionText, let rank = Int(text), rank > 0 else { return nil }
        return rank
    }
}

nonisolated enum HomeDriverMetric: String, Identifiable, CaseIterable, Sendable {
    case titles = "Titres mondiaux"
    case seasons = "Saisons disputées"
    case rank = "Classement"
    case standings = "Points au championnat"
    case starts = "Départs"
    case wins = "Victoires"
    case podiums = "Podiums"
    case poles = "Poles"
    case fastest = "Meilleurs tours"
    case slams = "Grands chelems"
    case points = "Points marqués"
    case modern = "Points · barème 2026"
    case winRate = "Taux de victoire"
    case podiumRate = "Taux de podium"
    case poleRate = "Taux de pole"
    case pointsRate = "Points par départ"
    case laps = "Tours parcourus"
    case sprints = "Départs en sprint"
    case sprintWins = "Victoires en sprint"
    case driverOfDay = "Pilote du jour"
    case retirements = "Abandons"
    case scoringFinishes = "Arrivées dans les points"
    case averageGrid = "Grille moyenne"
    case averageFinish = "Arrivée moyenne"
    case gains = "Places gagnées"
    case finishRate = "Taux d’arrivée classée"
    case scoringRate = "Taux d’arrivées dans les points"
    case poleConversion = "Victoires depuis la pole"
    case circuit = "Meilleur circuit"
    case duels = "Face aux coéquipiers"

    var id: String { rawValue }
    var displayTitle: String { self == .duels ? "Face à face" : rawValue }

    var icon: String {
        switch self {
        case .titles, .wins, .winRate: "trophy"
        case .rank, .podiums, .podiumRate: "medal"
        case .poles, .poleRate: "timer"
        case .fastest: "stopwatch"
        case .points, .pointsRate, .standings: "chart.bar"
        case .modern: "sum"
        case .seasons: "calendar"
        case .slams: "star"
        case .sprints, .sprintWins: "bolt"
        case .driverOfDay: "hand.thumbsup"
        case .retirements: "exclamationmark.circle"
        case .scoringFinishes: "checkmark.circle"
        case .averageGrid, .gains: "arrow.up.right"
        case .duels: "person.2"
        default: "flag.checkered"
        }
    }

    var ascending: Bool { [.rank, .averageGrid, .averageFinish].contains(self) }

    var highlightsVersusBest: Bool {
        switch self {
        case .seasons, .starts, .laps, .sprints, .retirements: return false
        default: return true
        }
    }

    var needsResults: Bool {
        [.retirements, .scoringFinishes, .averageGrid, .averageFinish, .gains, .circuit,
         .finishRate, .scoringRate, .poleConversion].contains(self)
    }

    var explanation: String {
        switch self {
        case .titles: "Nombre de championnats du monde des pilotes remportés. En vue annuelle, le total va jusqu’à la fin de la saison affichée."
        case .seasons: "Saisons avec au moins un départ en Grand Prix. En vue annuelle, le total s’arrête à la saison affichée."
        case .rank: "Meilleure position au classement des pilotes sur l’ensemble de la carrière. La carte annuelle affiche le classement de la saison."
        case .standings: "Points officiellement retenus au championnat, y compris les règles historiques de décompte."
        case .starts: "Grands Prix dont le pilote a pris le départ."
        case .wins: "Courses de Grand Prix remportées."
        case .podiums: "Courses de Grand Prix terminées dans les trois premières positions."
        case .poles: "Poles enregistrées dans les archives de Formule 1."
        case .fastest: "Meilleurs tours officiels réalisés en course."
        case .slams: "Grands Prix où le pilote a signé la pole et le meilleur tour, gagné et mené chaque tour."
        case .points: "Points marqués au barème de l’époque, sprints compris. Les barèmes varient selon les saisons."
        case .modern: "Résultats historiques recalculés avec le barème 2026."
        case .winRate: "Victoires divisées par le nombre de départs en Grand Prix."
        case .podiumRate: "Podiums divisés par le nombre de départs en Grand Prix."
        case .poleRate: "Poles divisées par le nombre de départs en Grand Prix."
        case .pointsRate: "Points marqués au barème de l’époque, sprints compris, divisés par les départs en Grand Prix."
        case .laps: "Tours parcourus en course d’après les résultats archivés."
        case .sprints: "Sprints dont le pilote a pris le départ."
        case .sprintWins: "Sprints remportés."
        case .driverOfDay: "Distinctions de pilote du jour recensées dans les archives."
        case .retirements: "Départs suivis d’un abandon documenté dans les résultats de course. Le classement commence par le plus grand nombre."
        case .scoringFinishes: "Courses terminées et classées avec au moins une fraction de point marquée en course."
        case .averageGrid: "Moyenne des positions de départ renseignées. La position moyenne la plus basse est classée première."
        case .averageFinish: "Moyenne des positions d’arrivée classées. La position moyenne la plus basse est classée première."
        case .gains: "Somme des places gagnées ou perdues entre la grille et l’arrivée, lorsque ces deux positions sont renseignées."
        case .finishRate: "Arrivées classées divisées par le nombre de départs renseignés."
        case .scoringRate: "Arrivées classées avec des points en course, divisées par les départs renseignés."
        case .poleConversion: "Nombre de courses remportées après avoir pris le départ en première position."
        case .circuit: "Meilleur circuit du pilote par victoires, puis podiums et points. Le tableau compare les pilotes sur ce circuit, toutes saisons confondues."
        case .duels: "Comparaison directe avec chaque coéquipier, toutes saisons communes confondues. Le score compte les manches où les deux pilotes sont classés. Le nombre en rouge indique qui a terminé devant le plus souvent."
        }
    }

    func value(_ driver: HomeDriverArchive.Driver, season: HomeDriverArchive.Season? = nil) -> Double? {
        let starts = Double(season?.totalRaceStarts ?? driver.totalRaceStarts)
        let wins = Double(season?.totalRaceWins ?? driver.totalRaceWins)
        let podiums = Double(season?.totalPodiums ?? driver.totalPodiums)
        let poles = Double(season?.totalPolePositions ?? driver.totalPolePositions)
        let points = season?.totalPoints ?? driver.totalPoints
        switch self {
        case .titles, .seasons: return value(driver, through: season?.year)
        case .rank:
            if let season { return season.positionText.flatMap { Double($0) } }
            return driver.bestChampionshipPosition.map { Double($0) }
        case .standings: return season == nil ? driver.totalChampionshipPoints : season?.championshipPoints
        case .starts: return starts
        case .wins: return wins
        case .podiums: return podiums
        case .poles: return poles
        case .fastest: return Double(season?.totalFastestLaps ?? driver.totalFastestLaps)
        case .slams: return Double(season?.totalGrandSlams ?? driver.totalGrandSlams)
        case .points: return points
        case .modern: return season?.modernPoints ?? driver.modernPoints
        case .winRate: return starts > 0 ? wins / starts : nil
        case .podiumRate: return starts > 0 ? podiums / starts : nil
        case .poleRate: return starts > 0 ? poles / starts : nil
        case .pointsRate: return starts > 0 ? points / starts : nil
        case .laps: return Double(season?.totalRaceLaps ?? driver.totalRaceLaps)
        case .sprints: return Double(season?.totalSprintRaceStarts ?? driver.totalSprintRaceStarts)
        case .sprintWins: return Double(season?.totalSprintRaceWins ?? driver.totalSprintRaceWins)
        case .driverOfDay: return Double(season?.totalDriverOfTheDay ?? driver.totalDriverOfTheDay)
        default: return nil
        }
    }

    var isCareerCumulative: Bool { self == .titles || self == .seasons }

    func value(_ driver: HomeDriverArchive.Driver, through year: Int?) -> Double {
        if self == .titles, year == nil { return Double(driver.totalChampionshipWins) }
        return Double(driver.seasons.filter { season in
            (year.map { season.year <= $0 } ?? true)
                && (self == .titles ? season.championshipWon : season.totalRaceStarts > 0)
        }.count)
    }

    func value(_ driver: HomeDriverArchive.Driver, years: Set<Int>) -> Double? {
        let seasons = driver.seasons.filter { years.contains($0.year) && $0.totalRaceStarts > 0 }
        guard !seasons.isEmpty else { return nil }
        switch self {
        case .seasons:
            return Double(seasons.count)
        case .titles:
            return Double(seasons.filter(\.championshipWon).count)
        case .rank:
            return seasons.compactMap { value(driver, season: $0) }.min()
        case .winRate, .podiumRate, .poleRate, .pointsRate:
            let counts: HomeDriverMetric
            switch self {
            case .winRate: counts = .wins
            case .podiumRate: counts = .podiums
            case .poleRate: counts = .poles
            default: counts = .points
            }
            let total = seasons.compactMap { counts.value(driver, season: $0) }.reduce(0, +)
            let starts = seasons.reduce(0) { $0 + $1.totalRaceStarts }
            return total / Double(starts)
        default:
            let values = seasons.compactMap { value(driver, season: $0) }
            return values.isEmpty ? nil : values.reduce(0, +)
        }
    }

    var rollingStep: Double {
        switch self {
        case .winRate, .podiumRate, .poleRate, .finishRate, .scoringRate: return 0.001
        case .averageGrid, .averageFinish: return 0.1
        case .points, .standings, .modern, .pointsRate: return 0.01
        default: return 1
        }
    }

    func formatted(_ value: Double?) -> String {
        guard let value else { return "—" }
        switch self {
        case .rank: return "P\(Int(value))"
        case .winRate, .podiumRate, .poleRate, .finishRate, .scoringRate:
            return value.formatted(.percent.precision(.fractionLength(0...1)))
        case .gains: return value.formatted(.number.sign(strategy: .always()))
        case .averageGrid, .averageFinish:
            return value.formatted(.number.precision(.fractionLength(0...1)))
        case .circuit: return value.formatted(.number.precision(.fractionLength(0...2)))
        default: return value.formatted(.number.precision(.fractionLength(0...2)))
        }
    }
}
