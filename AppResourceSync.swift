import Foundation
import CryptoKit

// All download writers share a short commit lock. Deletion invalidates in-flight
// transfers, including a transfer that finishes while the settings page is open.
nonisolated final class AppDownloadCommit: @unchecked Sendable {
    static let shared = AppDownloadCommit()
    private let lock = NSLock()
    private var generation = UUID()
    private var suspended = false
    var token: UUID { lock.withLock { generation } }
    func isCurrent(_ token: UUID) -> Bool { lock.withLock { !suspended && token == generation } }
    func beginDeletion() { lock.withLock { generation = UUID(); suspended = true } }
    func endDeletion() { lock.withLock { generation = UUID(); suspended = false } }
    func write(token: UUID, _ body: () throws -> Void) throws {
        try lock.withLock {
            guard !suspended, token == generation else { throw CancellationError() }
            try body()
        }
    }
}

nonisolated struct AppCircuitInfo: Decodable, Sendable {
    let name: String
    let shortName: String
    let country: String
    let countryCode: String
    let city: String
    let length: Double
}

nonisolated enum AppResourceFiles {
    static let allowed = Set(["circuitsData.json", "circuitinfos.json"])
    static var root: URL {
        let server = SHA256.hash(data: Data(AppServerConfig.dataServerBaseURL.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("AppResources/" + server, isDirectory: true)
    }
    static func file(_ name: String) -> URL { root.appendingPathComponent(name) }
    /// The bundle is only a transition fallback. These files can be removed
    /// from Xcode once the HTTP publication is installed and verified.
    static func available(_ name: String) -> URL? {
        guard allowed.contains(name) else { return nil }
        let local = file(name)
        if FileManager.default.fileExists(atPath: local.path) { return local }
        return Bundle.main.url(forResource: (name as NSString).deletingPathExtension, withExtension: "json")
    }
}

nonisolated struct AppResourceVersion: Codable, Sendable {
    let name: String
    let updated_at: String
    let size: Int
    let sha256: String
}
nonisolated struct AppResourceManifest: Decodable, Sendable {
    let schema_version: Int
    let resources: [AppResourceVersion]
    let errors: [String: String]?
}
nonisolated struct AppSyncResult: Sendable {
    let changed: Bool
    let message: String
}

actor AppResourceSync {
    static let shared = AppResourceSync()
    private var pending: Task<AppSyncResult, Never>?
    private var checkedAt: Date?
    private(set) var status = ""

    func cancelDownloads() {
        pending?.cancel(); pending = nil; checkedAt = nil
    }

    func synchronize(force: Bool = false) async -> AppSyncResult {
        if let pending { return await pending.value }
        if !force, let checkedAt, Date().timeIntervalSince(checkedAt) < 60 {
            return AppSyncResult(changed: false, message: status)
        }
        let task = Task { await fetch() }
        pending = task
        let result = await task.value
        if !task.isCancelled { pending = nil; checkedAt = Date(); status = result.message }
        if result.changed {
            await MainActor.run {
                NotificationCenter.default.post(name: .appResourcesUpdated, object: nil)
            }
        }
        return result
    }

    private func fetch() async -> AppSyncResult {
        let token = AppDownloadCommit.shared.token
        let config = URLSessionConfiguration.serverEphemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        var changed = false
        var failures: [String] = []
        do {
            let base = AppServerConfig.dataServerBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard let url = URL(string: base + "/v1/app/resources") else { throw URLError(.badURL) }
            let (bytes, response) = try await CircuitTransfer.data(for: URLRequest(url: url), network: session)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let manifest = try JSONDecoder().decode(AppResourceManifest.self, from: bytes)
            guard manifest.schema_version == 1,
                  Set(manifest.resources.map(\.name)).count == manifest.resources.count else { throw URLError(.cannotParseResponse) }
            for name in AppResourceFiles.allowed where !manifest.resources.contains(where: { $0.name == name }) {
                failures.append(name + " : absent du manifeste serveur")
            }
            for item in manifest.resources {
                do {
                    try Task.checkCancellation()
                    guard AppResourceFiles.allowed.contains(item.name), item.size > 0, item.size < 32 * 1024 * 1024,
                          item.sha256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil else {
                        throw URLError(.cannotParseResponse)
                    }
                    let file = AppResourceFiles.file(item.name)
                    let version = file.appendingPathExtension("version.json")
                    // The authoritative digest is the server's, even if its
                    // timestamp moves backwards (restored backup, clock fix).
                    if let local = try? Data(contentsOf: file, options: .mappedIfSafe), digest(local) == item.sha256 {
                        try AppDownloadCommit.shared.write(token: token) {
                            try JSONEncoder().encode(item).write(to: version, options: .atomic)
                        }
                        continue
                    }
                    guard let download = URL(string: base + "/v1/app/resource/" + item.name) else { throw URLError(.badURL) }
                    var request = URLRequest(url: download, cachePolicy: .reloadIgnoringLocalCacheData)
                    request.setValue("\"" + item.sha256 + "\"", forHTTPHeaderField: "If-Match")
                    let (temporary, response) = try await CircuitTransfer.download(for: request, network: session)
                    defer { try? FileManager.default.removeItem(at: temporary) }
                    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                    let data = try Data(contentsOf: temporary, options: .mappedIfSafe)
                    guard data.count == item.size, digest(data) == item.sha256 else { throw URLError(.cannotDecodeContentData) }
                    if item.name == "circuitsData.json" {
                        let rows = try JSONDecoder().decode([AppCircuitInfo].self, from: data)
                        guard !rows.isEmpty, rows.allSatisfy({ $0.length.isFinite && $0.length > 0 && $0.length < 100 }) else {
                            throw URLError(.cannotParseResponse)
                        }
                    } else {
                        try await MainActor.run {
                            let rows = try JSONDecoder().decode(CircuitFactsCollection.self, from: data)
                            guard !rows.circuits.isEmpty else { throw URLError(.cannotParseResponse) }
                        }
                    }
                    try Task.checkCancellation()
                    try AppDownloadCommit.shared.write(token: token) {
                        try FileManager.default.createDirectory(at: AppResourceFiles.root, withIntermediateDirectories: true)
                        try data.write(to: file, options: .atomic)
                        try JSONEncoder().encode(item).write(to: version, options: .atomic)
                    }
                    changed = true
                } catch is CancellationError { throw CancellationError() }
                catch { failures.append(item.name + " : " + error.localizedDescription) }
            }
        } catch is CancellationError {
            return AppSyncResult(changed: false, message: "Vérification annulée.")
        } catch { failures.append(error.localizedDescription) }
        return AppSyncResult(changed: changed, message: failures.isEmpty
            ? "Données à jour. Dernière vérification : " + Date().formatted(AppTimeZone.dateTime.hour().minute())
            : "Copies locales conservées. " + failures.joined(separator: " ; "))
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

extension Notification.Name {
    static let appResourcesUpdated = Notification.Name("FormuliveAppResourcesUpdated")
    static let appCircuitCatalogueUpdated = Notification.Name("FormuliveCircuitCatalogueUpdated")
    static let appFIAResourcesUpdated = Notification.Name("FormuliveFIAResourcesUpdated")
    static let appDownloadsRemoved = Notification.Name("FormuliveAppDownloadsRemoved")
}

actor AppStartupSync {
    static let shared = AppStartupSync()
    private var performed = false
    func run(year: Int) async {
        guard !performed else { return }
        performed = true
        let token = AppDownloadCommit.shared.token
        // No view waits for this task: readers use local files immediately.
        _ = await AppResourceSync.shared.synchronize()
        guard AppDownloadCommit.shared.isCurrent(token) else { return }
        let cachedYears = Set(CircuitFIAFiles.files(named: "fia_calibration.json").compactMap {
            Int($0.deletingLastPathComponent().lastPathComponent)
        } + CircuitFIAFiles.mapFiles().compactMap { Int($0.deletingLastPathComponent().lastPathComponent) })
        var changed = false
        for year in cachedYears.union([year]).sorted() {
            let hasMap = FileManager.default.fileExists(atPath: CircuitFIAFiles.file(year: year, name: "CircuitMaps_\(year).f1maps").path)
            let updated = await CircuitFIASync.shared.synchronize(year: year,
                base: AppServerConfig.dataServerBaseURL, includeMaps: hasMap)
            guard AppDownloadCommit.shared.isCurrent(token) else { return }
            changed = changed || updated
        }
        if changed {
            await PrototypeMapServer.shared.invalidateFlatBackground()
            await CircuitMapLoader.shared.invalidate()
            await MainActor.run {
                CircuitCalibrationLibrary.invalidate()
                NotificationCenter.default.post(name: .appFIAResourcesUpdated, object: nil)
            }
        }
        // Catalogue only: no download of all 3D scenes at launch.
        if await PrototypeMapServer.shared.synchronize() {
            await MainActor.run { NotificationCenter.default.post(name: .appCircuitCatalogueUpdated, object: nil) }
        }
    }
}
