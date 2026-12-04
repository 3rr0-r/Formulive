// CircuitTimingData.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

nonisolated struct CircuitTimingValue: Decodable, Sendable {
    let number: Double?
    let text: String?
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { number = nil; text = nil }
        else if let value = try? container.decode(Double.self) { number = value; text = nil }
        else {
            let value = try container.decode(String.self)
            let numeric = Double(value)
            number = numeric; text = numeric == nil ? value : nil
        }
    }
    var display: String {
        if let number, number.isFinite { return String(format: "%+.3f s", number) }
        return text ?? "—"
    }
}

nonisolated struct CircuitIntervalWire: Decodable, Sendable {
    let driver_number: Int
    let date: String
    let interval: CircuitTimingValue?
    let gap_to_leader: CircuitTimingValue?
}

nonisolated struct CircuitLapWire: Decodable, Sendable {
    let driver_number: Int
    let lap_number: Int
    let date_start: String?
    let duration_sector_1: Double?
    let duration_sector_2: Double?
    let duration_sector_3: Double?
    let lap_duration: Double?
    let is_pit_out_lap: Bool?
}

nonisolated struct CircuitIntervalEvent: Sendable {
    let driver: Int
    let time: TimeInterval
    let gap: CircuitTimingValue?
    let leaderGap: CircuitTimingValue?
}

nonisolated struct CircuitTimedLap: Sendable {
    let driver: Int
    let number: Int
    let start: TimeInterval
    let duration: Double?
    let eligible: Bool
}

nonisolated struct CircuitSectorEvent: Sendable {
    let driver: Int
    let lap: Int
    let sector: Int
    let duration: Double
    let time: TimeInterval
    let eligible: Bool
}

nonisolated struct CircuitLapTiming: Sendable {
    let laps: [CircuitTimedLap]
    let sectors: [CircuitSectorEvent]
    let lapsByDriver: [Int: [CircuitTimedLap]]
    let sectorsByDriver: [Int: [CircuitSectorEvent]]
    private let completedBests: [Int: CircuitBestHistory]
    private let globalSectors: [Int: CircuitBestHistory]
    private let personalSectors: [Int: [Int: CircuitBestHistory]]
    private let eligibleStartTimes: [TimeInterval]

    init(laps: [CircuitTimedLap], sectors: [CircuitSectorEvent]) {
        let performanceSpan = CircuitPerformanceDiagnostics.shared.begin("TimingIndexBuild")
        defer { CircuitPerformanceDiagnostics.shared.end(performanceSpan) }
        self.laps = laps
        self.sectors = sectors
        eligibleStartTimes = laps.filter { $0.eligible && $0.number >= 1 }.map(\.start).sorted()
        lapsByDriver = Dictionary(grouping: laps, by: \.driver)
        sectorsByDriver = Dictionary(grouping: sectors, by: \.driver)
        completedBests = lapsByDriver.mapValues { values in
            CircuitBestHistory(values.compactMap { lap in
                guard lap.eligible, let duration = lap.duration else { return nil }
                return (time: lap.start + duration, duration: duration)
            })
        }
        let eligible = sectors.filter(\.eligible)
        globalSectors = Dictionary(grouping: eligible, by: \.sector).mapValues {
            CircuitBestHistory($0.map { (time: $0.time, duration: $0.duration) })
        }
        personalSectors = Dictionary(grouping: eligible, by: \.driver).mapValues { values in
            Dictionary(grouping: values, by: \.sector).mapValues {
                CircuitBestHistory($0.map { (time: $0.time, duration: $0.duration) })
            }
        }
    }

    func bestLaps(at time: TimeInterval) -> [Int: Double] {
        completedBests.compactMapValues { $0.best(at: time) }
    }

    func firstEligibleStart(onOrAfter time: TimeInterval) -> TimeInterval? {
        var lower = 0, upper = eligibleStartTimes.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if eligibleStartTimes[middle] < time { lower = middle + 1 } else { upper = middle }
        }
        return lower < eligibleStartTimes.count ? eligibleStartTimes[lower] : nil
    }

    func sectorBests(sector: Int, driver: Int, before time: TimeInterval) -> (personal: Double, global: Double) {
        (personalSectors[driver]?[sector]?.best(at: time, strictlyBefore: true) ?? .infinity,
         globalSectors[sector]?.best(at: time, strictlyBefore: true) ?? .infinity)
    }
}

