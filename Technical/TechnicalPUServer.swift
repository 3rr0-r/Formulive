import Foundation
import CryptoKit

// The season follows the calendar; all GP identities and display data come from FIA HTTP.
nonisolated enum TechnicalPUServerConfig {
    static var year: Int { Calendar(identifier: .gregorian).component(.year, from: Date()) }
    static let refreshInterval: TimeInterval = 60
}

nonisolated enum TechnicalPUServerError: LocalizedError, Sendable {
    case message(String)
    case localized(String)
    var errorDescription: String? { switch self { case .message(let value): return value; case .localized(let key): return TechnicalL10n.string(key) } }
}

nonisolated struct TechnicalPUServerDocument: Decodable, Sendable {
    nonisolated struct Event: Decodable, Sendable { let id: String; let year: Int }
    nonisolated struct Unit: Decodable, Sendable {
        let number: Int
        let used: Bool
        let excess: Bool
        let firstUseDate: String?
    }
    nonisolated struct Element: Decodable, Sendable {
        let used: Int
        let limit: Int
        let overLimit: Bool
        let units: [Unit]
    }
    nonisolated struct Driver: Decodable, Sendable {
        let id: String
        let name: String
        let number: String
        let team: String
        let counts: [String: Int]
        let elements: [String: Element]
    }
    let schemaVersion: Int
    let event: Event
    let asOfDate: String
    let limits: [String: Int]
    let drivers: [Driver]

    static let codes = Set(["ICE", "TC", "EXH", "MGU-K", "ES", "PU-CE", "PU-ANC"])

    // Calendar dates stay on the same day in the user's timezone, including DST.
    static func calendarDate(_ value: String) -> Date? {
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)) else { return nil }
        let roundTrip = calendar.dateComponents([.year, .month, .day], from: date)
        return roundTrip.year == year && roundTrip.month == month && roundTrip.day == day ? date : nil
    }

    static func decode(_ data: Data, year: Int? = nil, circuit: String? = nil) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: data)
        guard value.schemaVersion == 2, !value.event.id.isEmpty,
              year == nil || value.event.year == year,
              circuit == nil || value.event.id == circuit,
              calendarDate(value.asOfDate) != nil, !value.drivers.isEmpty,
              Set(value.limits.keys) == codes, value.limits.values.allSatisfy({ (1...20).contains($0) }),
              Set(value.drivers.map(\.id)).count == value.drivers.count,
              Set(value.drivers.map(\.number)).count == value.drivers.count else {
            throw TechnicalPUServerError.localized("The PU document is invalid or belongs to another GP.")
        }
        for driver in value.drivers {
            guard !driver.id.isEmpty, !driver.name.isEmpty, !driver.team.isEmpty, Int(driver.number) != nil,
                  Set(driver.counts.keys) == codes, Set(driver.elements.keys) == codes else {
                throw TechnicalPUServerError.localized("A driver's PU data is incomplete.")
            }
            for code in codes {
                guard let count = driver.counts[code], (0...30).contains(count),
                      let limit = value.limits[code], let element = driver.elements[code],
                      element.used == count, element.limit == limit, element.overLimit == (count > limit),
                      element.units.count == max(count, limit),
                      Set(element.units.map(\.number)) == Set(1...max(count, limit)) else {
                    throw TechnicalPUServerError.localized("The PU counters and elements are inconsistent.")
                }
                for unit in element.units {
                    guard unit.used == (unit.number <= count), unit.excess == (unit.number > limit),
                          unit.used || unit.firstUseDate == nil else {
                        throw TechnicalPUServerError.localized("A PU element has an inconsistent state.")
                    }
                    if let date = unit.firstUseDate {
                        guard calendarDate(date) != nil, date <= value.asOfDate else {
                            throw TechnicalPUServerError.localized("A PU installation date is invalid.")
                        }
                    }
                }
            }
        }
        return value
    }
}

nonisolated struct TechnicalPUTimelineEvent: Codable, Identifiable, Sendable {
    let id: String
    let path: String
    let asOfDate: String
    let hasPowerUnits: Bool?
    let hasCarUpdates: Bool?
    let displayName: String?
    let shortName: String?
    let eventName: String?
    let nameSource: String?
    // Older cached indexes may lack labels; retain their exact ID until refresh.
    var displayTitle: String { displayName.flatMap { $0.isEmpty ? nil : $0 } ?? id }
    var displayCode: String { shortName.flatMap { $0.isEmpty ? nil : $0 } ?? displayTitle }
    var canShowPowerUnits: Bool { hasPowerUnits ?? path.hasSuffix("/power_units.json") }
    var canShowCarUpdates: Bool { hasCarUpdates ?? path.hasSuffix("/car_updates.json") }
}

nonisolated private struct TechnicalPUIndex: Decodable, Sendable {
    let schemaVersion: Int
    let year: Int
    let events: [TechnicalPUTimelineEvent]

    func validate(year: Int) throws {
        guard schemaVersion == 2, self.year == year,
              Set(events.map(\.id)).count == events.count,
              events.allSatisfy({ entry in
                  !entry.id.isEmpty && !entry.id.hasPrefix(".") && !entry.id.contains("/") && !entry.id.contains("\\")
                  && (entry.path == "\(year)/\(entry.id)/power_units.json"
                      || (entry.canShowCarUpdates && entry.path == "\(year)/\(entry.id)/car_updates.json"))
                  && entry.asOfDate.hasPrefix("\(year)-")
                  && TechnicalPUServerDocument.calendarDate(entry.asOfDate) != nil
              }) else { throw TechnicalPUServerError.localized("The FIA event index is invalid.") }
    }
    func resolve(eventID: String, year: Int, override: String?) throws -> String {
        try validate(year: year)
        if let override {
            guard events.contains(where: { $0.id == override }) else {
                throw TechnicalPUServerError.localized("The configured circuit is not in the FIA index.")
            }
            return override
        }
        guard events.contains(where: { $0.id == eventID }) else {
            throw TechnicalPUServerError.localized("The requested GP is not in the FIA index.")
        }
        return eventID
    }
}

