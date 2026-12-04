//
//  GameClient.swift
//  Formulive
//
//  Appels du serveur Game (lot 1). Passe par l'enveloppe chiffrée comme tout le reste ; le transport est injectable pour les tests.
//

import Foundation

nonisolated struct GameClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    var transport: Transport = { request in
        let (data, response) = try await URLSession(configuration: .serverEphemeral).data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
    var base: @Sendable () -> String = { AppServerConfig.routes.archivesRoot }

    static let shared = GameClient()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = AppISO8601.parse(text) else {
                throw DecodingError.dataCorruptedError(in: try decoder.singleValueContainer(), debugDescription: "date: \(text)")
            }
            return date
        }
        return decoder
    }()

    /// Un échec réseau (délai dépassé, connexion perdue) est retenté une fois avec un nouveau nonce (API.md, « Retries and idempotency »).
    func send(_ method: String, _ path: String, json: Data? = nil) async throws -> Data {
        guard let url = URL(string: base() + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let json {
            request.httpBody = json
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, http): (Data, HTTPURLResponse)
        do { (data, http) = try await transport(request) } catch let error as URLError where error.code == .timedOut || error.code == .networkConnectionLost {
            (data, http) = try await transport(request)
        }
        guard (200..<300).contains(http.statusCode) else { throw Self.error(status: http.statusCode, body: data) }
        return data
    }

    static func error(status: Int, body: Data) -> GameError {
        struct Detail: Decodable { var code, message: String? }
        struct Body: Decodable {
            let detail: Detail?
            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: Key.self)
                if let text = try? container.decode(String.self, forKey: .detail) { detail = Detail(code: nil, message: text) }
                else { detail = try? container.decode(Detail.self, forKey: .detail) }
            }
            enum Key: String, CodingKey { case detail }
        }
        let detail = (try? JSONDecoder().decode(Body.self, from: body))?.detail
        return GameError(status: status, code: detail?.code ?? "http_\(status)", message: detail?.message ?? "")
    }

    func get<T: Decodable>(_ path: String, as type: T.Type = T.self) async throws -> T {
        try Self.decoder.decode(T.self, from: try await send("GET", path))
    }

    // MARK: - Routes du lot 1

    func roster() async throws -> GameRoster { try await get("/v1/game/roster") }
    func me() async throws -> GameMe { try await get("/v1/me") }
    func currentWeekend() async throws -> GameWeekend { try await get("/v1/weekends/current") }
    func weekend(round: Int) async throws -> GameWeekend { try await get("/v1/weekends/\(round)") }
    func answers(round: Int) async throws -> GameAnswers { try await get("/v1/weekends/\(round)/answers") }
    func result(round: Int) async throws -> GameResult { try await get("/v1/weekends/\(round)/result") }

    /// `423` après le verrouillage, `409` après la validation du joueur.
    func saveAnswers(round: Int, _ answers: [String: [String]]) async throws {
        _ = try await send("PUT", "/v1/weekends/\(round)/answers", json: try JSONEncoder().encode(["answers": answers]))
    }

    /// Idempotent : une seconde validation renvoie la date d'origine.
    @discardableResult
    func validate(round: Int) async throws -> Date {
        struct Reply: Decodable { let validatedAt: Date }
        return try Self.decoder.decode(Reply.self, from: try await send("POST", "/v1/weekends/\(round)/validate")).validatedAt
    }

    /// Sign in with Apple. Les jetons renvoyés remplacent ceux de l'installation (jeton d'accès avec `user_id`, jeton de renouvellement tourné).
    func signInWithApple(identityToken: String, authorizationCode: String, nonce: String,
                         fullName: String? = nil, username: String? = nil) async throws -> GameAuthReply {
        var body: [String: String] = ["identity_token": identityToken, "authorization_code": authorizationCode, "nonce": nonce]
        if let fullName { body["full_name"] = fullName }
        if let username { body["username"] = username }
        let reply: GameAuthReply = try Self.decoder.decode(GameAuthReply.self, from: try await send("POST", "/v1/auth/apple", json: try JSONEncoder().encode(body)))
        await (ServerEnvironment.current.signer as? ServerInstallSigner)?.adopt(reply.tokens)
        return reply
    }

    /// Compte par e-mail. Le mot de passe ne voyage que dans l'enveloppe ; rien n'est conservé ici.
    func register(email: String, password: String, username: String) async throws {
        _ = try await send("POST", "/v1/auth/email/register", json: try JSONEncoder().encode(["email": email, "password": password, "username": username]))
    }

    func login(email: String, password: String) async throws -> GameAuthReply {
        let reply = try Self.decoder.decode(GameAuthReply.self, from: try await send("POST", "/v1/auth/email/login", json: try JSONEncoder().encode(["email": email, "password": password])))
        await (ServerEnvironment.current.signer as? ServerInstallSigner)?.adopt(reply.tokens)
        return reply
    }

    // MARK: - Profil

    func claimUsername(_ name: String) async throws {
        _ = try await send("POST", "/v1/me/username", json: try JSONEncoder().encode(["username": name]))
    }
    /// `409` pris ou interdit, `429` moins de 14 jours après le dernier changement, `400` format.
    func rename(_ name: String) async throws {
        _ = try await send("POST", "/v1/me/rename", json: try JSONEncoder().encode(["username": name]))
    }
    func saveHelmet(_ helmet: GameHelmet) async throws {
        _ = try await send("PUT", "/v1/me/helmet", json: try JSONEncoder().encode(helmet))
    }
    func addToGarage(_ helmet: GameHelmet) async throws -> Int {
        struct Reply: Decodable { let slot: Int }
        return try Self.decoder.decode(Reply.self, from: try await send("POST", "/v1/me/garage", json: try JSONEncoder().encode(["helmet": helmet]))).slot
    }
    func removeFromGarage(slot: Int) async throws { _ = try await send("DELETE", "/v1/me/garage/\(slot)") }
    func setReminders(enabled: Bool, beforeLockMinutes: Int) async throws {
        struct Body: Encodable { let enabled: Bool; let before_lock_minutes: Int }
        _ = try await send("PUT", "/v1/me/reminders", json: try JSONEncoder().encode(Body(enabled: enabled, before_lock_minutes: beforeLockMinutes)))
    }

    // MARK: - Saison, tendances, rivaux

    func seasonAnswers() async throws -> GameSeasonAnswers { try await get("/v1/season/answers") }
    func seasonProjection() async throws -> GameProjection { try await get("/v1/season/projection") }
    func saveSeason(_ picks: [String: [String]]) async throws {
        struct Entry: Encodable { let answers: [String] }
        let body = ["answers": picks.mapValues { Entry(answers: $0) }]
        _ = try await send("PUT", "/v1/season/answers", json: try JSONEncoder().encode(body))
    }
    func trends(round: Int) async throws -> [String: [String: Double]] { try await get("/v1/weekends/\(round)/trends") }
    func bestBets(round: Int, limit: Int = 3) async throws -> [GameBestBet] { try await get("/v1/weekends/\(round)/best-bets?limit=\(limit)") }
    func rivals(round: Int) async throws -> GameRivals { try await get("/v1/weekends/\(round)/rivals") }

    #if DEBUG
    /// Préproduction seulement, installation de débogage : force l'état d'un week-end pour tous (n'avance pas `lock_at`).
    /// `state` nil : retire l'état forcé, le week-end suit de nouveau l'horloge.
    func debugWeekendState(round: Int, state: String?) async throws {
        _ = try await send("POST", "/v1/debug/weekend-state", json: try JSONEncoder().encode(["round": .int(round), "state": state.map { .text($0) } ?? .null] as [String: DebugValue]))
    }
    private enum DebugValue: Encodable {
        case int(Int), text(String), null
        func encode(to encoder: Encoder) throws {
            var c = encoder.singleValueContainer()
            switch self { case .int(let v): try c.encode(v); case .text(let v): try c.encode(v); case .null: try c.encodeNil() }
        }
    }
    #endif
}