/// Prefix minima, searched by timestamp. Rebuilt on every timing response,
/// including corrections with unchanged array counts; replay seeks work both ways.
private nonisolated struct CircuitBestHistory: Sendable {
    private let times: [TimeInterval]
    private let minima: [Double]

    init(_ values: [(time: TimeInterval, duration: Double)]) {
        let ordered = values.sorted { $0.time < $1.time }
        times = ordered.map(\.time)
        var best = Double.infinity
        minima = ordered.map { value in
            best = min(best, value.duration)
            return best
        }
    }

    func best(at time: TimeInterval, strictlyBefore: Bool = false) -> Double? {
        var lower = 0, upper = times.count
        while lower < upper {
            let middle = (lower + upper) / 2
            let included = strictlyBefore ? times[middle] < time : times[middle] <= time
            if included { lower = middle + 1 } else { upper = middle }
        }
        return lower > 0 ? minima[lower - 1] : nil
    }
}

nonisolated struct CircuitPositionWire: Decodable, Sendable {
    let driver_number: Int
    let date: String
    let position: Int?
}

// MARK: - Replay-synchronised race control
nonisolated enum CircuitRaceFlag: String, Sendable {
    case yellow, doubleYellow, red, safetyCar, virtualSafetyCar, green, chequered
    var colour: Color {
        switch self {
        case .red: return .red
        case .green: return .green
        case .chequered: return .white
        default: return .yellow
        }
    }
    var title: String {
        switch self {
        case .yellow: return "Yellow flag"
        case .doubleYellow: return "Double yellow flag"
        case .red: return "Red flag"
        case .safetyCar: return "Safety car"
        case .virtualSafetyCar: return "Virtual safety car"
        case .green: return "Green flag"
        case .chequered: return "Chequered flag"
        }
    }
}
nonisolated struct CircuitLapCounterHistory: Sendable {
    struct Frame: Sendable { let time: TimeInterval; let lap: Int }
    let frames: [Frame]
    let maximum: Int
    init(laps: [CircuitTimedLap]) {
        var result: [Frame] = [], maximum = 0
        for lap in laps.sorted(by: { $0.start < $1.start }) where lap.number > maximum {
            maximum = lap.number
            result.append(Frame(time: lap.start, lap: maximum))
        }
        frames = result; self.maximum = maximum
    }
    func lap(at time: TimeInterval) -> Int {
        var lo = 0, hi = frames.count
        while lo < hi { let mid = (lo + hi) / 2; if frames[mid].time <= time { lo = mid + 1 } else { hi = mid } }
        return lo > 0 ? frames[lo - 1].lap : 0
    }
}

struct CircuitRaceFlagOrb: View {
    let flag: CircuitRaceFlag?
    /// Top safe-area inset of this view's own container; it only drives the island/bar choice.
    @State private var topInset: CGFloat = 0
    var body: some View {
        GeometryReader { geometry in
            if let flag {
                // An island sits inside the inset, so a tall inset means the island variant.
                let island = topInset >= 51
                Capsule()
                    .stroke(flag.colour.opacity(0.55), lineWidth: 10)
                    .blur(radius: 9)
                    .frame(width: island ? 130 : 170, height: island ? 39 : 24)
                    .shadow(color: flag.colour.opacity(0.45), radius: 16)
                    .shadow(color: flag.colour.opacity(0.25), radius: 26)
                    .overlay {
                        if !island { Text(verbatim: CircuitL10n.text(flag.title)).font(.system(size: 10, weight: .bold)).foregroundStyle(flag.colour) }
                    }
                    .position(x: geometry.size.width / 2, y: island ? 30 : topInset + 14)
                    .accessibilityLabel(CircuitL10n.text(flag.title))
            }
        }
        .ignoresSafeArea()
        .background {
            // Reads the inset on a layer that respects the safe area (the layer above ignores it).
            Color.clear.onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.2), value: flag)
    }
}

nonisolated struct CircuitRaceStartWire: Decodable, Sendable {
    let date: String
    let message: String
}

nonisolated struct CircuitStartingGridWire: Decodable, Sendable {
    let driver_number: Int
    let position: Int
}

nonisolated struct CircuitStintWire: Decodable, Sendable {
    let driver_number: Int
    let stint_number: Int
    let lap_start: Int?
    let lap_end: Int?
    let compound: String?
    let tyre_age_at_start: Int?
}

nonisolated struct CircuitPitWire: Decodable, Sendable {
    let driver_number: Int
    let date: String
    let lap_number: Int?
    let stop_duration: Double?
    let lane_duration: Double?
    let pit_duration: Double?
}

nonisolated struct CircuitPitEvent: Sendable {
    let driver: Int
    let time: TimeInterval
    let stopped: Bool?
    var lap: Int? = nil
    var entryTime: TimeInterval? = nil
    var laneDuration: Double? = nil
}

