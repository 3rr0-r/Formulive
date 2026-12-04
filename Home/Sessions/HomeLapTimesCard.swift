import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeLapReplayRequest {
    let session: HomeSessionArchive.Session
    let serverURL: URL
    let eventTitle: String
    let results: HomeSessionArchive.Results
}

nonisolated struct HomeLapWeatherBand: Sendable {
    enum Metric: String, CaseIterable, Sendable {
        case air, track, rain, wind
    }

    struct Sample: Sendable {
        let minute: Double
        let value: Double
    }

    struct Segment: Sendable {
        let start: Double
        let end: Double
        let value: Double
    }

    let metric: Metric
    let segments: [Segment]
    let range: ClosedRange<Double>

    func value(at minute: Double) -> Double? {
        guard let segment = segments.last(where: { $0.start <= minute }),
              minute < segment.end || (minute == segment.end && segment.end == segments.last?.end) else {
            return nil
        }
        return segment.value
    }
}

extension HomeLapWeatherBand.Metric {
    var title: String {
        switch self {
        case .air: "Température de l’air"
        case .track: "Température de la piste"
        case .rain: "Pluie"
        case .wind: "Vitesse du vent"
        }
    }

    var shortTitle: String {
        switch self {
        case .air: "Air"
        case .track: "Piste"
        case .rain: "Pluie"
        case .wind: "Vent"
        }
    }

    var colour: Color {
        switch self {
        case .air: .mint
        case .track: .orange
        case .rain: .blue
        case .wind: .cyan
        }
    }

    func formatted(_ value: Double) -> String {
        switch self {
        case .air, .track: value.formatted(.number.precision(.fractionLength(1))) + " °C"
        case .rain: value > 0 ? "Oui" : "Non"
        case .wind: (value * 3.6).formatted(.number.precision(.fractionLength(1))) + " km/h"
        }
    }
}

struct HomeLapTimesCard: View {
    typealias Archive = HomeSessionArchive

    let session: Archive.Session
    let serverURL: URL
    let standings: [HomeFIADecisions.ChampionshipDriver]
    let page: HomeCircuitDetailPage
    let axisSpace: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var zoomed: Bool
    @Binding var axisBounds: [HomeLapInspectorContent.Axis: CGRect]
    @Binding var entrance: HomeLapChartEntrance
    @Binding var inspector: HomeLapInspectorContent?
    @State private var presence: [Archive.TrackPresenceSample] = []
    @State private var presenceSession: Int?
    @State private var data: Archive.LapTimeChartData?
    @State private var dataSession: Int?
    @State private var outgoingAt: Date?
    @State private var axisChange: HomeLapTimesChart.AxisChange?
    @State private var performanceMotion: HomeLapPerformanceView.SessionMotion?
    @State private var mutedDrivers: Set<Int> = []
    @State private var weatherMetrics: Set<HomeLapWeatherBand.Metric> = []
    @State private var weather: [HomeLapWeatherBand] = []
    @State private var weatherSession: Int?
    @State private var chartDrivers: [Archive.Driver] = []
    @State private var compound: String?
    @State private var failed = false
    @State private var attempt = 0

    private struct Load: Equatable {
        let session: Int
        let attempt: Int
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if page == .lapTimes {
                lapTimeChart
            } else if let data, dataSession == session.sessionKey || page == .performance {
                if page != .trackPositions, !data.raceControlAvailable {
                    Text("Drapeaux indisponibles pour cette session.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                switch page {
                case .performance:
                    HomeLapPerformanceView(series: data.series, pitWindowBoundaries: data.pitWindowBoundaries,
                                           sessionKey: dataSession, motion: performanceMotion, entrance: $entrance)
                        .overlay { if failed { retryButton } }
                case .tyreEvolution, .trackPositions, .lapTimes, .results, .decisions:
                    EmptyView()
                }
            } else if failed {
                retryButton
            } else {
                ProgressView("Chargement des chronos…").font(.footnote)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: Load(session: session.sessionKey, attempt: attempt)) {
            await loadSession()
        }
    }

