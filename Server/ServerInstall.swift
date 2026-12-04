//
//  ServerInstall.swift
//  Formulive
//
//  Identité de l'installation sans compte : App Attest (clé matérielle), `install_id`, jeton d'accès (~15 min)
//  et jeton de renouvellement tournant, gardés dans le Keychain de cet appareil (API.md, « Install identity »).
//  Simulateur et appareils sans App Attest : chemin de débogage du serveur de préproduction, jamais en production.
//

import Foundation
import CryptoKit
import DeviceCheck
import Security

nonisolated struct ServerInstallState: Codable, Sendable, Equatable {
    var installID: String
    var refreshToken: String
    /// Identifiant de la clé App Attest ; nil pour une installation de débogage.
    var keyID: String?
}

/// Stockage du Keychain, remplaçable dans les tests.
nonisolated protocol ServerInstallStore: Sendable {
    func load() -> ServerInstallState?
    func save(_ state: ServerInstallState)
    func clear()
}

nonisolated struct KeychainInstallStore: ServerInstallStore {
    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "formulive.install",
        kSecAttrAccount as String: "state",
    ]

    func load() -> ServerInstallState? {
        var query = Self.base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(ServerInstallState.self, from: data)
    }

    func save(_ state: ServerInstallState) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        let update = [kSecValueData as String: data]
        if SecItemUpdate(Self.base as CFDictionary, update as CFDictionary) == errSecItemNotFound {
            var add = Self.base
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    func clear() { SecItemDelete(Self.base as CFDictionary) }
}

/// Appels de l'installation vers le serveur, dans l'enveloppe. Remplaçable dans les tests.
nonisolated protocol ServerInstallAPI: Sendable {
    func challenge() async throws -> String
    func register(attestation: Data?, keyID: String?, debugCredential: String?) async throws -> ServerTokens
    func refresh(_ refreshToken: String, installID: String, assert: (Data) async throws -> Data) async throws -> ServerTokens
    func logout(_ refreshToken: String, installID: String, assert: (Data) async throws -> Data) async throws -> ServerTokens
}

extension ServerInstallAPI {
    func logout(_ refreshToken: String, installID: String, assert: (Data) async throws -> Data) async throws -> ServerTokens { throw URLError(.unsupportedURL) }
}

nonisolated struct ServerTokens: Decodable, Sendable, Equatable {
    let install_id: String?
    let access_token: String
    let refresh_token: String
    /// API.md : 900 s. La préproduction (chemin de débogage) ne renvoie pas ce champ : on prend 900 s, le renouvellement par 401 reste le filet.
    let access_expires_in: Int?
    var accessLifetime: Double { Double(access_expires_in ?? 900) }
}