nonisolated struct CircuitTyreWire: Decodable, Sendable {
    let driver_number: Int
    let date: String
    let compound: String?
    let tyre_age: Int?
    let stint_number: Int?
    let is_new: Bool?
}

nonisolated struct CircuitTyreEvent: Sendable {
    let driver: Int
    let time: TimeInterval
    let compound: String?
    let age: Int?
    let stint: Int?
    let isNew: Bool?
}

// Some archive vintages encode brake as a boolean, others as 0 / 100.
nonisolated struct CircuitBrakeWire: Decodable, Sendable {
    let pressed: Bool?
    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let flag = try? value.decode(Bool.self) { pressed = flag }
        else if let number = try? value.decode(Int.self) {
            pressed = number == 0 ? false : ([1, 100].contains(number) ? true : nil)
        } else { pressed = nil }
    }
}

nonisolated struct CircuitTelemetryWire: Decodable, Sendable {
    let driver_number: Int
    let date: String
    let speed: Int?
    let drs: Int?
    let rpm: Int?
    let n_gear: Int?
    let throttle: Int?
    let brake: CircuitBrakeWire?
}

nonisolated struct CircuitTelemetryEvent: Sendable {
    let driver: Int
    let time: TimeInterval
    let speed: Int?
    let drs: Bool?
    var rpm: Int? = nil
    var gear: Int? = nil
    var throttle: Int? = nil
    var brake: Bool? = nil
    var rawDRS: Int? = nil
}

/// A unique request scope per selection, including when the user goes A → B → A.
/// URLSession owns every in-flight request in this scope and can cancel them all
/// immediately; a new selection never shares its old actors or retry queues.
nonisolated final class CircuitDataRequestScope: @unchecked Sendable {
    let id = UUID()
    let network: URLSession
    init() {
        let configuration = URLSessionConfiguration.serverEphemeral
        configuration.httpMaximumConnectionsPerHost = 3
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 180
        configuration.urlCache = nil
        network = URLSession(configuration: configuration)
    }
    /// Annule sans invalider : une requête déjà en route peut encore créer sa tâche juste après, et sur une
    /// session invalidée cela lève une exception qui ferme l'app. La session est libérée avec sa dernière référence.
    func cancel() { network.getAllTasks { tasks in tasks.forEach { $0.cancel() } } }
}

