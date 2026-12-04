import Foundation
import Combine
import CryptoKit

// Both the original local team model and live FIA teams can drive the same
// renderer. Geometry, lights, depth peeling and gestures stay in that renderer.
@MainActor protocol TechnicalCarTeamAppearance {
    var id: String { get }
    var colorHex: String { get }
    var highlightedParts: Set<String> { get }
    var appearanceRevision: String { get }
}
// Only installed geometry metadata and its palette are decoded here. Race
// identity, declarations and PU usage always come from the server.
nonisolated private struct TechnicalSceneAssets: Decodable {
    nonisolated struct Team: Decodable {
        let id: String
        let name: String
        let colorHex: String
    }
    let modelResource: String
    let modelParts: [String]
    let teams: [Team]
}

nonisolated struct TechnicalFIAUpdatesPayload: Decodable, Sendable {
    nonisolated struct Event: Decodable, Sendable { let id: String; let year: Int }
    nonisolated struct Source: Decodable, Sendable {
        let documentNumber: Int
        let date: String
        let path: String
        let sha256: String
    }
    nonisolated struct Update: Decodable, Sendable {
        let id: String
        let component: String
        let reason: String
        let geometry: String
        let description: String
        let sourcePage: Int
        let parts: [String]
        let mappingNote: String
        let mappingStatus: String
    }
    nonisolated struct Team: Decodable, Sendable {
        let id: String
        let name: String
        let officialName: String
        let updates: [Update]
        let explicitNoUpdates: Bool?
    }
    let schemaVersion: Int
    let event: Event
    let eventName: String
    let asOfDate: String
    let source: Source
    let modelResource: String
    let modelParts: [String]
    let teams: [Team]

    static func decode(_ data: Data, year: Int, circuit: String) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: data)
        let known = Set(value.modelParts)
        guard value.schemaVersion == 2, value.event.year == year, value.event.id == circuit,
              !value.modelResource.isEmpty, !known.isEmpty, known.count == value.modelParts.count,
              !value.teams.isEmpty, Set(value.teams.map(\.id)).count == value.teams.count,
              value.source.documentNumber > 0, value.source.sha256.count == 64,
              TechnicalPUServerDocument.calendarDate(value.asOfDate) != nil else {
            throw TechnicalPUServerError.localized("The FIA update report is invalid or belongs to another GP.")
        }
        for team in value.teams {
            guard !team.id.isEmpty, !team.name.isEmpty,
                  !team.updates.isEmpty || team.explicitNoUpdates == true,
                  team.updates.isEmpty || team.explicitNoUpdates != true,
                  Set(team.updates.map(\.id)).count == team.updates.count else {
                throw TechnicalPUServerError.localized("A team declaration is incomplete.")
            }
            for update in team.updates {
                guard !update.id.isEmpty, !update.component.isEmpty, !update.reason.isEmpty,
                      !update.geometry.isEmpty, !update.description.isEmpty, update.sourcePage > 0,
                      Set(update.parts).isSubset(of: known),
                      update.mappingStatus == "representative" || update.mappingStatus == "unmapped",
                      update.mappingStatus != "unmapped" || update.parts.isEmpty,
                      update.mappingStatus != "representative" || !update.parts.isEmpty else {
                    throw TechnicalPUServerError.localized("An update or its 3D model association is invalid.")
                }
            }
        }
        return value
    }
}

@MainActor struct TechnicalFIAUpdate: Identifiable {
    nonisolated let id: String
    let component: String
    let reason: String
    let geometry: String
    let description: String
    let sourcePage: Int
    let mappingNote: String
    let parts: [String]
}
@MainActor struct TechnicalFIAUpdatesTeam: Identifiable, TechnicalCarTeamAppearance {
    nonisolated let id: String
    let name: String
    let officialName: String
    let colorHex: String
    let appearanceRevision: String
    let updates: [TechnicalFIAUpdate]
    var highlightedParts: Set<String> { Set(updates.flatMap(\.parts)) }
    func updates(for part: String) -> [TechnicalFIAUpdate] { updates.filter { $0.parts.contains(part) } }
}
@MainActor struct TechnicalFIAUpdatesDocument {
    let event: TechnicalFIAUpdatesPayload.Event
    let source: TechnicalFIAUpdatesPayload.Source
    let modelResource: String
    let modelParts: [String]
    let teams: [TechnicalFIAUpdatesTeam]
    let title: String
}

