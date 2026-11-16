//
//  OpenF1API.swift
//  Formulive
//
//  Created by Axel Chausse on 23/09/2026.
//

import Foundation

struct OpenF1API {
    
    private static let baseURL = "https://api.openf1.org/v1/"
    
    static func fetch<T: Decodable>(
        _ type: T.Type,
        endpoint: OpenF1Endpoint,
        filters: [String: String] = [:]
    ) async throws -> [T] {
        
        // URL de base
        guard var components = URLComponents(
            string: baseURL + endpoint.rawValue
        ) else {
            throw URLError(.badURL)
        }
        
        // Création des paramètres
        components.queryItems = filters.map {
            URLQueryItem(
                name: $0.key,
                value: $0.value
            )
        }
        
        guard let url = components.url else {
            throw URLError(.badURL)
        }
        
        print("🌐 Requête OpenF1 :")
        print(url.absoluteString)
        
        // Requête HTTP
        let (data, response) = try await URLSession.shared.data(
            from: url
        )
        
        // Vérification de la réponse HTTP
        guard let httpResponse = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        
        guard 200...299 ~= httpResponse.statusCode else {
            print("❌ HTTP \(httpResponse.statusCode)")
            throw URLError(
                .init(rawValue: httpResponse.statusCode)
            )
        }
        
        // Décodage JSON
        let decoder = JSONDecoder()
        
        return try decoder.decode(
            [T].self,
            from: data
        )
    }
}