actor CircuitFollowTimingService {
    private let network: URLSession
    init(network: URLSession) { self.network = network }
    private let formatter: ISO8601DateFormatter = {
        let value = ISO8601DateFormatter()
        value.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return value
    }()

    private func get<T: Decodable & Sendable>(_ type: T.Type, endpoint: String,
        session: Int, baseURL: String, filters: [URLQueryItem] = []) async throws -> T? {
        let url = try CircuitLocalURL.make(base: baseURL, endpoint: endpoint,
            filters: [URLQueryItem(name: "session_key", value: String(session))] + filters)
        return try await CircuitLocalHTTP.shared.decoded(type, url: url, network: network)
    }

    func laps(session: Int, baseURL: String) async throws -> CircuitLapTiming {
        let rows = try await get([CircuitLapWire].self, endpoint: "laps", session: session,
            baseURL: baseURL) ?? []
        try Task.checkCancellation()
        return CircuitLapTiming(rows: rows)
    }

    func miniSectors(session: Int, driver: Int, after: Date?, baseURL: String) async throws -> [CircuitMiniSectorEvent]? {
        var filters = [URLQueryItem(name: "session_key", value: String(session)),
                       URLQueryItem(name: "driver_number", value: String(driver))]
        if let after { filters.append(URLQueryItem(name: "date>=", value: formatter.string(from: after))) }
        let url = try CircuitLocalURL.make(base: baseURL, endpoint: "mini_sectors", filters: filters)
        guard let rows = try await CircuitLocalHTTP.shared.archiveMiniSectors([CircuitMiniSectorWire].self,
            url: url, network: network) else { return nil }
        return rows.compactMap { row in
            guard row.driver_number == driver, row.lap_number > 0,
                  let date = AppISO8601.parse(row.date) else { return nil }
            return CircuitMiniSectorEvent(row: row, time: date.timeIntervalSince1970)
        }.sorted { $0.time < $1.time }
    }

    func drivers(session: Int, baseURL: String) async throws -> [CircuitReplayDriver] {
        try await get([CircuitReplayDriver].self, endpoint: "drivers", session: session,
            baseURL: baseURL) ?? []
    }

    func raceControl(session: Int, baseURL: String, countsTrackLimits: Bool = true) async throws -> CircuitRaceControlHistory {
        let rows = try await get([CircuitRaceControlWire].self, endpoint: "race_control", session: session,
            baseURL: baseURL) ?? []
        let events = rows.compactMap { row -> CircuitRaceControlEvent? in
            guard let date = AppISO8601.parse(row.date) else { return nil }
            return CircuitRaceControlEvent(time: date.timeIntervalSince1970, wire: row)
        }
        return CircuitRaceControlHistory(events: events, countsTrackLimits: countsTrackLimits)
    }

    func raceStart(session: Int, notBefore: Date?, baseURL: String) async throws -> Date? {
        let events = try await get([CircuitRaceStartWire].self, endpoint: "race_control", session: session,
            baseURL: baseURL,
            filters: [URLQueryItem(name: "category", value: "SessionStatus")]) ?? []
        return events.compactMap { event -> Date? in
            guard event.message.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "SESSION STARTED",
                  let date = AppISO8601.parse(event.date),
                  notBefore.map({ date >= $0 }) ?? true else { return nil }
            return date
        }.min()
    }

    func startingGrid(session: Int, baseURL: String) async throws -> [CircuitStartingGridWire] {
        try await get([CircuitStartingGridWire].self, endpoint: "starting_grid", session: session,
            baseURL: baseURL) ?? []
    }

    func positions(session: Int, after: Date?, before: Date, baseURL: String) async throws -> [CircuitReplayPosition] {
        var filters = [URLQueryItem(name: "date<=", value: formatter.string(from: before))]
        if let after { filters.append(URLQueryItem(name: "date>=", value: formatter.string(from: after))) }
        let rows = try await get([CircuitPositionWire].self, endpoint: "position", session: session,
            baseURL: baseURL, filters: filters) ?? []
        return rows.compactMap(CircuitReplayPosition.init(wire:))
    }

    func intervals(session: Int, after: Date, before: Date, baseURL: String) async throws -> [CircuitIntervalEvent] {
        let rows = try await get([CircuitIntervalWire].self, endpoint: "intervals", session: session,
            baseURL: baseURL,
            filters: [URLQueryItem(name: "date>=", value: formatter.string(from: after)),
                      URLQueryItem(name: "date<=", value: formatter.string(from: before))]) ?? []
        return rows.compactMap(CircuitIntervalEvent.init(wire:)).sorted { $0.time < $1.time }
    }

    func stints(session: Int, baseURL: String) async throws -> [CircuitStintWire] {
        try await get([CircuitStintWire].self, endpoint: "stints", session: session,
            baseURL: baseURL) ?? []
    }

    func pits(session: Int, baseURL: String) async throws -> [CircuitPitEvent] {
        let rows = try await get([CircuitPitWire].self, endpoint: "pit", session: session,
            baseURL: baseURL) ?? []
        return rows.compactMap(CircuitPitEvent.init(wire:)).sorted { $0.time < $1.time }
    }

    func progress(session: Int, baseURL: String) async throws -> [CircuitSessionProgressWire]? {
        let url = try CircuitLocalURL.make(base: baseURL, endpoint: "session_progress",
            filters: [URLQueryItem(name: "session_key", value: String(session))])
        return try await CircuitLocalHTTP.shared.archiveNative([CircuitSessionProgressWire].self, url: url, network: network)
    }

    func tyreSets(session: Int, driver: Int, before: Date, baseURL: String) async throws -> CircuitWeekendTyreSnapshot? {
        let url = try CircuitLocalURL.make(base: baseURL, endpoint: "tyre_sets", filters: [
            URLQueryItem(name: "session_key", value: String(session)),
            URLQueryItem(name: "driver_number", value: String(driver)),
            URLQueryItem(name: "date<=", value: formatter.string(from: before))])
        return try await CircuitLocalHTTP.shared.archiveNative([CircuitWeekendTyreSnapshot].self, url: url, network: network)?.first
    }

    func tyres(session: Int, baseURL: String) async throws -> [CircuitTyreEvent]? {
        let url = try CircuitLocalURL.make(base: baseURL, endpoint: "tyres",
            filters: [URLQueryItem(name: "session_key", value: String(session))])
        guard let rows = try await CircuitLocalHTTP.shared.archiveTyres(url: url, network: network) else { return nil }
        return rows.compactMap(CircuitTyreEvent.init(wire:)).sorted { $0.time < $1.time }
    }

    func telemetry(session: Int, driver: Int, after: Date, before: Date, baseURL: String) async throws -> [CircuitTelemetryEvent] {
        let rows = try await get([CircuitTelemetryWire].self, endpoint: "car_data", session: session,
            baseURL: baseURL,
            filters: [URLQueryItem(name: "driver_number", value: String(driver)),
                      URLQueryItem(name: "date>=", value: formatter.string(from: after)),
                      URLQueryItem(name: "date<", value: formatter.string(from: before))]) ?? []
        return rows.filter { $0.driver_number == driver }.compactMap(CircuitTelemetryEvent.init(wire:))
            .filter { $0.time >= after.timeIntervalSince1970 && $0.time < before.timeIntervalSince1970 }
            .sorted { $0.time < $1.time }
    }

}