nonisolated private struct TechnicalFIAUpdatesCache: Codable {
    let etag: String?
    let data: Data
}

actor TechnicalFIAUpdatesServer {
    static let shared = TechnicalFIAUpdatesServer()
    private func file(base: String, year: Int, circuit: String) -> URL {
        let key = "\(base)|\(year)|\(circuit)"
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FIAResources/CarUpdates", isDirectory: true).appendingPathComponent(hash + ".json")
    }
    private func cache(base: String, year: Int, circuit: String) -> TechnicalFIAUpdatesCache? {
        guard let bytes = try? Data(contentsOf: file(base: base, year: year, circuit: circuit)),
              let cache = try? JSONDecoder().decode(TechnicalFIAUpdatesCache.self, from: bytes),
              (try? TechnicalFIAUpdatesPayload.decode(cache.data, year: year, circuit: circuit)) != nil else { return nil }
        return cache
    }
    func cached(base: String, year: Int, circuit: String) -> Data? { cache(base: base, year: year, circuit: circuit)?.data }
    func fetch(base: String, year: Int, circuit: String) async throws -> Data {
        guard var components = URLComponents(string: base), let scheme = components.scheme,
              ["http", "https"].contains(scheme), components.host != nil else { throw URLError(.badURL) }
        var prefix = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if prefix.isEmpty { prefix = "v1" }
        components.path = "/\(prefix)/fia/car-updates"
        components.fragment = nil
        components.queryItems = [URLQueryItem(name: "year", value: String(year)), URLQueryItem(name: "circuit", value: circuit)]
        guard let url = components.url else { throw URLError(.badURL) }
        let cached = cache(base: base, year: year, circuit: circuit)
        var request = URLRequest(url: url)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let etag = cached?.etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        let config = URLSessionConfiguration.serverEphemeral
        config.timeoutIntervalForRequest = 8; config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if response.statusCode == 304, let cached { return cached.data }
        guard response.statusCode == 200, data.count <= 8 * 1024 * 1024 else {
            throw TechnicalPUServerError.localized("Car Presentation report unavailable for this GP. Check its generation on the FIA server.")
        }
        _ = try TechnicalFIAUpdatesPayload.decode(data, year: year, circuit: circuit)
        let target = file(base: base, year: year, circuit: circuit)
        do {
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(TechnicalFIAUpdatesCache(etag: response.value(forHTTPHeaderField: "ETag"), data: data)).write(to: target, options: .atomic)
        } catch { appLog("Technical FIA updates cache: \(error.localizedDescription)") }
        return data
    }
}

@MainActor final class TechnicalFIAUpdatesState: ObservableObject {
    @Published private(set) var document: TechnicalFIAUpdatesDocument?
    @Published private(set) var isLoading = false
    @Published private(set) var available = false
    @Published private(set) var error: String?
    @Published private(set) var loadedEventID: String?
    private var assets: TechnicalSceneAssets?
    private var token: UUID?
    private var loadedKey: String?
    private var lastSuccess: Date?

