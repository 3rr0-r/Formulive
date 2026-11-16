// CircuitNetworking.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

enum CircuitOpenF1Config {
    // Legacy type name retained for callers; every request uses LiveTiming.
    static var baseURL: String { AppServerConfig.archivesBaseURL }
    static var accessToken: String? { nil } // Serveur local sans authentification.
}

/// Construct the query explicitly: date>= / date< remain API operators.
nonisolated enum CircuitLocalURL {
    static func make(base: String, endpoint: String, filters: [URLQueryItem]) throws -> URL {
        let values = Dictionary(filters.compactMap { item in
            item.value.map { (item.name, $0) }
        }, uniquingKeysWith: { _, new in new })
        if endpoint == "location" || endpoint == "car_data" {
            guard let key = values["session_key"], Int(key) != nil,
                  let driver = values["driver_number"], Int(driver) != nil,
                  values["date>="] != nil, values["date<"] != nil else {
                throw URLError(.badURL) // Never issue an unbounded telemetry request.
            }
        }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~:"))
        let query = try filters.map { item -> String in
            guard let value = item.value?.addingPercentEncoding(withAllowedCharacters: allowed) else {
                throw URLError(.badURL)
            }
            if item.name.hasPrefix("date"), item.name.contains(">") || item.name.contains("<") {
                return item.name + value // date>=UTC, date<UTC; no extra '='.
            }
            return item.name + "=" + value
        }.joined(separator: "&")
        guard let url = URL(string: base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            + "/" + endpoint + "?" + query) else { throw URLError(.badURL) }
        return url
    }
}

/// Optional per-response diagnostics shared by all CircuitView HTTP requests.
nonisolated enum CircuitNetworkDebug {
    // Ne pas afficher les adresses, ports ou paramètres confidentiels.
    static func label(_ url: URL?) -> String {
        guard let url else { return "request" }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let identifiers = items.compactMap { item -> String? in
            guard ["session_key", "driver_number"].contains(item.name),
                  let value = item.value, Int(value) != nil else { return nil }
            return "\(item.name)=\(value)"
        }
        return ([url.lastPathComponent] + identifiers).joined(separator: " ")
    }

    static func data(for request: URLRequest, network: URLSession, source: String) async throws -> (Data, URLResponse) {
        do {
            let result: (Data, URLResponse)
            #if DEBUG
            if CIRCUIT_DEBUG_NETWORK_SPEED {
                result = try await CircuitTransfer.data(for: request, network: network,
                    delegate: CircuitNetworkMetricsDelegate(source: source))
            } else {
                result = try await CircuitTransfer.data(for: request, network: network)
            }
            inspectGPSResponse(result.0, response: result.1, request: request, source: source)
            #else
            result = try await CircuitTransfer.data(for: request, network: network)
            #endif
            return result
        } catch {
            reportFailure(error, url: request.url, source: source)
            throw error
        }
    }

    private static func diagnosticLabel(_ url: URL?) -> String {
        guard let url else { return "request" }
        let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery?
            .removingPercentEncoding ?? ""
        let dates = raw.split(separator: "&").filter {
            $0.hasPrefix("date>=") || $0.hasPrefix("date<")
        }.map { String($0.prefix(80)) }
        return ([label(url)] + dates).joined(separator: " ")
    }

    private static func inspectGPSResponse(_ data: Data, response: URLResponse,
                                           request: URLRequest, source: String) {
        #if DEBUG
        guard CIRCUIT_DEBUG_NETWORK_SPEED,
              ["location", "location_batch"].contains(request.url?.lastPathComponent ?? "") else { return }
        let http = response as? HTTPURLResponse
        let status = http.map { String($0.statusCode) } ?? "non-HTTP"
        let complete = http?.value(forHTTPHeaderField: "X-F1-Archive-Complete") ?? "absent"
        let rows = (try? JSONSerialization.jsonObject(with: data)) as? [Any]
        let count = rows.map { String($0.count) } ?? "not-array"
        print("[CircuitGPS] \(source) \(diagnosticLabel(request.url)) | HTTP \(status) | bytes=\(data.count) | rows=\(count) | archiveComplete=\(complete)")
        if rows == nil || rows?.isEmpty == true {
            let preview = String(decoding: data.prefix(300), as: UTF8.self)
                .replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
            print("[CircuitGPS] body=\(preview)")
        }
        #endif
    }

    static func reportFailure(_ error: Error, url: URL?, source: String) {
        #if DEBUG
        guard CIRCUIT_DEBUG_NETWORK_SPEED else { return }
        let value = error as NSError
        var cause = ""
        if let underlying = value.userInfo[NSUnderlyingErrorKey] as? NSError {
            cause = " | cause=\(underlying.domain):\(underlying.code)"
        }
        print("[CircuitRequestFailure] \(source) \(diagnosticLabel(url)) | error=\(value.domain):\(value.code)\(cause)")
        #endif
    }

    static func cached(_ request: URLRequest, bytes: Int, source: String) {
        #if DEBUG
        if CIRCUIT_DEBUG_NETWORK_SPEED {
            print("Circuit network [\(source)] \(label(request.url)) | cache local | \(bytes) octets | aucun transfert réseau")
        }
        #endif
    }
}