// MARK: - Conversions partagées (archives et direct)

nonisolated extension CircuitLapTiming {
    init(rows: [CircuitLapWire]) {
        var laps: [CircuitTimedLap] = []
        var sectors: [CircuitSectorEvent] = []
        var starts: [Int: [Int: Date]] = [:]
        for row in rows {
            if let text = row.date_start, let date = AppISO8601.parse(text) {
                starts[row.driver_number, default: [:]][row.lap_number] = date
            }
        }
        for row in rows {
            let duration = row.lap_duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            let recoveredStart = duration.flatMap { seconds in
                starts[row.driver_number]?[row.lap_number + 1]?.addingTimeInterval(-seconds)
            }
            guard let start = starts[row.driver_number]?[row.lap_number] ?? recoveredStart else { continue }
            let eligible = row.is_pit_out_lap != true
            laps.append(CircuitTimedLap(driver: row.driver_number, number: row.lap_number,
                start: start.timeIntervalSince1970, duration: duration, eligible: eligible))
            // Sector availability is estimated from date_start plus cumulative
            // duration. Never expose a future sector while scrubbing a replay.
            var elapsed: Double = 0
            for (sector, value) in [row.duration_sector_1, row.duration_sector_2, row.duration_sector_3].enumerated() {
                guard let value, value.isFinite, value > 0 else { break }
                elapsed += value
                sectors.append(CircuitSectorEvent(driver: row.driver_number, lap: row.lap_number,
                    sector: sector, duration: value, time: start.timeIntervalSince1970 + elapsed,
                    eligible: eligible))
            }
        }
        self.init(laps: laps.sorted { $0.start < $1.start }, sectors: sectors.sorted { $0.time < $1.time })
    }
}

nonisolated extension CircuitReplayPosition {
    init?(wire row: CircuitPositionWire) {
        guard let position = row.position, position > 0,
              let date = AppISO8601.parse(row.date) else { return nil }
        self.init(driverNumber: row.driver_number, position: position, timestamp: date)
    }
}

nonisolated extension CircuitIntervalEvent {
    init?(wire row: CircuitIntervalWire) {
        guard let date = AppISO8601.parse(row.date) else { return nil }
        self.init(driver: row.driver_number, time: date.timeIntervalSince1970,
            gap: row.interval, leaderGap: row.gap_to_leader)
    }
}

nonisolated extension CircuitPitEvent {
    init?(wire row: CircuitPitWire) {
        guard let date = AppISO8601.parse(row.date) else { return nil }
        self.init(driver: row.driver_number,
            time: date.timeIntervalSince1970 + max(0, row.lane_duration ?? row.pit_duration ?? 0),
            stopped: row.stop_duration.map { $0 > 0 }, lap: row.lap_number,
            entryTime: date.timeIntervalSince1970, laneDuration: row.lane_duration ?? row.pit_duration)
    }
}

nonisolated extension CircuitTyreEvent {
    init?(wire row: CircuitTyreWire) {
        guard let date = AppISO8601.parse(row.date) else { return nil }
        self.init(driver: row.driver_number, time: date.timeIntervalSince1970,
            compound: row.compound, age: row.tyre_age, stint: row.stint_number, isNew: row.is_new)
    }
}

nonisolated extension CircuitTelemetryEvent {
    init?(wire row: CircuitTelemetryWire) {
        guard let date = AppISO8601.parse(row.date) else { return nil }
        let drs: Bool?
        switch row.drs {
        case 0, 1, 8: drs = false
        case 10, 12, 14: drs = true
        default: drs = nil
        }
        self.init(driver: row.driver_number, time: date.timeIntervalSince1970,
            speed: row.speed.flatMap { $0 >= 0 ? $0 : nil }, drs: drs,
            rpm: row.rpm.flatMap { $0 >= 0 ? $0 : nil },
            gear: row.n_gear.flatMap { (0...8).contains($0) ? $0 : nil },
            throttle: row.throttle.flatMap { (0...100).contains($0) ? $0 : nil },
            brake: row.brake?.pressed, rawDRS: row.drs)
    }
}

/// Appearance is measured in wall time: pause and replay speed do not interrupt
/// the fade. Missing telemetry freezes the last point only for the exit effect.