    func prepareAssets() throws {
        guard assets == nil else { return }
        // Only geometry metadata and the app's existing team palette are reused.
        // No declared updates from this bundled prototype are adopted.
        let resources = Bundle.main.resourceURL.flatMap { root in
            FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants])?.allObjects as? [URL]
        } ?? []
        let manifests = resources.filter { $0.pathExtension.lowercased() == "json" }
            .sorted { $0.path < $1.path }
        let value = manifests.lazy.compactMap { url -> TechnicalSceneAssets? in
            guard let bytes = try? Data(contentsOf: url),
                  let candidate = try? JSONDecoder().decode(TechnicalSceneAssets.self, from: bytes),
                  !candidate.modelParts.isEmpty,
                  (try? TechnicalSceneResources.url(candidate.modelResource, extension: "obj")) != nil else { return nil }
            return candidate
        }.first
        guard let value else {
            throw TechnicalPUServerError.localized("The bundled 3D model manifest could not be found.")
        }
        assets = value
        document = blank(circuit: "", year: TechnicalPUServerConfig.year)
    }

    private func blank(circuit: String, year: Int) -> TechnicalFIAUpdatesDocument? {
        guard let assets else { return nil }
        return TechnicalFIAUpdatesDocument(event: .init(id: circuit, year: year),
            source: .init(documentNumber: 0, date: "", path: "", sha256: ""),
            modelResource: assets.modelResource, modelParts: assets.modelParts,
            teams: assets.teams.map { .init(id: $0.id, name: $0.name, officialName: $0.name, colorHex: $0.colorHex,
                                           appearanceRevision: "unavailable|" + circuit, updates: []) }, title: circuit)
    }

    private func adopt(_ data: Data, year: Int, circuit: String) throws {
        guard let assets else { throw URLError(.cannotParseResponse) }
        let payload = try TechnicalFIAUpdatesPayload.decode(data, year: year, circuit: circuit)
        guard payload.modelResource == assets.modelResource else {
            throw TechnicalPUServerError.localized("The report uses a different 3D model from the installed one.")
        }
        let teams = payload.teams.map { remote -> TechnicalFIAUpdatesTeam in
            let identity = TechnicalPUInventoryCategory.normalized(remote.id)
            let local = assets.teams.first { team in
                let keys = [team.id, team.name].map(TechnicalPUInventoryCategory.normalized)
                return keys.contains { key in
                    key == identity || (key.count > 3 && identity.contains(key)) || (identity.count > 3 && key.contains(identity))
                }
            }
            return .init(id: remote.id, name: remote.name,
                         officialName: remote.officialName, colorHex: local?.colorHex ?? "#B0B0B0",
                         appearanceRevision: circuit + "|" + payload.source.sha256,
                         updates: remote.updates.map { .init(id: circuit + "|" + $0.id, component: $0.component,
                            reason: $0.reason, geometry: $0.geometry, description: $0.description,
                            sourcePage: $0.sourcePage, mappingNote: $0.mappingNote, parts: $0.parts) })
        }
        document = .init(event: payload.event, source: payload.source, modelResource: assets.modelResource,
                         modelParts: assets.modelParts, teams: teams, title: payload.eventName)
        available = true; loadedEventID = circuit
    }

    func load(base: String, year: Int, circuit: String, hasSubmission: Bool, force: Bool = false,
              isCurrent: @MainActor () -> Bool = { true }) async {
        guard isCurrent() else { return }
        let key = "\(base)|\(year)|\(circuit)"
        if !force, loadedKey == key, let lastSuccess, Date().timeIntervalSince(lastSuccess) < 60 {
            token = UUID(); isLoading = false
            return
        }
        let requestToken = UUID(); token = requestToken
        isLoading = true; error = nil
        defer { if token == requestToken { isLoading = false } }
        guard hasSubmission else {
            document = blank(circuit: circuit, year: year); available = false; loadedEventID = nil
            loadedKey = nil; lastSuccess = nil
            error = TechnicalL10n.string("No Car Presentation report published for this GP.")
            return
        }
        if loadedKey != key {
            document = blank(circuit: circuit, year: year); available = false; loadedEventID = nil
            loadedKey = nil; lastSuccess = nil
        }
        if loadedKey != key, let data = await TechnicalFIAUpdatesServer.shared.cached(base: base, year: year, circuit: circuit),
           !Task.isCancelled, token == requestToken, isCurrent() {
            do { try adopt(data, year: year, circuit: circuit); loadedKey = key; lastSuccess = nil }
            catch { appLog("Technical FIA cached declaration: \(error.localizedDescription)") }
        }
        do {
            let data = try await TechnicalFIAUpdatesServer.shared.fetch(base: base, year: year, circuit: circuit)
            try Task.checkCancellation()
            guard token == requestToken, isCurrent() else { return }
            try adopt(data, year: year, circuit: circuit)
            loadedKey = key; lastSuccess = Date(); error = nil
        } catch {
            guard !Task.isCancelled, token == requestToken, isCurrent() else { return }
            if loadedEventID != circuit || loadedKey != key {
                document = blank(circuit: circuit, year: year); available = false; loadedEventID = nil
                loadedKey = nil; lastSuccess = nil
            }
            self.error = available
                ? TechnicalL10n.string("Keeping the last valid FIA data. ") + error.localizedDescription
                : error.localizedDescription
            appLog("Technical FIA updates: \(error.localizedDescription)")
        }
    }
}