#if DEBUG
// Un délégué immuable par requête, sans compteur partagé entre téléchargements.
nonisolated final class CircuitNetworkMetricsDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let source: String
    init(source: String) { self.source = source; super.init() }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didFinishCollecting metrics: URLSessionTaskMetrics) {
        for transaction in metrics.transactionMetrics {
            let label = CircuitNetworkDebug.label(transaction.request.url)
            let code = (transaction.response as? HTTPURLResponse)?.statusCode
            let status = code.map { "HTTP \($0)" } ?? "sans statut HTTP"
            guard transaction.resourceFetchType != .localCache else {
                print("Circuit network [\(source)] \(label) | \(status) | cache URLSession | aucun transfert réseau")
                continue
            }
            let bytes = transaction.countOfResponseBodyBytesReceived
            let size = String(format: "%.2f kB", Double(bytes) / 1_000)
            var details = "débit indisponible"
            if let start = transaction.responseStartDate, let end = transaction.responseEndDate {
                let duration = end.timeIntervalSince(start)
                if duration > 0, bytes > 0 {
                    let bps = Double(bytes) * 8 / duration
                    let rate = bps >= 1_000_000
                        ? String(format: "%.2f Mbps", bps / 1_000_000)
                        : String(format: "%.2f kbps", bps / 1_000)
                    details = "\(rate) | réception \(String(format: "%.4f s", duration))"
                }
                if let sent = transaction.requestStartDate {
                    details += " | avant réception \(String(format: "%.3f s", max(0, start.timeIntervalSince(sent))))"
                }
            }
            print("Circuit network [\(source)] \(label) | \(status) | \(size) | \(details)")
        }
    }
}
#endif