    private func loadSession() async {
        failed = false
        let requested = session
        if dataSession == requested.sessionKey {
            if case .some(.folding) = performanceMotion { performanceMotion = nil }
            if outgoingAt != nil {
                let now = Date.now
                if let axisChange,
                   let scale = data.flatMap({ HomeLapTimesChart.DurationScale(series: $0.series, compound: compound) }) {
                    self.axisChange = HomeLapTimesChart.AxisChange(previous: axisChange.scale(at: now),
                                                                   next: scale, startedAt: now)
                }
                entrance.traces = now
            }
            outgoingAt = nil
            return
        }
        do {
            let result = try await Archive.lapTimes(for: requested, serverURL: serverURL) { drivers in
                if data == nil { chartDrivers = drivers }
            }
            try Task.checkCancellation()
            if let data, page == .lapTimes, !reduceMotion {
                let now = Date.now
                let nativeScale = HomeLapTimesChart.DurationScale(series: data.series, compound: compound)
                let previous = axisChange?.scale(at: now) ?? nativeScale
                let next = HomeLapTimesChart.DurationScale(series: result.series, compound: nil)
                if let previous, let next, previous != next || axisChange != nil {
                    axisChange = HomeLapTimesChart.AxisChange(previous: previous, next: next, startedAt: now)
                } else {
                    axisChange = nil
                }
                if outgoingAt == nil { outgoingAt = now }
                try await Task.sleep(for: .seconds(HomeLapTimesChart.eraseDuration))
                try Task.checkCancellation()
            }
            let animatesPerformance = page == .performance && data != nil && !reduceMotion
            if animatesPerformance {
                try await foldPerformance()
                try Task.checkCancellation()
                performanceMotion = .arriving(.now)
            } else {
                performanceMotion = nil
            }
            compound = nil
            data = result
            dataSession = requested.sessionKey
            axisChange = nil
            outgoingAt = nil
        } catch {
            if !Task.isCancelled {
                if case .some(.folding) = performanceMotion { performanceMotion = nil }
                failed = true
            }
        }
    }

    private func foldPerformance() async throws {
        let startedAt: Date
        if case .some(.folding(let existing, _)) = performanceMotion {
            startedAt = existing
        } else {
            let previousArrival: Date?
            if case .some(.arriving(let date)) = performanceMotion { previousArrival = date }
            else { previousArrival = nil }
            startedAt = .now
            performanceMotion = .folding(startedAt, previousArrival: previousArrival)
        }
        let remaining = startedAt.addingTimeInterval(HomeLapPerformanceView.foldDuration).timeIntervalSinceNow
        if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
    }

