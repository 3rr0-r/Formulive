// CircuitLiveSimulation.swift — DEBUG : rejoue une séance archivée comme un direct, tant que le serveur
// ne sert pas `/v1/live/feed`. Lancement : variable d'environnement FORMULIVE_LIVE_SIM_MINUTES=<minutes après le départ>.
#if DEBUG
import Foundation

actor CircuitLiveSimulation: CircuitLiveSource, CircuitLiveUpstream {
    nonisolated static var minutes: Double? {
        ProcessInfo.processInfo.environment["FORMULIVE_LIVE_SIM_MINUTES"].flatMap(Double.init)
    }

    @MainActor private static var current: CircuitLiveSimulation?

    /// Une seule horloge simulée par séance, conservée entre les relances de la tâche de lecture.
    @MainActor static func source(session: CircuitSessionOption, network: URLSession) -> CircuitLiveSimulation? {
        guard let minutes, let start = session.startDate else { return nil }
        if let current, current.session == session.id { current.network.value = network; return current }
        let value = CircuitLiveSimulation(session: session.id,
            origin: start.addingTimeInterval(minutes * 60), sessionStart: start, network: network)
        current = value
        return value
    }

    private final class Network: @unchecked Sendable {
        var value: URLSession
        init(_ value: URLSession) { self.value = value }
    }

    nonisolated let session: Int
    private nonisolated let network: Network
    private let origin: Date
    private let sessionStart: Date
    private let launched = Date()
    private typealias Rows = [[String: Any]]
    private var tables: [String: Rows] = [:]
    private var locationChunks: [Int: Rows] = [:]

    private init(session: Int, origin: Date, sessionStart: Date, network: URLSession) {
        self.session = session; self.origin = origin; self.sessionStart = sessionStart
        self.network = Network(network)
    }

    private func rows(_ endpoint: String, _ filters: [URLQueryItem] = []) async throws -> Rows {
        let url = try CircuitLocalURL.make(base: AppServerConfig.archivesBaseURL, endpoint: endpoint,
            filters: [URLQueryItem(name: "session_key", value: String(session))] + filters)
        let (data, response) = try await network.value.data(for: URLRequest(url: url, timeoutInterval: 30))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return [] }
        return (try JSONSerialization.jsonObject(with: data)) as? Rows ?? []
    }

    private func date(_ row: [String: Any], _ key: String = "date") -> Date? {
        (row[key] as? String).flatMap { AppISO8601.parse($0) }
    }

    private func locations(after: Date, upTo: Date) async throws -> Rows {
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var result: Rows = []
        let first = Int(floor(after.timeIntervalSince1970 / 60)), last = Int(floor(upTo.timeIntervalSince1970 / 60))
        for minute in first...max(first, last) {
            if locationChunks[minute] == nil {
                let start = Date(timeIntervalSince1970: Double(minute) * 60)
                let value = try await rows("location_batch", [
                    URLQueryItem(name: "date>=", value: start.formatted(format)),
                    URLQueryItem(name: "date<", value: start.addingTimeInterval(60).formatted(format))])
                locationChunks[minute] = value
            }
            result += locationChunks[minute]!.filter {
                guard let time = date($0) else { return false }
                return time > after && time <= upTo
            }
        }
        return result
    }

    func reply(session requested: Int, after: Int) async throws -> CircuitLiveReply {
        try JSONDecoder().decode(CircuitLiveReply.self, from: await data(session: requested, after: after))
    }

    func data(session requested: Int, after: Int) async throws -> Data {
        let now = origin.addingTimeInterval(Date().timeIntervalSince(launched))
        // Le curseur code l'heure simulée déjà livrée (millisecondes).
        let since = after == 0 ? Date.distantPast : Date(timeIntervalSince1970: Double(after) / 1000)
        var body: [String: Any] = ["session_key": session, "status": "live",
            "cursor": Int(now.timeIntervalSince1970 * 1000), "more": false,
            "data_time": now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))]
        func table(_ name: String) async throws -> Rows {
            if let value = tables[name] { return value }
            let value = try await rows(name)
            tables[name] = value
            return value
        }
        for name in ["position", "intervals", "race_control", "tyres", "pit", "pit_detail", "driver_status", "weather", "session_progress"] {
            let all = try await table(name)
            let fresh = all.filter { row in date(row).map { $0 > since && $0 <= now } ?? false }
            if !fresh.isEmpty { body[name] = fresh }
        }
        let laps = try await table("laps").filter { row in
            guard let start = date(row, "date_start") else { return false }
            let end = start.addingTimeInterval(row["lap_duration"] as? Double ?? 0)
            return (start > since && start <= now) || (end > since && end <= now)
        }
        if !laps.isEmpty {
            body["laps"] = laps.map { row -> [String: Any] in
                var value = row
                if let start = date(row, "date_start"),
                   start.addingTimeInterval(row["lap_duration"] as? Double ?? 0) > now {
                    for key in ["lap_duration", "duration_sector_1", "duration_sector_2", "duration_sector_3"] { value[key] = NSNull() }
                }
                return value
            }
        }
        if after == 0 {
            body["drivers"] = try await table("drivers")
            body["starting_grid"] = try await table("starting_grid")
            // Les relais n'ont pas de date : table finale, acceptable pour la simulation seulement.
            body["stints"] = try await table("stints")
        }
        let tail = max(since, now.addingTimeInterval(-180), sessionStart.addingTimeInterval(-300))
        body["location"] = try await locations(after: tail, upTo: now)
        return try JSONSerialization.data(withJSONObject: body)
    }
}
#endif
