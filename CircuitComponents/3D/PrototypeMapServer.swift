import Foundation
import CryptoKit

// The server's catalogue is authoritative. Local files are verified HTTP caches,
// never bundled maps, imported archives, or guessed circuit-name aliases.
actor PrototypeMapServer {
    static let shared = PrototypeMapServer()
    /// `parts` et `part_sha256` : fichiers découpés en tranches de 6 MiB (`?part=1…N`), car l'enveloppe plafonne une réponse à 10 Mo.
    nonisolated struct FileInfo: Codable { let size: Int; let sha256: String; let parts: Int?; let part_sha256: [String]? }
    nonisolated struct Entry: Codable {
        let id: String
        let year: Int
        let circuit: String
        let status: String
        let prepared_status: String?
        let files: [String: FileInfo]?
    }
    nonisolated struct Catalogue: Codable { let status: String; let circuits: [Entry] }
    private var flatMap: CircuitPreparedMap?
    private var flatIdentity: (base: String, circuit: String, x: [Double], y: [Double])?
    private var downloads: [String: Task<Data, Error>] = [:]
    private var decodedEnvironment: (id: String, value: M3DEnvironment)?
    private var cacheGeneration = UUID()
    private var catalogue: Catalogue?
    private var catalogueBase: String?
    private var synchronization: Task<Bool, Never>?
    private var synchronizedAt: Date?

    nonisolated static func root() -> URL {
        let hostKey = SHA256.hash(data: Data(AppServerConfig.dataServerBaseURL.utf8))
            .map { String(format: "%02x", $0) }.joined()
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PrototypeServerMaps/" + hostKey, isDirectory: true)
    }
    nonisolated static var keepsDownloads: Bool {
        UserDefaults.standard.object(forKey: "keepCircuit3DDownloads") as? Bool ?? true
    }
    nonisolated static func assetRoot(persistent: Bool? = nil) -> URL {
        if persistent ?? keepsDownloads { return root() }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("PrototypeServerMaps/" + root().lastPathComponent,isDirectory: true)
    }
    nonisolated private static func storageParent(persistent: Bool) -> URL {
        let directory: FileManager.SearchPathDirectory = persistent ? .applicationSupportDirectory : .cachesDirectory
        return FileManager.default.urls(for: directory,in: .userDomainMask)[0]
            .appendingPathComponent("PrototypeServerMaps",isDirectory: true)
    }
    func changePersistence(to persistent: Bool) throws {
        let source = Self.storageParent(persistent: !persistent), target = Self.storageParent(persistent: persistent)
        for host in (try? FileManager.default.contentsOfDirectory(at: source,includingPropertiesForKeys: nil)) ?? [] {
            for file in (try? FileManager.default.contentsOfDirectory(at: host,includingPropertiesForKeys: nil)) ?? []
                where (file.lastPathComponent.hasSuffix("-map.svg") || file.lastPathComponent.hasSuffix("-scene.json")) {
                let folder = target.appendingPathComponent(host.lastPathComponent,isDirectory: true)
                try FileManager.default.createDirectory(at: folder,withIntermediateDirectories: true)
                let destination = folder.appendingPathComponent(file.lastPathComponent)
                if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: file) }
                else { try FileManager.default.moveItem(at: file,to: destination) }
            }
        }
    }
    func invalidateFlatBackground() { flatMap = nil; flatIdentity = nil }
    func invalidateDownloads() {
        cacheGeneration = UUID()
        synchronization?.cancel(); synchronization = nil; synchronizedAt = nil
        for task in downloads.values { task.cancel() }; downloads.removeAll()
        decodedEnvironment = nil; flatMap = nil; flatIdentity = nil
        catalogue = nil; catalogueBase = nil
    }
    func removeDownloads() throws {
        invalidateDownloads()
        for parent in [Self.storageParent(persistent: true),Self.storageParent(persistent: false)] {
            for host in (try? FileManager.default.contentsOfDirectory(at: parent,includingPropertiesForKeys: nil)) ?? [] {
                for file in (try? FileManager.default.contentsOfDirectory(at: host,includingPropertiesForKeys: nil)) ?? []
                    where (file.lastPathComponent.hasSuffix("-map.svg") || file.lastPathComponent.hasSuffix("-scene.json")) {
                    try FileManager.default.removeItem(at: file)
                }
            }
        }
    }
    nonisolated static func cachedCollection() throws -> FIACircuitCollection {
        let data = try Data(contentsOf: root().appendingPathComponent("circuits-2026.json"))
        return try JSONDecoder().decode(FIACircuitCollection.self, from: data)
    }
    private func fetch(_ endpoint: String, server: String? = nil) async throws -> Data {
        let base = (server ?? AppServerConfig.dataServerBaseURL).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/v1/" + endpoint) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.timeoutInterval = 120
        let (data, response): (Data, URLResponse)
        do { (data, response) = try await CircuitTransfer.data(for: request, network: URLSession.shared) }
        catch {
            #if DEBUG
            print("Prototype server maps: \(url.absoluteString) signer=\(ServerEnvironment.current.signer != nil) host=\(ServerEnvironment.current.host) layout=\(ServerEnvironment.current.layout) → \(error)")
            #endif
            throw error
        }
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw CircuitLocationError.message("Serveur 3D indisponible ou synchronisation incomplète. Vérifier /v1/maps sur le port 8004.")
        }
        return data
    }
    private func refreshCatalogue(persist: Bool = true) async throws -> Catalogue {
        let commitToken = AppDownloadCommit.shared.token
        let base = AppServerConfig.dataServerBaseURL
        let data = try await fetch("maps",server: base)
        let value = try JSONDecoder().decode(Catalogue.self, from: data)
        guard value.status == "ready" else {
            throw CircuitLocationError.message("Le serveur prépare encore les cartes : \(value.status). Toutes les cartes doivent être synchronisées.")
        }
        guard base == AppServerConfig.dataServerBaseURL else { throw CancellationError() }
        if persist {
            try AppDownloadCommit.shared.write(token: commitToken) {
                try FileManager.default.createDirectory(at: Self.root(),withIntermediateDirectories: true)
                try JSONEncoder().encode(value).write(to: Self.root().appendingPathComponent("catalogue.json"),options: .atomic)
            }
            catalogue = value; catalogueBase = base
        }
        return value
    }
    private func asset(_ name: String, entry: Entry) async throws -> Data {
        let started=Date()
        let commitToken = AppDownloadCommit.shared.token
        guard entry.year == 2026, entry.status == "ready",
              entry.id.range(of: "^[a-z0-9-]+$", options: .regularExpression) != nil,
              let info = entry.files?[name], info.size > 0, info.sha256.count == 64 else {
            throw CircuitLocationError.message("Ressource 2026 absente du catalogue serveur.")
        }
        let generation = cacheGeneration
        let directory = (name == "map.svg" || name == "scene.json") ? Self.assetRoot() : Self.root()
        let path = directory.appendingPathComponent(info.sha256 + "-" + name)
        func checked(_ data: Data) -> Bool {
            data.count == info.size && SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() == info.sha256
        }
        if let cached = try? Data(contentsOf: path), checked(cached) {
            if name == "scene.json" {
                let message="MAP_ASSET revision=ground-strokes-v1 cache=hit bytes=\(cached.count) seconds=\(Date().timeIntervalSince(started))"
                await MainActor.run { CircuitPerformanceDiagnostics.shared.log(message) }
            }
            return cached
        }
        let server = AppServerConfig.dataServerBaseURL
        let key = server + "|" + info.sha256 + "|" + name
        let job: Task<Data, Error>
        if let pending = downloads[key] { job = pending }
        else {
            job = Task {
                if name == "map.svg" || name == "scene.json", let gz = entry.files?[name + ".gz"] {
                    return try await self.downloadGzipped(name + ".gz", info: gz, entry: entry, server: server)
                }
                return try await self.fetch("maps/\(entry.id)/\(name)",server: server)
            }
            downloads[key] = job
        }
        defer { downloads[key] = nil }
        let bytes = try await job.value
        guard server == AppServerConfig.dataServerBaseURL, generation == cacheGeneration else { throw CancellationError() }
        guard checked(bytes) else { throw CircuitLocationError.message("Ressource 3D corrompue : empreinte SHA-256 incorrecte.") }
        let currentDirectory = (name == "map.svg" || name == "scene.json") ? Self.assetRoot() : Self.root()
        try AppDownloadCommit.shared.write(token: commitToken) {
            try FileManager.default.createDirectory(at: currentDirectory, withIntermediateDirectories: true)
            try bytes.write(to: currentDirectory.appendingPathComponent(path.lastPathComponent), options: .atomic)
        }
        if name == "scene.json" {
            let message="MAP_ASSET revision=ground-strokes-v1 cache=download bytes=\(bytes.count) seconds=\(Date().timeIntervalSince(started))"
            await MainActor.run { CircuitPerformanceDiagnostics.shared.log(message) }
        }
        return bytes
    }
    /// Fichier `.gz` en tranches : chaque tranche et le total sont vérifiés (SHA-256), puis le contenu est décompressé.
    func downloadGzipped(_ name: String, info: FileInfo, entry: Entry, server: String) async throws -> Data {
        guard let parts = info.parts, parts > 0, let hashes = info.part_sha256, hashes.count == parts else {
            throw CircuitLocationError.message("Catalogue sans tranches pour \(name).")
        }
        func hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
        var packed = Data(capacity: info.size)
        for part in 1...parts {
            var piece: Data?
            // Réseau instable (coupures en cours de tranche) : six essais, attente croissante jusqu'à 8 s.
            for attempt in 0..<6 where piece == nil {
                try Task.checkCancellation()
                if let data = try? await fetch("maps/\(entry.id)/\(name)?part=\(part)", server: server), hex(data) == hashes[part - 1] { piece = data }
                else if attempt < 5 { try await Task.sleep(for: .seconds(min(8, 1 << attempt))) }
            }
            guard let piece else { throw CircuitLocationError.message("Tranche \(part)/\(parts) de \(name) refusée par le serveur ou corrompue.") }
            packed.append(piece)
        }
        guard packed.count == info.size, hex(packed) == info.sha256 else {
            throw CircuitLocationError.message("\(name) corrompu : taille ou empreinte SHA-256 incorrecte.")
        }
        return try Self.gunzip(packed)
    }
    /// gzip (RFC 1952) : en-tête et pied retirés, le reste est du DEFLATE brut.
    nonisolated static func gunzip(_ data: Data) throws -> Data {
        let b = [UInt8](data)
        guard b.count > 18, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { throw URLError(.cannotDecodeContentData) }
        var offset = 10
        let flags = b[3]
        if flags & 4 != 0 { guard offset + 2 <= b.count else { throw URLError(.cannotDecodeContentData) }; offset += 2 + Int(b[offset]) + Int(b[offset + 1]) << 8 }
        for flag: UInt8 in [8, 16] where flags & flag != 0 {
            while offset < b.count, b[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 2 != 0 { offset += 2 }
        guard offset < b.count - 8 else { throw URLError(.cannotDecodeContentData) }
        return try (Data(b[offset..<(b.count - 8)]) as NSData).decompressed(using: .zlib) as Data
    }
    func synchronize() async -> Bool {
        if let synchronization { return await synchronization.value }
        if let synchronizedAt, Date().timeIntervalSince(synchronizedAt) < 60 { return false }
        let task = Task { await self.performSynchronization() }
        synchronization = task
        let changed = await task.value
        if !task.isCancelled { synchronization = nil; synchronizedAt = Date() }
        return changed
    }
    private func performSynchronization() async -> Bool {
        let commitToken = AppDownloadCommit.shared.token
        do {
            let base = AppServerConfig.dataServerBaseURL
            let previous = (try? Data(contentsOf: Self.root().appendingPathComponent("catalogue.json")))
                .flatMap { try? JSONDecoder().decode(Catalogue.self, from: $0) }
            let value = try await refreshCatalogue(persist: false)
            var obsoleteFiles: [URL] = []
            if let previous {
                for entry in value.circuits where entry.year == 2026 && entry.status == "ready" {
                    guard let old = previous.circuits.first(where: { $0.id == entry.id }) else { continue }
                    for name in ["map.svg", "scene.json"] {
                        guard let oldInfo = old.files?[name], let newInfo = entry.files?[name] else { continue }
                        let oldFiles = [Self.assetRoot(persistent: true), Self.assetRoot(persistent: false)]
                            .map { $0.appendingPathComponent(oldInfo.sha256 + "-" + name) }
                            .filter { FileManager.default.fileExists(atPath: $0.path) }
                        guard !oldFiles.isEmpty else { continue }
                        _ = try await asset(name, entry: entry)
                        if newInfo.sha256 != oldInfo.sha256 { obsoleteFiles.append(contentsOf: oldFiles) }
                    }
                }
            }
            var records: [[String: Any]] = []
            for entry in value.circuits where entry.year == 2026 && entry.status == "ready" {
                let bytes = try await asset("fia_circuits.json", entry: entry)
                let collection = try JSONDecoder().decode(FIACircuitCollection.self, from: bytes)
                guard collection.circuits.count == 1, let circuit = collection.circuits.first,
                      circuit.metadata.year == entry.year, circuit.metadata.circuit == entry.circuit else {
                    throw CircuitLocationError.message("Identité FIA incompatible avec la carte du serveur.")
                }
                let object = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
                guard let raw = (object?["circuits"] as? [[String: Any]])?.first else { throw URLError(.cannotParseResponse) }
                records.append(raw)
            }
            guard !records.isEmpty else { throw CircuitLocationError.message("Aucune carte 2026 publiée par le serveur.") }
            try Task.checkCancellation()
            guard base == AppServerConfig.dataServerBaseURL else { throw CancellationError() }
            let bytes = try JSONSerialization.data(withJSONObject: ["circuits": records], options: [.sortedKeys])
            let destination = Self.root().appendingPathComponent("circuits-2026.json")
            let changed = (try? Data(contentsOf: destination)) != bytes
            try AppDownloadCommit.shared.write(token: commitToken) {
                try FileManager.default.createDirectory(at: Self.root(), withIntermediateDirectories: true)
                try bytes.write(to: destination, options: .atomic)
                try JSONEncoder().encode(value).write(to: Self.root().appendingPathComponent("catalogue.json"), options: .atomic)
                for file in obsoleteFiles { try? FileManager.default.removeItem(at: file) }
            }
            catalogue = value; catalogueBase = base
            return changed
        } catch {
            #if DEBUG
            print("Prototype server maps: \(error.localizedDescription)")
            #endif
            return false
        }
    }
    private func mapEntry(for circuit: FIACircuit) async throws -> Entry {
        guard circuit.metadata.year == 2026 else { throw CircuitLocationError.message("La 3D est disponible uniquement pour 2026.") }
        let value: Catalogue
        if let saved = catalogue, catalogueBase == AppServerConfig.dataServerBaseURL { value = saved }
        else if let bytes = try? Data(contentsOf: Self.root().appendingPathComponent("catalogue.json")),
                let saved = try? JSONDecoder().decode(Catalogue.self,from: bytes), saved.status == "ready" {
            catalogue = saved; catalogueBase = AppServerConfig.dataServerBaseURL; value = saved
        } else { value = try await refreshCatalogue() }
        let matches = value.circuits.filter { $0.year == 2026 && $0.circuit == circuit.metadata.circuit }
        guard matches.count == 1, let entry = matches.first else { throw CircuitLocationError.message("Carte exacte absente du catalogue serveur.") }
        return entry
    }
    func cachedBackground(for circuit: FIACircuit) -> CircuitPreparedMap? {
        guard let identity = flatIdentity, identity.base == AppServerConfig.dataServerBaseURL,
              identity.circuit == circuit.menuID, identity.x == circuit.track.spline.controlX,
              identity.y == circuit.track.spline.controlY else { return nil }
        return flatMap
    }
    func background(for circuit: FIACircuit) async throws -> CircuitPreparedMap {
        // Exactly the original Formulive .f1maps loader and reveal strokes.
        // FIA application exports are served directly by the map server (8004).
        let commitToken = AppDownloadCommit.shared.token
        let base = AppServerConfig.dataServerBaseURL
        let reference = BSplineEvaluator.sample(spline: circuit.track.spline,samples: 128)
        if let local = try? await CircuitMapLoader.shared.load(root: CircuitFIAFiles.root,
            year: circuit.metadata.year,circuit: circuit.metadata.circuit,event: circuit.metadata.event,
            allowReview: CIRCUIT_MAP_ALLOW_NEEDS_REVIEW,trackReference: reference) {
            try AppDownloadCommit.shared.write(token: commitToken) {
                flatMap = local
                flatIdentity = (base,circuit.menuID,circuit.track.spline.controlX,circuit.track.spline.controlY)
            }
            refreshBackgroundOnce(circuit, base: base)
            return local
        }
        let entry = await CircuitFIASync.shared.synchronizeMap(year: circuit.metadata.year, circuit: circuit.metadata.circuit,
                                                               event: circuit.metadata.event, base: base)
        if entry { await CircuitMapLoader.shared.invalidate() }
        guard let map = try await CircuitMapLoader.shared.load(root: CircuitFIAFiles.root,
            year: circuit.metadata.year,circuit: circuit.metadata.circuit,event: circuit.metadata.event,
            allowReview: CIRCUIT_MAP_ALLOW_NEEDS_REVIEW,trackReference: reference) else {
            throw CircuitLocationError.message("Fond 2D d’origine absent : vérifier l'entrée de ce circuit dans /v1/fia/maps.")
        }
        try Task.checkCancellation()
        try AppDownloadCommit.shared.write(token: commitToken) {
            flatMap = map
            flatIdentity = (AppServerConfig.dataServerBaseURL,circuit.menuID,circuit.track.spline.controlX,circuit.track.spline.controlY)
        }
        return map
    }
    private var refreshedBackgrounds = Set<String>()
    /// Une fois par lancement et par circuit : si le serveur publie un fond plus récent, il remplace l'ancien puis l'écran le recharge.
    private func refreshBackgroundOnce(_ circuit: FIACircuit, base: String) {
        guard refreshedBackgrounds.insert(base + "|" + circuit.menuID).inserted else { return }
        let metadata = circuit.metadata
        Task {
            guard await CircuitFIASync.shared.synchronizeMap(year: metadata.year, circuit: metadata.circuit, event: metadata.event, base: base) else { return }
            await CircuitMapLoader.shared.invalidate()
            await self.invalidateFlatBackground()
            await MainActor.run { NotificationCenter.default.post(name: .appFIAResourcesUpdated, object: nil) }
        }
    }
    func solarLocation(for circuit: FIACircuit) async throws -> M3DSolarLocation {
        let entry = try await mapEntry(for: circuit)
        let bytes = try await asset("source_manifest.json", entry: entry)
        let reference = try JSONDecoder().decode(M3DGeographicManifest.self, from: bytes)
        return try M3DSolarLocation(originLonLat: reference.originLonLat)
    }
    func environment(for circuit: FIACircuit) async throws -> M3DEnvironment {
        var entry = try await mapEntry(for: circuit)
        if entry.files?["scene.json"] == nil {
            _ = try await refreshCatalogue()
            entry = try await mapEntry(for: circuit)
        }
        while entry.files?["scene.json"] == nil && entry.prepared_status == "preparing" {
            try Task.checkCancellation()
            try await Task.sleep(for: .seconds(2))
            _ = try await refreshCatalogue()
            entry = try await mapEntry(for: circuit)
        }
        guard entry.files?["scene.json"] != nil else {
            throw CircuitLocationError.message("Le serveur prépare la scène 3D. Démarrer RunPreparedServer.py sur le port 8004 ; la vue 2D reste disponible.")
        }
        let base = AppServerConfig.dataServerBaseURL, generation = cacheGeneration
        let identity = base + "|" + entry.id + "|" + (entry.files?["scene.json"]?.sha256 ?? "")
        if let cached = decodedEnvironment, cached.id == identity { return cached.value }
        let bytes = try await asset("scene.json", entry: entry)
        let preparedAt=Date()
        var decoded = try await Task.detached(priority: .userInitiated) { try M3DEnvironment.loadPrepared(bytes) }.value
        let message="ENV_PREPARE revision=ground-strokes-v1 seconds=\(String(format: "%.2f",Date().timeIntervalSince(preparedAt))) batches=\(decoded.preparedBuildings?.count ?? 0) grid=\(decoded.terrain.columns)x\(decoded.terrain.rows)"
        await MainActor.run { CircuitPerformanceDiagnostics.shared.log(message) }
        guard decoded.mapping.sourceControlX == circuit.track.spline.controlX,
              decoded.mapping.sourceControlY == circuit.track.spline.controlY else {
            throw CircuitLocationError.message("Carte 3D et spline FIA de versions différentes. Reconnecter le prototype.")
        }
        // Monuments : sans le manifeste géographique, la carte reste celle du serveur.
        if let manifest = try? await asset("source_manifest.json", entry: entry),
           let reference = try? JSONDecoder().decode(M3DGeographicManifest.self, from: manifest) {
            decoded = await M3DLandmarks.adding(to: decoded, originLonLat: reference.originLonLat,
                trackSource: BSplineEvaluator.sample(spline: circuit.track.spline, samples: 1500),
                pitSource: (circuit.pitLane?.points ?? []).filter { $0.count >= 2 }.map { CGPoint(x: $0[0], y: $0[1]) },
                circuit: circuit.metadata.circuit)
            decoded.circuitName = circuit.metadata.circuit
            decoded.originLonLat = reference.originLonLat
        }
        try Task.checkCancellation()
        guard base == AppServerConfig.dataServerBaseURL, generation == cacheGeneration else { throw CancellationError() }
        decodedEnvironment = (identity,decoded)
        return decoded
    }
}