/// Fournit l'identité, enregistre l'installation au premier usage et renouvelle les jetons.
actor ServerInstallSigner: ServerRequestSigner {
    nonisolated let installID: String
    private var state: ServerInstallState
    private var access: (token: String, expires: Date)?
    private let store: any ServerInstallStore
    private let api: any ServerInstallAPI
    private let attest: (any ServerAttestation)?

    nonisolated var identifier: String { installID }

    init(state: ServerInstallState, access: ServerTokens? = nil, store: any ServerInstallStore, api: any ServerInstallAPI, attest: (any ServerAttestation)?) {
        installID = state.installID
        self.state = state
        self.store = store
        self.api = api
        self.attest = attest
        if let access { self.access = (access.access_token, Date().addingTimeInterval(access.accessLifetime)) }
    }

    func accessToken(refresh: Bool) async throws -> String {
        if !refresh, let access, access.expires.timeIntervalSinceNow > 30 { return access.token }
        let tokens = try await api.refresh(state.refreshToken, installID: state.installID) { [self] message in try await sign(message) }
        state.refreshToken = tokens.refresh_token
        store.save(state)
        access = (tokens.access_token, Date().addingTimeInterval(tokens.accessLifetime))
        return tokens.access_token
    }

    /// Déconnexion du compte : le serveur révoque le jeton, détache le compte et rend une paire anonyme ; l'installation reste utilisable.
    func logout() async throws {
        let tokens = try await api.logout(state.refreshToken, installID: state.installID) { [self] message in try await sign(message) }
        adopt(tokens)
    }

    /// Connexion au compte : la paire de jetons de l'installation est remplacée (jeton de renouvellement tourné).
    func adopt(_ tokens: ServerTokens) {
        state.refreshToken = tokens.refresh_token
        store.save(state)
        access = (tokens.access_token, Date().addingTimeInterval(tokens.accessLifetime))
    }

    func sign(_ message: Data) async throws -> Data {
        // Installation de débogage : la préproduction exige quand même l'en-tête `X-F1-Assertion` (400 sinon, essai réel 2026-11-23) ;
        // valeur de remplissage, à confirmer avec le serveur.
        guard let keyID = state.keyID, let attest else { return Data("debug-install".utf8) }
        return try await attest.assertion(keyID: keyID, clientData: message)
    }

    /// Installation enregistrée (Keychain) ou nouvelle : attestation App Attest, sinon chemin de débogage si un identifiant est fourni.
    static func bootstrap(store: any ServerInstallStore = KeychainInstallStore(), api: any ServerInstallAPI,
                          attest: (any ServerAttestation)? = ServerAppAttest.ifSupported, debugCredential: String? = nil) async throws -> ServerInstallSigner {
        if let saved = store.load() {
            let signer = ServerInstallSigner(state: saved, store: store, api: api, attest: attest)
            do {
                // Un renouvellement au démarrage vérifie que le serveur connaît encore l'installation (base purgée, jeton révoqué).
                _ = try await signer.accessToken(refresh: true)
                return signer
            } catch let error as NSError where error.domain == "ServerInstall" && error.code == 401 {
                store.clear() // `invalid_grant` : l'installation n'existe plus côté serveur, on en enregistre une nouvelle
            } catch {
                return signer // réseau coupé ou serveur indisponible : on garde l'installation, le jeton sera renouvelé plus tard
            }
        }
        let tokens: ServerTokens
        let keyID: String?
        if let attest {
            let challenge = try await api.challenge()
            let key = try await attest.generateKey()
            let object = try await attest.attest(keyID: key, challenge: challenge)
            tokens = try await api.register(attestation: object, keyID: key, debugCredential: nil)
            keyID = key
        } else if let debugCredential {
            _ = try await api.challenge()
            tokens = try await api.register(attestation: nil, keyID: nil, debugCredential: debugCredential)
            keyID = nil
        } else {
            throw URLError(.userAuthenticationRequired) // ni App Attest ni identifiant de débogage
        }
        guard let installID = tokens.install_id else { throw URLError(.cannotParseResponse) }
        let state = ServerInstallState(installID: installID, refreshToken: tokens.refresh_token, keyID: keyID)
        store.save(state)
        return ServerInstallSigner(state: state, access: tokens, store: store, api: api, attest: attest)
    }
}

nonisolated protocol ServerAttestation: Sendable {
    func generateKey() async throws -> String
    /// Objet d'attestation de la clé ; le serveur vérifie `SHA-256(challenge)` comme `clientDataHash`.
    func attest(keyID: String, challenge: String) async throws -> Data
    /// Assertion sur `SHA-256(clientData)`.
    func assertion(keyID: String, clientData: Data) async throws -> Data
}

nonisolated struct ServerAppAttest: ServerAttestation {
    static var ifSupported: ServerAppAttest? { DCAppAttestService.shared.isSupported ? ServerAppAttest() : nil }
    func generateKey() async throws -> String { try await DCAppAttestService.shared.generateKey() }
    func attest(keyID: String, challenge: String) async throws -> Data {
        try await DCAppAttestService.shared.attestKey(keyID, clientDataHash: Data(SHA256.hash(data: Data(challenge.utf8))))
    }
    func assertion(keyID: String, clientData: Data) async throws -> Data {
        try await DCAppAttestService.shared.generateAssertion(keyID, clientDataHash: Data(SHA256.hash(data: clientData)))
    }
}

