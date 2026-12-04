//
//  LiveTimingAPI.swift
//  Formulive
//

import Foundation

/// Client des routes `/v1/<topic>` du serveur d'archives (voir API.md, port 8003). Seule source de données de l'app.
struct LiveTimingAPI {

    static func fetch<T: Decodable>(
        _ type: T.Type,
        endpoint: LiveTimingEndpoint,
        filters: [String: String] = [:]
    ) async throws -> [T] {
        guard var components = URLComponents(string: AppServerConfig.archivesBaseURL + "/" + endpoint.rawValue) else {
            throw URLError(.badURL)
        }
        components.queryItems = filters.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw URLError(.badURL) }

        // 202 = cache en préparation côté serveur (API.md) : même requête après Retry-After, 8 essais au plus.
        for _ in 0..<8 {
            try Task.checkCancellation()
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 202 {
                let wait = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 1
                try await Task.sleep(for: .seconds(min(max(wait, 1), 5)))
                continue
            }
            guard 200...299 ~= http.statusCode else {
                appLog("❌ LiveTiming \(endpoint.rawValue) HTTP \(http.statusCode)")
                throw URLError(.init(rawValue: http.statusCode))
            }
            // Future rounds carry nulls until LiveTiming publishes them; `Session` needs every one of these.
            let rows = endpoint == .sessions ? droppingRowsWithNullKeys(
                data, keys: ["session_key", "meeting_key", "circuit_key", "circuit_short_name", "date_end"]) : data
            do { return try JSONDecoder().decode([T].self, from: rows) } catch {
                appReportError("decode \(endpoint.rawValue) : \(error.localizedDescription)")
                throw error
            }
        }
        throw URLError(.timedOut)
    }
}