    private var retryButton: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Chronos indisponibles.").font(.footnote).foregroundStyle(.secondary)
            Button("Réessayer") {
                HomeHaptics.selection()
                attempt += 1
            }.font(.caption)
        }
    }

    private var lapTimeChart: some View {
        let roster = Dictionary(grouping: chartDrivers, by: \.driverNumber).values.compactMap { $0.first }
        let series = data?.series ?? roster.map { driver in
            Archive.LapTimeSeries(id: driver.driverNumber, driver: driver, points: [])
        }
        let compounds = Set(series.flatMap(\.points).compactMap(\.compound)).sorted()
        let hasPoints = series.contains { !$0.points.isEmpty }
        let visiblePoints = series.contains { driver in
            driver.points.contains { compound == nil || $0.compound == compound }
        }
        let observations = weatherSession == dataSession ? weather : []
        let estimatedDuration = session.dateEnd.flatMap(Archive.date).flatMap { end in
            Archive.date(session.dateStart).map { end.timeIntervalSince($0) / 60 }
        }
        return VStack(alignment: .leading, spacing: 4) {
            if let data, !data.raceControlAvailable {
                Text("Drapeaux indisponibles pour cette session.").font(.caption2).foregroundStyle(.secondary)
            }
            HomeLapTimesChart(series: series, standings: standings,
                              endMinute: max(1, data?.endMinute ?? estimatedDuration ?? 60),
                              compound: compound, zoomed: $zoomed, readySession: dataSession,
                              loading: dataSession != session.sessionKey && !failed, outgoingAt: outgoingAt,
                              axisChange: axisChange, weather: observations, weatherMetrics: weatherMetrics,
                              trackFlags: data?.trackFlags ?? [],
                              presence: presenceSession == dataSession ? presence : [],
                              axisSpace: axisSpace, axisBounds: $axisBounds,
                              mutedDrivers: $mutedDrivers, entrance: $entrance, inspector: $inspector)
                .overlay {
                    if failed { retryButton }
                    else if dataSession == session.sessionKey && !hasPoints {
                        Text("Aucun tour rapide chronométré et horodaté.")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else if dataSession == session.sessionKey && !visiblePoints && outgoingAt == nil {
                        Text("Aucun chrono avec ces filtres.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            HStack(spacing: 8) {
                if !compounds.isEmpty {
                    Menu {
                        Picker("Gomme", selection: $compound.homeHapticSelection) {
                            Text("Tous les pneus").tag(nil as String?)
                            ForEach(compounds, id: \.self) { tyre in
                                Text(Self.compoundName(tyre)).tag(Optional(tyre))
                            }
                        }
                    } label: {
                        Label(compound.map(Self.compoundName) ?? "Pneus", systemImage: "circle.circle")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .frame(height: 38)
                            .modifier(HomeGlass(radius: 19))
                    }
                    .tint(.white)
                    .disabled(outgoingAt != nil)
                } else if data != nil {
                    Text("Gommes indisponibles")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                weatherMenu
            }
            .modifier(HomeCircuitFooterClearance())
        }
        .task(id: dataSession) {
            await loadWeather()
        }
        .task(id: dataSession) {
            await loadTrackPresence()
        }
    }

    private var weatherMenu: some View {
        Menu {
            ForEach(HomeLapWeatherBand.Metric.allCases, id: \.self) { metric in
                Toggle(metric.title, isOn: Binding(
                    get: { weatherMetrics.contains(metric) },
                    set: { visible in
                        guard visible != weatherMetrics.contains(metric) else { return }
                        HomeHaptics.selection()
                        if visible { weatherMetrics.insert(metric) }
                        else { weatherMetrics.remove(metric) }
                    }
                ))
            }
            if !weatherMetrics.isEmpty {
                Button("Masquer les données météo") {
                    HomeHaptics.selection()
                    weatherMetrics.removeAll()
                }
                if let dataSession, dataSession != weatherSession {
                    Text("Chargement de la météo…")
                } else if let dataSession, dataSession == weatherSession {
                    let available = Set(weather.map(\.metric))
                    if !weatherMetrics.isSubset(of: available) {
                        Text("Certaines mesures sont indisponibles.")
                    }
                }
            }
        } label: {
            Label("Piste", systemImage: weatherMetrics.isEmpty ? "cloud.sun" : "cloud.sun.fill")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .frame(height: 38)
                .modifier(HomeGlass(radius: 19))
        }
        .tint(.white)
    }

    private func loadWeather() async {
        let requested = session
        guard dataSession == requested.sessionKey, weatherSession != requested.sessionKey, let data else { return }
        let bands = try? await Archive.lapChartWeather(for: requested, serverURL: serverURL,
                                                       start: data.sessionStart, endMinute: data.endMinute)
        guard !Task.isCancelled, dataSession == requested.sessionKey else { return }
        weather = bands ?? []
        weatherSession = requested.sessionKey
    }

    private func loadTrackPresence() async {
        let requested = session
        guard dataSession == requested.sessionKey, presenceSession != requested.sessionKey, let data else { return }
        let samples = try? await Archive.trackPresence(for: requested, serverURL: serverURL, start: data.sessionStart)
        guard !Task.isCancelled, dataSession == requested.sessionKey else { return }
        presence = samples ?? []
        presenceSession = requested.sessionKey
    }

    nonisolated static func compoundName(_ compound: String) -> String {
        switch compound {
        case "SOFT": "Tendres"
        case "MEDIUM": "Mediums"
        case "HARD": "Durs"
        case "INTERMEDIATE": "Intermédiaires"
        case "WET": "Pluie"
        default: compound.capitalized
        }
    }
}

struct HomeLapSelectionLine: View {
    let axis: HomeLapInspectorContent.Axis
    let length: CGFloat
    let closing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var extended = false

    var body: some View {
        let vertical = axis == .time
        let progress: CGFloat = !closing && (extended || reduceMotion) ? 1 : 0
        Rectangle()
            .fill(.white.opacity(0.68))
            .frame(width: vertical ? 1 : length, height: vertical ? length : 1)
            .scaleEffect(x: vertical ? 1 : progress, y: vertical ? progress : 1,
                         anchor: vertical ? .bottom : .trailing)
            .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { extended = true } }
            .animation(reduceMotion ? nil : .easeIn(duration: 0.25), value: closing)
    }
}

struct HomeLapDurationBadge: View {
    let value: Double
    let width: CGFloat
    let closing: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var opened = false

    var body: some View {
        let visible = !closing && (opened || reduceMotion)
        Text(HomeSessionArchive.formatted(value))
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .frame(width: width, height: 24)
            .modifier(HomeGlass(radius: 12))
            .scaleEffect(visible || reduceMotion ? 1 : 0.72, anchor: .leading)
            .opacity(visible ? 1 : 0)
            .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { opened = true } }
            .animation(reduceMotion ? nil : .easeIn(duration: 0.25), value: closing)
    }
}