/// Appels réels : à travers l'enveloppe, par une session qui passe par `ServerEnvelopeProtocol`.
nonisolated struct ServerInstallClient: ServerInstallAPI {
    var session: URLSession = URLSession(configuration: .serverEphemeral)
    var base: () -> URL = { URL(string: AppServerConfig.routes.archivesRoot)! }

    private func call(_ path: String, method: String = "GET", json: [String: Any]? = nil, body: Data? = nil, headers: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: base().appending(path: path))
        request.httpMethod = method
        if let payload = try body ?? json.map({ try JSONSerialization.data(withJSONObject: $0) }) {
            request.httpBody = payload
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            // Le statut et le corps du serveur (jamais le jeton envoyé) rendent l'échec lisible.
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw NSError(domain: "ServerInstall", code: status, userInfo: [NSLocalizedDescriptionKey: "\(path) → \(status) \(String(decoding: data.prefix(300), as: UTF8.self))"])
        }
        return data
    }

    /// App Attest rend un identifiant en base64 standard ; API.md veut du base64url.
    static func base64URL(fromStandard text: String) -> String {
        text.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    func challenge() async throws -> String {
        // API.md écrit `nonce`, la préproduction répond `challenge` : on lit les deux.
        struct Reply: Decodable { let nonce: String?; let challenge: String? }
        let reply = try JSONDecoder().decode(Reply.self, from: try await call("/v1/install/challenge"))
        guard let value = reply.challenge ?? reply.nonce else { throw URLError(.cannotParseResponse) }
        return value
    }

    func register(attestation: Data?, keyID: String?, debugCredential: String?) async throws -> ServerTokens {
        var body: [String: Any] = [:]
        var headers: [String: String] = [:]
        if let attestation, let keyID {
            body = ["attestation_object": ServerEnvelope.base64URL(attestation), "key_id": Self.base64URL(fromStandard: keyID)]
        } else if let debugCredential {
            body = ["debug": true]
            headers[ServerEnvelope.debugHeader] = debugCredential
        }
        return try JSONDecoder().decode(ServerTokens.self, from: try await call("/v1/install/register", method: "POST", json: body, headers: headers))
    }

    /// Renouvellement : route externe en clair, signée (nonce neuf + assertion), sans `Authorization` (API.md, rev 5 point 7 et « identity routes »).
    /// shortcut: le message signé reprend celui de l'enveloppe (méthode, chemin, horodatage, nonce, SHA-256 du corps) ; la préproduction ne
    /// vérifie que la présence de l'en-tête, la production vérifiera : à faire confirmer par le serveur (SERVER_TASKS).
    func refresh(_ refreshToken: String, installID: String, assert: (Data) async throws -> Data) async throws -> ServerTokens {
        try await signedPost(ServerEnvelope.refreshPath, refreshToken, installID: installID, assert: assert)
    }

    func logout(_ refreshToken: String, installID: String, assert: (Data) async throws -> Data) async throws -> ServerTokens {
        try await signedPost(ServerEnvelope.logoutPath, refreshToken, installID: installID, assert: assert)
    }

    private func signedPost(_ path: String, _ refreshToken: String, installID: String, assert: (Data) async throws -> Data) async throws -> ServerTokens {
        let body = try JSONSerialization.data(withJSONObject: ["refresh_token": refreshToken])
        let timestamp = ServerEnvelope.nowMillis()
        let nonce = ServerEnvelope.randomNonce()
        let message = ServerEnvelope.signedMessage(method: "POST", path: path, timestampMillis: timestamp, nonce: nonce, inner: body)
        let headers = [
            ServerEnvelope.Header.install: installID,
            ServerEnvelope.Header.timestamp: String(timestamp),
            ServerEnvelope.Header.nonce: ServerEnvelope.base64URL(nonce),
            ServerEnvelope.Header.assertion: ServerEnvelope.base64URL(try await assert(message)),
        ]
        return try JSONDecoder().decode(ServerTokens.self, from: try await call(path, method: "POST", body: body, headers: headers))
    }
}
