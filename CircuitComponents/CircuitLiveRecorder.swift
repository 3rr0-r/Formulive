// CircuitLiveRecorder.swift — enregistre la séance en direct dès le lancement de l'app, quel que soit l'onglet.
// Le CircuitView lit ensuite cet enregistrement comme s'il interrogeait le serveur.
import Foundation
import Observation

@MainActor
@Observable
final class CircuitLiveRecorder {
    static let shared = CircuitLiveRecorder()

    /// Séance enregistrée (en cours, ou terminée tant qu'aucune autre ne la remplace).
    private(set) var session: CircuitSessionOption?
    /// Séance réellement en direct : c'est elle que le CircuitView sélectionne.
    private(set) var liveSession: CircuitSessionOption?

    @ObservationIgnored private var store = CircuitLiveStore()
    /// Positions d'avant l'arrivée, par minute depuis le plancher (réponse brute compressée).
    @ObservationIgnored private var history: [Int: Data] = [:]
    @ObservationIgnored private var historyFloor = Date.distantPast
    @ObservationIgnored private var recording: Task<Void, Never>?
    @ObservationIgnored private var scope: CircuitDataRequestScope?
    /// Aucune ligne servie et le serveur répond 404 : le CircuitView passe aux archives.
    @ObservationIgnored private var unavailable = false
    @ObservationIgnored private var lastError: Error?

    /// Fenêtre dans laquelle le serveur peut servir un direct : avant-séance et longs drapeaux rouges compris.
    nonisolated static func mayBeLive(_ session: CircuitSessionOption, at now: Date) -> Bool {
        guard session.is_cancelled != true, let start = session.startDate, let end = session.endDate else { return false }
        return now >= start.addingTimeInterval(-1800) && now < end.addingTimeInterval(4 * 3600)
    }

    /// Boucle de l'app : repère la séance en cours et l'enregistre.
    func run() async {
        while !Task.isCancelled {
            if let found = await currentSession(), found.id != session?.id { record(found) }
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }

    private func currentSession() async -> CircuitSessionOption? {
        let now = Date()
        var filters = [URLQueryItem(name: "year", value: String(Calendar.current.component(.year, from: now)))]
        #if DEBUG
        let simulated = ProcessInfo.processInfo.environment["FORMULIVE_LIVE_SIM_SESSION"].flatMap(Int.init)
        if let simulated { filters = [URLQueryItem(name: "session_key", value: String(simulated))] }
        #endif
        do {
            let url = try CircuitLocalURL.make(base: CircuitLiveTimingConfig.baseURL, endpoint: "sessions", filters: filters)
            let sessions = try await CircuitLocalHTTP.shared.decoded([CircuitSessionOption].self, url: url, network: .shared)
            #if DEBUG
            if let simulated { return sessions.first { $0.id == simulated } }
            #endif
            return sessions.filter { Self.mayBeLive($0, at: now) }
                .max { ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast) }
        } catch {
            #if DEBUG
            print("[CircuitLive] recorder: sessions \(error)")
            #endif
            return nil
        }
    }

