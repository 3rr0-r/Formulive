//
//  ServerKeys.swift
//  Formulive
//
//  Liste signée des clés HPKE du serveur : `GET /v1/keys` (API.md, « Signed key list »).
//  La signature Ed25519 porte sur les octets UTF-8 du tableau `keys` en JSON canonique (champs dans l'ordre
//  kid, alg, kty, crv, x, not_before, not_after ; trié par kid ; sans espace). La clé de signature est dans l'app.
//

import Foundation
import CryptoKit

nonisolated enum ServerKeyList {
    struct Entry: Decodable, Sendable, Equatable {
        let kid: String
        let alg: String
        let kty: String
        let crv: String
        let x: String
        let not_before: String
        let not_after: String?
    }

    private struct Wire: Decodable { let keys: [Entry]; let sig: String }

    static let algorithm = "HPKE-X25519-HKDF-SHA256"

    /// JSON canonique du tableau `keys`, tel que le serveur le signe.
    static func canonical(_ entries: [Entry]) -> Data {
        func quoted(_ text: String) -> String {
            let data = (try? JSONEncoder().encode(text)) ?? Data("\"\"".utf8)
            return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/")
        }
        let items = entries.sorted { $0.kid < $1.kid }.map { entry in
            "{\"kid\":\(quoted(entry.kid)),\"alg\":\(quoted(entry.alg)),\"kty\":\(quoted(entry.kty)),\"crv\":\(quoted(entry.crv)),"
                + "\"x\":\(quoted(entry.x)),\"not_before\":\(quoted(entry.not_before)),"
                + "\"not_after\":\(entry.not_after.map(quoted) ?? "null")}"
        }
        return Data(("[" + items.joined(separator: ",") + "]").utf8)
    }

    /// Vérifie la signature avec l'une des clés de signature embarquées, puis retourne les clés utilisables à `now`,
    /// la plus récente d'abord. Échoue fermé : aucune clé si la signature, l'algorithme ou une clé est invalide.
    static func verified(_ body: Data, signingKeys: [Data], now: Date = Date()) throws -> [ServerEnvelopeKey] {
        let wire = try JSONDecoder().decode(Wire.self, from: body)
        guard let signature = Data(base64URL: wire.sig) else { throw URLError(.cannotParseResponse) }
        let message = canonical(wire.keys)
        let trusted = signingKeys.contains { raw in
            (try? Curve25519.Signing.PublicKey(rawRepresentation: raw))?.isValidSignature(signature, for: message) == true
        }
        guard trusted else { throw URLError(.serverCertificateUntrusted) }
        let parser = ISO8601DateFormatter()
        let usable: [(Date, ServerEnvelopeKey)] = wire.keys.compactMap { entry in
            guard entry.alg == algorithm, entry.kty == "OKP", entry.crv == "X25519",
                  let from = parser.date(from: entry.not_before), from <= now,
                  entry.not_after.flatMap({ parser.date(from: $0) }).map({ $0 > now }) ?? (entry.not_after == nil),
                  let raw = Data(base64URL: entry.x), raw.count == 32 else { return nil }
            return (from, ServerEnvelopeKey(kid: entry.kid, publicKey: raw))
        }
        return usable.sorted { $0.0 > $1.0 }.map(\.1)
    }
}

/// Clés du serveur courantes : liste embarquée au départ, remplacée par la liste signée téléchargée (gardée entre deux lancements).
nonisolated enum ServerKeyStore {
    private static let defaultsKey = "formulive.server.keylist"

    /// Dernière liste vérifiée, sinon les clés embarquées.
    static func current(signingKeys: [Data] = AppServerConfig.signingKeys, embedded: [ServerEnvelopeKey] = AppServerConfig.envelopeKeys) -> [ServerEnvelopeKey] {
        if let saved = UserDefaults.standard.data(forKey: defaultsKey),
           let keys = try? ServerKeyList.verified(saved, signingKeys: signingKeys), !keys.isEmpty { return keys }
        return embedded
    }

    /// Télécharge `GET /v1/keys` (public, hors enveloppe), vérifie la signature, garde la liste et met l'environnement à jour.
    @discardableResult
    static func refresh(session: URLSession = ServerRequestProtocol.hub.session, signingKeys: [Data] = AppServerConfig.signingKeys,
                        host: String = ServerEnvironment.current.host, port: Int? = AppServerConfig.frontPort) async throws -> [ServerEnvelopeKey] {
        var components = URLComponents()
        components.scheme = AppServerConfig.scheme
        components.host = host
        components.port = port
        components.path = "/v1/keys"
        guard let url = components.url else { throw URLError(.badURL) }
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let keys = try ServerKeyList.verified(data, signingKeys: signingKeys)
        guard !keys.isEmpty else { throw URLError(.serverCertificateUntrusted) }
        UserDefaults.standard.set(data, forKey: defaultsKey)
        ServerEnvironment.current.envelopeKeys = keys
        return keys
    }
}
