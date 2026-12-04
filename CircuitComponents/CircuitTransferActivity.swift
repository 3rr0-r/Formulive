import Foundation
import Observation

nonisolated enum CircuitLoadDomain: Hashable, Sendable {
    case map, scene, sessions, positions, standings, weekend, general

    static func context(_ label: String) -> Self {
        let key = label.lowercased()
        if key.contains("positions") { return .positions }
        if key.contains("sessions") { return .sessions }
        if key.contains("standings") { return .standings }
        if key.contains("weekend") { return .weekend }
        if key.contains("circuit") { return .map }
        return .scene
    }
    static func scopes(_ url: URL?) -> Set<Self> {
        guard let url else { return [.general] }
        let path = AppServerConfig.servicePath(of: url)
        if path.contains("/app/") { return [.general] }
        if path.contains("/fia/") { return [.map] }
        if path.contains("/maps/") {
            return ["scene.json", "map.svg"].contains(url.lastPathComponent) ? [.scene] : [.map]
        }
        if url.lastPathComponent == "maps" { return [.map, .scene] }
        if ["location", "car_data"].contains(url.lastPathComponent) { return [.positions] }
        if ["sessions", "meetings"].contains(url.lastPathComponent) { return [.sessions, .weekend] }
        return [.standings, .weekend]
    }
}

nonisolated enum CircuitLoadingPhase: Sendable, Equatable {
    case downloading, preparing
    var title: String { self == .downloading ? "Downloading…" : "Preparing…" }
}

@MainActor @Observable
final class CircuitTransferActivity {
    static let shared = CircuitTransferActivity()
    private var requests: [UUID: Set<CircuitLoadDomain>] = [:]
    func begin(_ url: URL?) -> UUID {
        let token = UUID()
        requests[token] = CircuitLoadDomain.scopes(url)
        return token
    }
    func end(_ token: UUID) { requests.removeValue(forKey: token) }
    func phase(for domain: CircuitLoadDomain) -> CircuitLoadingPhase {
        requests.values.contains(where: { $0.contains(domain) }) ? .downloading : .preparing
    }
}

/// Count only real URLSession operations, not cache hits, decoding, retry sleeps,
/// or the server's `preparing` polling interval. Always balance on cancellation.
nonisolated enum CircuitTransfer {
    static func data(for request: URLRequest, network: URLSession,
                     delegate: (any URLSessionTaskDelegate)? = nil) async throws -> (Data, URLResponse) {
        let token = await CircuitTransferActivity.shared.begin(request.url)
        do {
            let result = try await network.data(for: request, delegate: delegate)
            await CircuitTransferActivity.shared.end(token)
            return result
        } catch {
            await CircuitTransferActivity.shared.end(token)
            throw error
        }
    }
    static func download(for request: URLRequest, network: URLSession) async throws -> (URL, URLResponse) {
        let token = await CircuitTransferActivity.shared.begin(request.url)
        do {
            let result = try await network.download(for: request)
            await CircuitTransferActivity.shared.end(token)
            return result
        } catch {
            await CircuitTransferActivity.shared.end(token)
            throw error
        }
    }
}