nonisolated private struct TechnicalPUCache: Codable, Sendable {
    let circuit: String
    let etag: String?
    let data: Data
}

actor TechnicalPUServer {
    static let shared = TechnicalPUServer()

    private func cacheURL(base: String, year: Int, eventID: String, override: String?) -> URL {
        let identity = "\(base)|\(year)|\(eventID)|\(override ?? "")"
        let hash = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FIAResources/PowerUnits", isDirectory: true)
            .appendingPathComponent(hash + ".json")
    }

    private func readCache(base: String, year: Int, eventID: String, override: String?) -> TechnicalPUCache? {
        let url = cacheURL(base: base, year: year, eventID: eventID, override: override)
        guard let bytes = try? Data(contentsOf: url), let cache = try? JSONDecoder().decode(TechnicalPUCache.self, from: bytes),
              override == nil || cache.circuit == override,
              (try? TechnicalPUServerDocument.decode(cache.data, year: year, circuit: cache.circuit)) != nil else { return nil }
        return cache
    }

    func cached(base: String, year: Int, eventID: String, override: String?) -> Data? {
        readCache(base: base, year: year, eventID: eventID, override: override)?.data
    }

    private func indexURL(base: String, year: Int) -> URL {
        cacheURL(base: base, year: year, eventID: "__calendar", override: nil).appendingPathExtension("index")
    }

    private func decodeEvents(_ data: Data, year: Int) throws -> [TechnicalPUTimelineEvent] {
        let index = try JSONDecoder().decode(TechnicalPUIndex.self, from: data)
        try index.validate(year: year)
        return index.events.sorted { ($0.asOfDate, $0.id) < ($1.asOfDate, $1.id) }
    }

    func cachedEvents(base: String, year: Int) -> [TechnicalPUTimelineEvent]? {
        guard let data = try? Data(contentsOf: indexURL(base: base, year: year)) else { return nil }
        return try? decodeEvents(data, year: year)
    }

    func events(base: String, year: Int) async throws -> [TechnicalPUTimelineEvent] {
        let config = URLSessionConfiguration.serverEphemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var (data, response) = try await session.data(from: url(base: base, year: year, endpoint: "technical-events"))
        if (response as? HTTPURLResponse)?.statusCode == 404 {
            (data, response) = try await session.data(from: url(base: base, year: year))
        }
        try Task.checkCancellation()
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 4 * 1024 * 1024 else {
            throw TechnicalPUServerError.localized("The GP list is unavailable on the FIA server.")
        }
        let events = try decodeEvents(data, year: year)
        let target = indexURL(base: base, year: year)
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target, options: .atomic)
        } catch { appLog("Technical PU calendar cache: \(error.localizedDescription)") }
        return events
    }

    static func initialEvent(in events: [TechnicalPUTimelineEvent], preferred: String?, year: Int) -> String? {
        if let preferred, events.contains(where: { $0.id == preferred }) { return preferred }
        return events.last?.id
    }

    private func url(base: String, year: Int, circuit: String? = nil, endpoint: String = "power-units") throws -> URL {
        guard var components = URLComponents(string: base), let scheme = components.scheme, ["http", "https"].contains(scheme),
              components.host != nil else { throw URLError(.badURL) }
        var path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.isEmpty { path = "v1" }
        components.path = "/" + path + "/fia/" + endpoint
        components.fragment = nil
        components.queryItems = [URLQueryItem(name: "year", value: String(year))]
        if let circuit { components.queryItems?.append(URLQueryItem(name: "circuit", value: circuit)) }
        guard let url = components.url else { throw URLError(.badURL) }
        return url
    }

    func fetch(base: String, year: Int, eventID: String, override: String?) async throws -> Data {
        let config = URLSessionConfiguration.serverEphemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let circuit: String
        if let override {
            // The selection already comes from the validated index. Fetch the
            // requested GP directly; never fall back to the Spanish snapshot.
            circuit = override
        } else {
            let (indexData, indexResponse) = try await session.data(from: url(base: base, year: year))
            guard (indexResponse as? HTTPURLResponse)?.statusCode == 200, indexData.count <= 4 * 1024 * 1024 else {
                throw TechnicalPUServerError.localized("The PU index is unavailable on the FIA server.")
            }
            let index = try JSONDecoder().decode(TechnicalPUIndex.self, from: indexData)
            circuit = try index.resolve(eventID: eventID, year: year, override: nil)
        }
        let cache = readCache(base: base, year: year, eventID: eventID, override: override)
        var request = URLRequest(url: try url(base: base, year: year, circuit: circuit))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if cache?.circuit == circuit, let etag = cache?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if response.statusCode == 304, let cache, cache.circuit == circuit { return cache.data }
        guard response.statusCode == 200, data.count <= 4 * 1024 * 1024 else {
            throw TechnicalPUServerError.localized("PU data is unavailable for this circuit on the FIA server.")
        }
        _ = try TechnicalPUServerDocument.decode(data, year: year, circuit: circuit)
        let saved = TechnicalPUCache(circuit: circuit, etag: response.value(forHTTPHeaderField: "ETag"), data: data)
        let target = cacheURL(base: base, year: year, eventID: eventID, override: override)
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(saved).write(to: target, options: .atomic)
        } catch {
            // A disk-cache failure must not discard valid freshly downloaded data.
            appLog("Technical PU cache: \(error.localizedDescription)")
        }
        return data
    }
}
