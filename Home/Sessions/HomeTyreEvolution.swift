import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeTyreEvolutionCard: View {
    typealias Archive = HomeSessionArchive

    nonisolated struct Dataset: Sendable {
        let session: Archive.Session
        let data: Archive.LapTimeChartData
    }

    let loading: Bool
    @Binding var cache: Cache
    @Binding var entrance: HomeLapChartEntrance

    struct Load: Equatable {
        let sessions: [Int]
        let attempt: Int
    }

    struct Cache {
        var datasets: [Dataset] = []
        var completed: Load?
        var missing: [String] = []
        var attempt = 0
        var adjustsPace = true
        var selectedDriver: Int?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !cache.missing.isEmpty && !loading {
                HStack {
                    Text("Sessions indisponibles · " + cache.missing.joined(separator: ", "))
                        .font(.caption2).foregroundStyle(.secondary)
                    Button("Réessayer") {
                        HomeHaptics.selection()
                        cache.attempt += 1
                    }.font(.caption2)
                }
            }
            if cache.datasets.contains(where: { !$0.data.raceControlAvailable }) {
                Text("Drapeaux indisponibles pour certaines sessions.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            HomeTyreEvolutionView(datasets: cache.datasets, loading: loading, entrance: $entrance,
                                  adjustsPace: $cache.adjustsPace, selectedDriver: $cache.selectedDriver)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    static func load(_ requested: [Archive.Session], serverURL server: URL) async -> [Dataset] {
        let loaded = await withTaskGroup(of: Dataset?.self, returning: [Dataset].self) { group in
            for session in requested {
                group.addTask {
                    guard let data = try? await Archive.lapTimes(for: session, serverURL: server,
                                                                 onDrivers: { _ in }) else { return nil }
                    return Dataset(session: session, data: data)
                }
            }
            var results: [Dataset] = []
            for await dataset in group {
                if let dataset { results.append(dataset) }
            }
            return results.sorted { $0.session.dateStart < $1.session.dateStart }
        }
        return loaded
    }
}

struct HomeTyreEvolutionView: View {
    typealias LapSeries = HomeSessionArchive.LapTimeSeries

    let datasets: [HomeTyreEvolutionCard.Dataset]
    let loading: Bool
    @Binding var entrance: HomeLapChartEntrance

    private var session: HomeSessionArchive.Session? { datasets.first?.session }

    private var series: [LapSeries] {
        let drivers = datasets.flatMap { $0.data.series }
        return Dictionary(grouping: drivers, by: \.id).values.compactMap { entries -> LapSeries? in
            guard let driver = entries.first else { return nil }
            return LapSeries(id: driver.id, driver: entries.compactMap(\.driver).first,
                             points: entries.flatMap(\.points))
        }
    }

    @Binding var adjustsPace: Bool
    @Binding var selectedDriver: Int?

    private struct Sample {
        let session: Int
        let driver: Int
        let compound: String
        let age: Int
        let absoluteLap: Int
        let minute: Double
        let duration: Double
    }

    private struct SessionGroup: Hashable {
        let session: Int
        let group: Int
    }

    private struct TyreAgeGroup: Hashable {
        let compound: String
        let band: Int
    }

    private var fuelGainPerLap: Double {
        guard let session, session.usesFinishOrder else { return 0 }
        let year = session.year ?? Int(session.dateStart.prefix(4)) ?? 2026
        // Repères de 100 kg (ancienne génération) et 70 kg (2026) sur 60 tours,
        // pour une sensibilité à la masse d'environ 0,03 s/kg.
        return year >= 2026 ? 0.035 : 0.050
    }

    var body: some View {
        let trends = tyreTrends()
        let deltas = trends.flatMap { trace in
            trace.points.map(\.value) + (trace.trend?.extrema ?? [])
        }
        let lower = min(0, deltas.min() ?? 0)
        let upper = max(0, deltas.max() ?? 0)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Évolution des gommes")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    HomeHaptics.selection()
                    adjustsPace.toggle()
                } label: {
                    Text(adjustsPace ? "Ajusté" : "Brut")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .modifier(HomeGlass(radius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(adjustsPace ? "Afficher les chronos bruts" : "Afficher les chronos ajustés")
            }
            let step = upper - lower > 4 ? 1.0 : 0.5
            let lowTick = floor(lower / step) * step
            let highTick = max(lowTick + step, ceil(upper / step) * step)
            let ticks = trends.isEmpty ? [-1.0, -0.5, 0, 0.5, 1]
                : Array(stride(from: lowTick, through: highTick, by: step))
            HomeLapTrendChart(series: trends, firstLap: 1, verticalTicks: ticks,
                              axisTitle: "Tour relatif dans le relais", zeroLine: 0,
                              lapTickInterval: 5, legendBelow: true, animatesEntrance: true,
                              animationStart: entrance.tyres, loading: loading && datasets.isEmpty) { value in
                abs(value) < 0.001 ? "0,0 s" : String(format: "%+.1f s", value)
            }
            driverMenu
                .modifier(HomeTyreEntry(start: entrance.tyres, delay: 0.04, offset: CGSize(width: 0, height: 18)))
                .modifier(HomeCircuitFooterClearance())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task {
            if entrance.tyres == nil { entrance.tyres = .now }
        }
    }

    private var driverMenu: some View {
        let drivers = series.filter { !$0.points.isEmpty }.sorted { $0.code < $1.code }
        let label = drivers.first { $0.id == selectedDriver }?.code ?? "Tous les pilotes"
        return Menu {
            Picker("Pilote", selection: $selectedDriver.homeHapticSelection) {
                Text("Tous les pilotes").tag(nil as Int?)
                ForEach(drivers) { driver in
                    Text(driver.driver?.fullName ?? driver.code).tag(Optional(driver.id))
                }
            }
        } label: {
            Label(label, systemImage: "person.crop.circle")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(height: 38)
                .modifier(HomeGlass(radius: 19))
        }
        .tint(.white)
    }

    private func tyreTrends() -> [HomeLapTrendChart.Series] {
        var lapsForChart: [Sample] = []
        for dataset in datasets {
            for driver in dataset.data.series {
                for stint in Dictionary(grouping: driver.points, by: \.stint).values {
                    let laps = stint.sorted { $0.lapNumber < $1.lapNumber }
                    guard laps.count > 1, let first = laps.first,
                          let compound = first.compound,
                          laps.contains(where: { $0.freshTyres == true }),
                          !laps.contains(where: { $0.freshTyres == false }) else { continue }
                    let sameCompound = laps.filter { $0.compound == compound }
                    guard sameCompound.count > 1 else { continue }
                    for lap in sameCompound {
                        let relativeLap = lap.lapNumber - first.lapNumber + 1
                        lapsForChart.append(Sample(session: dataset.session.sessionKey, driver: driver.id,
                                                   compound: compound, age: relativeLap,
                                                   absoluteLap: lap.lapNumber, minute: lap.minute,
                                                   duration: lap.duration))
                    }
                }
            }
        }
        guard !lapsForChart.isEmpty else { return [] }
        let times = adjustsPace ? adjustedTimes(lapsForChart) : lapsForChart.map(\.duration)
        let reference = times.reduce(0, +) / Double(times.count)
        var samples: [String: [Int: [Double]]] = [:]
        for (lap, time) in zip(lapsForChart, times) where selectedDriver == nil || lap.driver == selectedDriver {
            samples[lap.compound, default: [:]][lap.age, default: []].append(time)
        }
        let order = ["HARD", "MEDIUM", "SOFT", "SUPERSOFT", "ULTRASOFT", "HYPERSOFT", "INTERMEDIATE", "WET"]
        let compounds = samples.keys.sorted { left, right in
            let a = order.firstIndex(of: left) ?? order.count
            let b = order.firstIndex(of: right) ?? order.count
            return a == b ? left < right : a < b
        }
        return compounds.map { compound in
            let byAge = samples[compound] ?? [:]
            let points = byAge.keys.sorted().compactMap { lap -> HomeLapTrendChart.Point? in
                guard let values = byAge[lap]?.sorted(), !values.isEmpty else { return nil }
                let median = (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
                return HomeLapTrendChart.Point(lap: lap, value: median - reference)
            }
            let trend = fittedTrend(points, samples: byAge, minimumStints: selectedDriver == nil ? 3 : 1)
            let label: String
            switch compound {
            case "INTERMEDIATE": label = "Inter"
            case "WET": label = "Wet"
            default: label = HomeLapTimesCard.compoundName(compound)
            }
            return HomeLapTrendChart.Series(id: compound, label: label,
                                            colour: tyreColour(compound), dashed: false, points: points,
                                            trend: trend)
        }
    }

    private func adjustedTimes(_ laps: [Sample]) -> [Double] {
        let fuelCorrected = laps.map { lap in
            lap.duration + fuelGainPerLap * Double(max(0, lap.absoluteLap - 1))
        }
        // En course, une correction libre par phase absorberait le gain carburant.
        // En essais libres, chaque séance conserve sa propre correction de rythme.
        let driverGroups = Dictionary(grouping: laps.indices) {
            SessionGroup(session: laps[$0].session, group: laps[$0].driver)
        }
        let phaseGroups = session?.usesFinishOrder == true ? [SessionGroup: [Int]]()
            : Dictionary(grouping: laps.indices) {
                SessionGroup(session: laps[$0].session, group: Int(laps[$0].minute / 5))
            }
        let tyreGroups = Dictionary(grouping: laps.indices) { index in
            TyreAgeGroup(compound: laps[index].compound, band: (laps[index].age - 1) / 5)
        }
        let groups = [Array(driverGroups.values), Array(phaseGroups.values), Array(tyreGroups.values)]
        let mean = fuelCorrected.reduce(0, +) / Double(fuelCorrected.count)
        let targets = fuelCorrected.map { $0 - mean }
        var effects = Array(repeating: Array(repeating: 0.0, count: laps.count), count: groups.count)

        for _ in 0..<20 {
            for component in groups.indices {
                for indices in groups[component] {
                    let sum = indices.reduce(0.0) { sum, index in
                        let other = effects.indices.reduce(0.0) { value, candidate in
                            value + (candidate == component ? 0 : effects[candidate][index])
                        }
                        return sum + targets[index] - other
                    }
                    // Rapprocher de zéro les corrections estimées sur peu de tours.
                    let estimate = sum / (Double(indices.count) + 3)
                    for index in indices { effects[component][index] = estimate }
                }
            }
        }
        return laps.indices.map { index in
            fuelCorrected[index] - effects[0][index] - effects[1][index]
        }
    }

    private func fittedTrend(_ points: [HomeLapTrendChart.Point],
                             samples: [Int: [Double]], minimumStints: Int) -> HomeLapTrendChart.Polynomial? {
        let supported = points.filter { (samples[$0.lap]?.count ?? 0) >= minimumStints }
        guard let first = points.first, let last = points.last, first.lap < last.lap else { return nil }

        var ranges: [ClosedRange<Int>] = []
        if let firstSupported = supported.first {
            var start = firstSupported.lap
            var previous = start
            for point in supported.dropFirst() {
                if point.lap > previous + 1 {
                    if start < previous { ranges.append(start...previous) }
                    start = point.lap
                }
                previous = point.lap
            }
            if start < previous { ranges.append(start...previous) }
        }

        // Normaliser les tours stabilise la résolution du système des moindres carrés.
        let centre = (Double(first.lap) + Double(last.lap)) / 2
        let scale = (Double(last.lap) - Double(first.lap)) / 2
        let degree = points.count >= 6 ? 3 : min(2, points.count - 1)
        let observations = points.map { point in
            let x = (Double(point.lap) - centre) / scale
            let powers = [1.0, x, x * x, x * x * x]
            let basis = Array(powers.prefix(degree + 1))
            return (basis: basis, y: point.value)
        }
        let initialWeights = points.map { point in
            let count = samples[point.lap]?.count ?? 0
            return sqrt(Double(count)) * (count >= minimumStints ? 1 : 0.35)
        }
        var weights = initialWeights
        var fit: HomeLapTrendChart.Polynomial?
        for _ in 0..<4 {
            guard let coefficients = fitPolynomial(observations, weights: weights, degree: degree) else { break }
            let polynomial = HomeLapTrendChart.Polynomial(centre: centre, scale: scale,
                cubic: degree == 3 ? coefficients[3] : 0, quadratic: degree >= 2 ? coefficients[2] : 0,
                linear: coefficients[1], constant: coefficients[0], domain: first.lap...last.lap,
                supportedRanges: ranges)
            fit = polynomial

            // Réduire l'influence d'un pic isolé sans supprimer sa mesure du graphe.
            let residuals = zip(points, observations).map { point, observation in
                abs(observation.y - polynomial.value(at: Double(point.lap)))
            }
            let sorted = residuals.sorted()
            let median = (sorted[(sorted.count - 1) / 2] + sorted[sorted.count / 2]) / 2
            let threshold = max(0.05, 2 * median)
            weights = zip(initialWeights, residuals).map { weight, residual in
                residual <= threshold ? weight : weight * threshold / residual
            }
        }
        return fit
    }

    private func fitPolynomial(_ observations: [(basis: [Double], y: Double)],
                               weights: [Double], degree: Int) -> [Double]? {
        let count = degree + 1
        var system = Array(repeating: Array(repeating: 0.0, count: count + 1), count: count)
        for (sample, weight) in zip(observations, weights) {
            for row in 0..<count {
                let weighted = weight * sample.basis[row]
                for column in 0..<count { system[row][column] += weighted * sample.basis[column] }
                system[row][count] += weighted * sample.y
            }
        }
        for column in 0..<count {
            var pivot = column
            for row in (column + 1)..<count where abs(system[row][column]) > abs(system[pivot][column]) {
                pivot = row
            }
            system.swapAt(column, pivot)
            let divisor = system[column][column]
            guard abs(divisor) > 1e-10 else { return nil }
            for index in column...count { system[column][index] /= divisor }
            let pivotRow = system[column]
            for row in 0..<count where row != column {
                let factor = system[row][column]
                for index in column...count { system[row][index] -= factor * pivotRow[index] }
            }
        }
        return system.map { $0[count] }
    }

    private func tyreColour(_ compound: String) -> Color {
        switch compound {
        case "SOFT": .red
        case "MEDIUM": .yellow
        case "HARD": .white
        case "INTERMEDIATE": .green
        case "WET": .blue
        case "SUPERSOFT": .pink
        case "ULTRASOFT": .purple
        case "HYPERSOFT": .orange
        default: .gray
        }
    }
}

enum HomePositionChartMode: String {
    case position = "Position"
    case time = "Temps"

    func value(of point: HomeSessionArchive.PositionHistory.Point) -> Double? {
        switch self {
        case .position: Double(point.rank)
        case .time: point.gap
        }
    }
}

struct HomeTrackPositionsView: View {
    static let loadingDelay: Duration = .seconds(3)

    typealias Archive = HomeSessionArchive
    typealias History = Archive.PositionHistory

    let session: Archive.Session
    let serverURL: URL
    let documents: [HomeFIADecisions.Document]
    let standings: [HomeFIADecisions.ChampionshipDriver]
    let mode: HomePositionChartMode
    let axisSpace: String
    @Binding var zoomed: Bool
    @Binding var timelineBounds: CGRect?

    @State private var history: History?
    @State private var details: Archive.PositionDetails?
    @State private var failed = false
    @State private var showLoading = false
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !session.supportsPositionHistory {
                ContentUnavailableView("Positions en piste", systemImage: "flag",
                                       description: Text("Sélectionne une qualification, un sprint ou une course."))
                    .frame(maxHeight: .infinity)
            } else if failed {
                Text("Positions indisponibles.").font(.footnote).foregroundStyle(.secondary)
                Button("Réessayer") {
                    HomeHaptics.selection()
                    attempt += 1
                }.font(.caption)
            } else {
                HomePositionHistoryChart(history: history ?? .loading(for: session), ready: history != nil,
                                         details: details, standings: standings, mode: mode,
                                         axisSpace: axisSpace, zoomed: $zoomed, timelineBounds: $timelineBounds)
                    .modifier(HomeCircuitFooterClearance())
                    .overlay { chartStatus }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: attempt) { await load() }
        .task(id: history == nil && !failed) {
            showLoading = false
            guard history == nil, !failed else { return }
            do { try await Task.sleep(for: Self.loadingDelay) }
            catch { return }
            if !Task.isCancelled { showLoading = true }
        }
    }

    @ViewBuilder
    private var chartStatus: some View {
        if let history {
            if history.traces.isEmpty {
                Text("Aucune position horodatée").font(.footnote).foregroundStyle(.secondary)
            } else if mode == .time, !history.traces.contains(where: { trace in
                trace.timePoints.contains { $0.x > 0 && $0.gap != nil }
            }) {
                Text("Écarts chronométrés indisponibles.").font(.footnote).foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
        } else if showLoading {
            ProgressView().accessibilityLabel("Chargement des positions")
                .allowsHitTesting(false)
        }
    }

    private func load() async {
        zoomed = false
        guard session.supportsPositionHistory else { return }
        failed = false
        do {
            let loaded = try await Archive.positionHistory(for: session, serverURL: serverURL, documents: documents)
            try Task.checkCancellation()
            history = loaded
            let timing = await Archive.positionDetails(for: session, serverURL: serverURL, history: loaded)
            if !Task.isCancelled { details = timing }
        } catch {
            if !Task.isCancelled { failed = true }
        }
    }
}