/// Shared across metadata, timing and GPS actors. Actor reentrancy alone does
/// NOT bound URLSession awaits: the explicit gate allows three requests at a time.
actor CircuitLocalHTTP {
    static let shared = CircuitLocalHTTP()
    private var activeRequests = 0
    private var waiting: [UUID] = []
    private let cache = URLCache(memoryCapacity: 32 * 1024 * 1024,
        diskCapacity: 256 * 1024 * 1024, diskPath: "CircuitLocalOpenF1-v1")

    func downloadedCacheBytes() -> Int { cache.currentDiskUsage }
    func clearDownloadedCache() { cache.removeAllCachedResponses() }

    private nonisolated enum Source: Sendable, Equatable { case archives, openF1 }
    private nonisolated struct Route: Sendable {
        let selection: UUID
        let network: URLSession
        let session: Int
        let allowsFallback: Bool
        var source: Source
        var needsRestart = false
    }
    private var selection: UUID?
    private var pinnedSource: Source = .archives
    private var routes: [ObjectIdentifier: Route] = [:]

    func calibrationSourceIdentity(network: URLSession) -> String {
        let source = routes[ObjectIdentifier(network)]?.source ?? pinnedSource
        return String(describing: source)
    }
    
    func beginSession(network: URLSession, session: Int, selection token: UUID) {
        if selection != token {
            selection = token
            pinnedSource = .archives
        }
        // Obsolete scopes can no longer publish an archive response.
        for key in Array(routes.keys) { routes[key]?.needsRestart = true }
        routes[ObjectIdentifier(network)] = Route(selection: token, network: network, session: session,
            allowsFallback: false, source: .archives)
    }

    func endSession(network: URLSession) {
        routes.removeValue(forKey: ObjectIdentifier(network))
    }

    func needsSourceRestart(network: URLSession) -> Bool {
        routes[ObjectIdentifier(network)]?.needsRestart ?? false
    }

    private func checkRoute(network: URLSession, archive: Bool) throws {
        try Task.checkCancellation()
        if let route = routes[ObjectIdentifier(network)],
           route.needsRestart || (archive && route.source != .archives) {
            throw CircuitSourceRoutingError.sourceChanged
        }
    }

    private func archiveFailure(_ error: Error, network: URLSession) throws {
        try Task.checkCancellation()
        if error is CancellationError { throw error }
        if let cancelled = error as? URLError, cancelled.code == .cancelled { throw error }
        if let route = routes[ObjectIdentifier(network)] {
            guard route.selection == selection, !route.needsRestart else { throw CancellationError() }
        }
        // Preserve the existing archive-retry contract, never select OpenF1.
        throw CircuitSourceRoutingError.archivesOnly(error.localizedDescription)
    }

    private func archiveDecoded<T: Decodable & Sendable>(_ type: T.Type, url: URL,
        network: URLSession) async throws -> T {
        try checkRoute(network: network, archive: true)
        var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let archiveBase = URLComponents(string: AppServerConfig.archivesBaseURL)
        parts?.scheme = archiveBase?.scheme
        parts?.host = archiveBase?.host
        parts?.port = archiveBase?.port
        guard let archiveURL = parts?.url else { throw URLError(.badURL) }
        let primary = try await data(url: archiveURL, network: network, archive: true)
        do {
            guard let rows = try JSONSerialization.jsonObject(with: primary) as? [Any] else {
                throw URLError(.cannotParseResponse)
            }
            if ["drivers", "sessions", "meetings"].contains(url.lastPathComponent), rows.isEmpty {
                throw URLError(.zeroByteResource)
            }
            let value = try CircuitPerformanceDiagnostics.decode(type, from: primary)
            try checkRoute(network: network, archive: true)
            return value
        } catch {
            cache.removeCachedResponse(for: URLRequest(url: archiveURL))
            throw error
        }
    }

    func decoded<T: Decodable & Sendable>(_ type: T.Type, url: URL,
        network: URLSession) async throws -> T {
        try checkRoute(network: network, archive: true)
        do {
            return try await archiveDecoded(type, url: url, network: network)
        } catch {
            try archiveFailure(error, network: network)
            throw error
        }
    }

    func archiveLocationBatch(url: URL, network: URLSession) async throws -> [CircuitLocationWire]? {
        try checkRoute(network: network, archive: false)
        if routes[ObjectIdentifier(network)]?.source == .openF1 { return nil }
        do {
            return try await archiveDecoded([CircuitLocationWire].self, url: url, network: network)
        } catch {
            CircuitNetworkDebug.reportFailure(error, url: url, source: "archives/location_batch")
            try archiveFailure(error, network: network)
            return nil
        }
    }

    func archiveNative<T: Decodable & Sendable>(_ type: T.Type, url: URL, network: URLSession) async throws -> T? {
        try checkRoute(network: network, archive: false)
        if routes[ObjectIdentifier(network)]?.source == .openF1 { return nil }
        do { return try await archiveDecoded(type, url: url, network: network) }
        catch { try archiveFailure(error, network: network); return nil }
    }

    func archivePitDetails<T: Decodable & Sendable>(_ type: T.Type, url: URL, network: URLSession) async throws -> T? {
        // Pit details are optional: an older server must not switch the
        // location/telemetry route for the entire replay to OpenF1.
        try await archiveMiniSectors(type, url: url, network: network)
    }

    // This optional archive-only stream must never switch the whole replay
    // to OpenF1 just because an older server has no mini-sector endpoint.
    func archiveMiniSectors<T: Decodable & Sendable>(_ type: T.Type, url: URL, network: URLSession) async throws -> T? {
        try checkRoute(network: network, archive: false)
        if routes[ObjectIdentifier(network)]?.source == .openF1 { return nil }
        do { return try await archiveDecoded(type, url: url, network: network) }
        catch {
            try Task.checkCancellation()
            if error is CircuitSourceRoutingError { throw error }
            return nil
        }
    }

    func archiveTyres(url: URL, network: URLSession) async throws -> [CircuitTyreWire]? {
        try checkRoute(network: network, archive: false)
        if routes[ObjectIdentifier(network)]?.source == .openF1 { return nil }
        do { return try await archiveDecoded([CircuitTyreWire].self, url: url, network: network) }
        catch { try archiveFailure(error, network: network); return nil }
    }

    /// 202 is a cache-building acknowledgement, never a source failure or data array.
    /// Retry the identical request until ready, failed, or this selection is cancelled.
    private func archiveResponse(for request: URLRequest, network: URLSession) async throws -> (Data, URLResponse) {
        while true {
            try Task.checkCancellation()
            try checkRoute(network: network, archive: true)
            let (data, response) = try await CircuitNetworkDebug.data(for: request, network: network, source: "archives")
            try Task.checkCancellation()
            try checkRoute(network: network, archive: true)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            guard http.statusCode == 202 else { return (data, response) }
            guard let payload = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  payload["status"] as? String == "preparing" else { throw URLError(.badServerResponse) }
            let headerDelay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "")
            let bodyDelay = (payload["retry_after"] as? NSNumber)?.doubleValue
            let requestedDelay = headerDelay ?? bodyDelay ?? 10
            let delay = requestedDelay.isFinite ? min(30, max(1, requestedDelay)) : 10
            #if DEBUG
            print("Circuit archives preparing (retry in \(Int(delay)) s): \(request.url?.lastPathComponent ?? "")")
            #endif
            // Cancellation interrupts the wait immediately. No fallback, error
            // banner, or negative cache is produced by a valid preparing reply.
            try await Task.sleep(for: .seconds(delay))
        }
    }

    private func data(url: URL, network: URLSession, archive: Bool = false) async throws -> Data {
        let performanceSpan = CircuitPerformanceDiagnostics.shared.begin("HTTPWait+Request", isAsync: true)
        defer { CircuitPerformanceDiagnostics.shared.end(performanceSpan) }
        try checkRoute(network: network, archive: archive)
        let ticket = UUID()
        waiting.append(ticket)
        do {
            while activeRequests >= 3 || waiting.first != ticket {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(50))
            }
            try Task.checkCancellation()
        } catch {
            waiting.removeAll { $0 == ticket }
            throw error
        }
        waiting.removeFirst()
        try checkRoute(network: network, archive: archive)
        activeRequests += 1
        defer { activeRequests -= 1 }
        let cacheToken = AppDownloadCommit.shared.token
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: archive ? 10 : 120)
        // Historical bounded telemetry is immutable; metadata expires after 60s.
        let rawQuery = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery?
            .removingPercentEncoding ?? ""
        let upper = rawQuery.split(separator: "&").first(where: { $0.hasPrefix("date<") }).map {
            String($0.dropFirst(5)).trimmingCharacters(in: CharacterSet(charactersIn: "="))
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let historical = upper.flatMap { formatter.date(from: $0) }.map {
            $0 < Date().addingTimeInterval(-300)
        } ?? false
        let endpoint = url.lastPathComponent
        let changing = ["location", "car_data", "position", "intervals", "laps", "race_control", "pit", "stints"]
        let ttl: TimeInterval = archive ? 60 : (historical ? 7 * 24 * 3600 : (changing.contains(endpoint) ? 0 : 60))
        if let saved = cache.cachedResponse(for: request),
           let stored = saved.userInfo?["savedAt"] as? Date,
           Date().timeIntervalSince(stored) < ttl {
            try Task.checkCancellation()
            CircuitNetworkDebug.cached(request, bytes: saved.data.count, source: archive ? "archives" : "OpenF1")
            return saved.data
        }
        let attempts = archive ? max(1, CIRCUIT_ARCHIVE_REQUEST_ATTEMPTS) : 4
        for attempt in 0..<attempts {
            try Task.checkCancellation()
            do {
                let started = Date()
                let result: (Data, URLResponse)
                if archive { result = try await archiveResponse(for: request, network: network) }
                else { result = try await CircuitNetworkDebug.data(for: request, network: network, source: "OpenF1") }
                let (data, response) = result
                try checkRoute(network: network, archive: archive)
                #if DEBUG
                let elapsed = Date().timeIntervalSince(started)
                if elapsed >= 5 {
                    print("Local circuit — slow request (\(String(format: "%.1f", elapsed)) s) : \(CircuitNetworkDebug.label(url))")
                }
                #endif
                guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                if (200..<300).contains(http.statusCode) {
                    if archive, let rows = try? JSONSerialization.jsonObject(with: data) as? [Any],
                       rows.isEmpty, http.value(forHTTPHeaderField: "X-F1-Archive-Complete") != "1" {
                        throw URLError(.zeroByteResource)
                    }
                    // Empty windows may be filled by a later import: no negative cache.
                    if ttl > 0, let rows = try? JSONSerialization.jsonObject(with: data) as? [Any], !rows.isEmpty {
                        try? AppDownloadCommit.shared.write(token: cacheToken) {
                            cache.storeCachedResponse(CachedURLResponse(response: response, data: data,
                            userInfo: ["savedAt": Date()], storagePolicy: .allowed), for: request)
                        }
                    }
                    return data
                }
                if http.statusCode == 404,
                   let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   payload["detail"] as? String == "No results found." { return Data("[]".utf8) }
                let retryable = http.statusCode == 429 || http.statusCode >= 500
                    || (archive && [404, 408, 425].contains(http.statusCode))
                guard retryable, attempt < attempts - 1 else {
                    throw CircuitSessionRequestError.http(http.statusCode)
                }
                let requestedDelay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "")
                    ?? pow(2, Double(attempt))
                let delay = requestedDelay.isFinite ? min(max(requestedDelay, 1), 20) : 2
                #if DEBUG
                print("Circuit \(archive ? "archives" : "OpenF1") retry \(attempt + 2)/\(attempts) in \(Int(delay)) s: \(CircuitNetworkDebug.label(url)) HTTP \(http.statusCode)")
                #endif
                try await Task.sleep(for: .seconds(delay))
            } catch let error as URLError {
                try Task.checkCancellation()
                guard attempt < attempts - 1, [.timedOut, .networkConnectionLost, .cannotConnectToHost,
                    .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed].contains(error.code) else { throw error }
                #if DEBUG
                print("Circuit \(archive ? "archives" : "OpenF1") network retry \(attempt + 2)/\(attempts): \(CircuitNetworkDebug.label(url)) \(error.code)")
                #endif
                try await Task.sleep(for: .seconds(pow(2, Double(attempt))))
            }
        }
        throw URLError(.badServerResponse)
    }
}