    func record(_ session: CircuitSessionOption) {
        recording?.cancel()
        scope?.cancel()
        let scope = CircuitDataRequestScope()
        self.scope = scope
        self.session = session
        liveSession = nil
        store.clear()
        history = [:]
        historyFloor = (session.startDate ?? Date()).addingTimeInterval(-300)
        unavailable = false
        lastError = nil
        var upstream: any CircuitLiveUpstream = CircuitLiveHTTPSource(network: scope.network,
            baseURL: CircuitLiveTimingConfig.baseURL)
        var simulated = false
        #if DEBUG
        if let simulation = CircuitLiveSimulation.source(session: session, network: scope.network) {
            upstream = simulation
            simulated = true
        }
        #endif
        recording = Task { [upstream, simulated] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in await self.poll(session, upstream: upstream) }
                // La simulation ne dessine que son passé proche : pas d'historique à précharger.
                if !simulated {
                    group.addTask { @MainActor in await self.preload(session, network: scope.network) }
                }
            }
        }
    }

    private func poll(_ session: CircuitSessionOption, upstream: any CircuitLiveUpstream) async {
        var cursor = 0
        var failures = 0
        while !Task.isCancelled {
            let started = Date()
            var wait = CIRCUIT_LIVE_POLL_SECONDS
            do {
                let data = try await upstream.data(session: session.id, after: cursor)
                let head = try await CircuitLiveStore.head(data)
                guard !Task.isCancelled, head.session_key == session.id else { return }
                let page = await CircuitLiveStore.compress(data)
                guard !Task.isCancelled else { return }
                store.append(page, status: head.status, reset: head.reset == true)
                cursor = head.cursor
                failures = 0
                unavailable = false
                lastError = nil
                let isLive = head.status == "live"
                    || (head.status == "waiting" && session.isLive(at: Date()))
                if (liveSession != nil) != isLive { liveSession = isLive ? session : nil }
                if head.status == "finished", head.more != true { return }
                if head.more == true { wait = 0 }
                else if head.status == "waiting" { wait = 5 }
            } catch CircuitLiveError.unavailable {
                if Task.isCancelled { return }
                unavailable = true
                // Après des données, 404 = archive publiée : le direct est fini.
                if !store.isEmpty { liveSession = nil; return }
                // Séance pas encore servie : on réessaie tant qu'elle peut l'être.
                guard Self.mayBeLive(session, at: Date()) else { return }
                wait = 30
            } catch {
                if Task.isCancelled { return }
                failures += 1
                lastError = error
                wait = min(10, Double(1 << min(failures, 4)) / 2)
                if case CircuitLiveError.http(429) = error { wait = 5 }
                #if DEBUG
                print("[CircuitLive] recorder session=\(session.id) failure \(failures): \(error)")
                #endif
            }
            let remaining = wait - Date().timeIntervalSince(started)
            do { try await Task.sleep(for: .seconds(max(wait == 0 ? 0 : 0.2, remaining))) } catch { return }
        }
    }

    /// Les 180 s les plus récentes arrivent par le flux ; le reste de la séance est demandé minute par minute.
    private func preload(_ session: CircuitSessionOption, network: URLSession) async {
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        while !Task.isCancelled, store.isEmpty {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        }
        let floor = historyFloor
        let last = Int(Date().addingTimeInterval(-120).timeIntervalSince(floor) / 60)
        guard last > 0 else { return }
        var retry: Double = 5
        var minute = last - 1
        while minute >= 0, !Task.isCancelled {
            do {
                let start = floor.addingTimeInterval(Double(minute) * 60)
                let url = try CircuitLocalURL.make(base: CircuitLiveTimingConfig.baseURL, endpoint: "location_batch", filters: [
                    URLQueryItem(name: "session_key", value: String(session.id)),
                    URLQueryItem(name: "date>=", value: start.addingTimeInterval(-1).formatted(format)),
                    URLQueryItem(name: "date<", value: start.addingTimeInterval(60).formatted(format))])
                let (data, response) = try await network.data(for: URLRequest(url: url,
                    cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20))
                // 202 (préparation en cours) et 429 se réessaient ; la minute manquante reste à la charge du CircuitView.
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let packed = await CircuitLiveStore.compress(data)
                guard !Task.isCancelled else { return }
                history[minute] = packed
                minute -= 1
                retry = 5
                try await Task.sleep(for: .milliseconds(300))
            } catch {
                if Task.isCancelled || retry > 60 { return }
                do { try await Task.sleep(for: .seconds(retry)) } catch { return }
                retry *= 2
            }
        }
    }

    // MARK: - Lecture par le CircuitView

    /// Positions déjà enregistrées pour la fin de `window` ; l'intervalle rendu peut déborder la demande.
    func recordedLocations(session id: Int, window: DateInterval) async -> (rows: [CircuitLocationWire], covered: DateInterval)? {
        guard session?.id == id else { return nil }
        let last = Int(floor((window.end.timeIntervalSince(historyFloor) - 0.001) / 60))
        let first = Int(floor(window.start.timeIntervalSince(historyFloor) / 60))
        guard first >= 0, last >= first else { return nil }
        let chunks = (first...last).compactMap { history[$0] }
        guard chunks.count == last - first + 1, let rows = await CircuitLiveStore.locations(chunks) else { return nil }
        return (rows, DateInterval(start: historyFloor.addingTimeInterval(Double(first) * 60 - 1),
                                   end: historyFloor.addingTimeInterval(Double(last + 1) * 60)))
    }

    /// Attend des lignes plus récentes que `cursor` (numéro de page local), puis les rend regroupées.
    fileprivate func reply(session id: Int, after cursor: Int) async throws -> CircuitLiveReply {
        let deadline = Date().addingTimeInterval(8)
        while true {
            try Task.checkCancellation()
            guard session?.id == id else { throw CircuitLiveError.unavailable }
            let batch = store.batch(after: cursor)
            if !batch.pages.isEmpty {
                var reply = try await CircuitLiveStore.merge(batch.pages)
                reply.cursor = batch.cursor
                reply.more = batch.more
                // « finished » ne vaut qu'une fois tout lu.
                reply.status = batch.status
                return reply
            }
            if unavailable { throw CircuitLiveError.unavailable }
            if Date() >= deadline {
                if let lastError { throw lastError }
                guard !store.isEmpty else { throw URLError(.timedOut) }
                return CircuitLiveReply(session_key: id, status: store.status, cursor: cursor)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

/// Source du CircuitView : l'enregistrement de l'app.
nonisolated struct CircuitLiveRecordedSource: CircuitLiveSource {
    func reply(session: Int, after: Int) async throws -> CircuitLiveReply {
        try await CircuitLiveRecorder.shared.reply(session: session, after: after)
    }
}

/// Pages du flux telles que reçues, compressées : deux heures de séance tiennent en quelques dizaines de Mo.
nonisolated struct CircuitLiveStore: Sendable {
    struct Page: Sendable { let id: Int; let data: Data; let reset: Bool }
    struct Head: Decodable, Sendable {
        let session_key: Int
        let status: String
        let cursor: Int
        let reset: Bool?
        let more: Bool?
    }
    static let batchSize = 60

    private(set) var pages: [Page] = []
    private(set) var status = "waiting"
    /// Ne repart jamais de zéro : un curseur ancien reste valable après un vidage.
    private var sequence = 0
    var isEmpty: Bool { pages.isEmpty }

    mutating func clear() { pages = []; status = "waiting" }

    mutating func append(_ data: Data, status: String, reset: Bool) {
        // Une resynchronisation complète rend les anciennes pages inutiles.
        if reset { pages = [] }
        sequence += 1
        pages.append(Page(id: sequence, data: data, reset: reset))
        self.status = status
    }

    func batch(after cursor: Int) -> (pages: [Data], cursor: Int, more: Bool, status: String) {
        let first = pages.firstIndex { $0.id > cursor } ?? pages.count
        let slice = pages[first..<min(pages.count, first + Self.batchSize)]
        let more = slice.endIndex < pages.count
        return (slice.map(\.data), slice.last?.id ?? cursor, more, more ? "live" : status)
    }

    @concurrent static func head(_ data: Data) async throws -> Head {
        try JSONDecoder().decode(Head.self, from: data)
    }

    @concurrent static func compress(_ data: Data) async -> Data {
        (try? (data as NSData).compressed(using: .lzfse) as Data) ?? data
    }

    private static func expand(_ data: Data) -> Data {
        (try? (data as NSData).decompressed(using: .lzfse) as Data) ?? data
    }

    @concurrent static func merge(_ pages: [Data]) async throws -> CircuitLiveReply {
        var result: CircuitLiveReply?
        for data in pages {
            let next = try JSONDecoder().decode(CircuitLiveReply.self, from: expand(data))
            if result == nil { result = next } else { result?.append(next) }
        }
        guard let result else { throw URLError(.cannotDecodeContentData) }
        return result
    }

    @concurrent static func locations(_ chunks: [Data]) async -> [CircuitLocationWire]? {
        var rows: [CircuitLocationWire] = []
        for chunk in chunks {
            guard let part = try? JSONDecoder().decode([CircuitLocationWire].self, from: expand(chunk)) else { return nil }
            rows += part
        }
        return rows
    }
}
