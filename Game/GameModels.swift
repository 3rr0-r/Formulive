//
//  GameModels.swift
//  Formulive
//
//  Charges utiles du serveur Game (API.md, « Game API » : lot 1). Clés en snake_case décodées par `GameClient.decoder`.
//

import Foundation

nonisolated struct GameDriver: Decodable, Sendable, Equatable { let slug, code, name, team: String; let number: Int }
nonisolated struct GameTeam: Decodable, Sendable, Equatable { let slug, name, colour: String }
nonisolated struct GameRoster: Decodable, Sendable, Equatable { let drivers: [GameDriver]; let teams: [GameTeam] }

nonisolated struct GameHelmet: Codable, Sendable, Equatable { let shell, accent, visor, sticker: String }
nonisolated struct GameGarageSlot: Decodable, Sendable, Equatable { let slot: Int; let helmet: GameHelmet }

nonisolated struct GameMe: Decodable, Sendable, Equatable {
    struct Reminders: Decodable, Sendable, Equatable { let enabled: Bool; let beforeLockMinutes: Int }
    struct Stats: Decodable, Sendable, Equatable {
        /// Absents ou nuls tant qu'aucun week-end n'a été noté.
        let racesPlayed: Int?; let bestGpScore: Int?; let avgScorePct: Double?; let winRate: Double?; let poleHitRate: Double?
    }
    struct Pending: Decodable, Sendable, Equatable { let friendRequests: Int; let groupRequests: Int }
    let userId, username: String
    let needsUsername: Bool
    let lastRenameAt: Date?
    /// nil tant que le joueur n'a pas choisi de casque (compte neuf).
    let helmet: GameHelmet?
    let garage: [GameGarageSlot?]
    let reminders: Reminders
    let stats: Stats
    let pending: Pending
    let badges: [String]
}

/// Réponse de `POST /v1/auth/apple` et `/v1/auth/email/login` : identité + paire de jetons de l'installation.
nonisolated struct GameAuthReply: Decodable, Sendable, Equatable {
    let userId: String
    let created, needsUsername: Bool
    let accessToken, refreshToken: String
    let accessExpiresIn: Int
    var tokens: ServerTokens {
        ServerTokens(install_id: nil, access_token: accessToken, refresh_token: refreshToken, access_expires_in: accessExpiresIn)
    }
}

nonisolated struct GameQuestion: Decodable, Sendable, Equatable {
    /// `grid`, `finish`, `sprintGrid`, `sprintFinish`, `fastestLap`, `driverOfDay`, `firstRetirement`, `safetyCar`.
    let id: String
    /// `ordered`, `single` ou `yesno`.
    let kind: String
    /// Réponses minimales requises (absent pour les questions à choix unique).
    let min: Int?
    let max: Int?
    let risky: Bool?
}

nonisolated struct GameWeekend: Decodable, Sendable, Equatable {
    enum Status: String, Decodable, Sendable { case open, locked, scored }
    let round: Int
    let name, country: String
    /// ISO 3166-1 alpha-2 (« QA ») ; absent chez un serveur plus ancien.
    let countryCode: String?
    let sprint: Bool
    let qualifyingStart, lockAt, serverTime: Date
    let riskyDriver: String?
    let questions: [GameQuestion]
    let status: Status
}

nonisolated struct GameAnswers: Decodable, Sendable, Equatable {
    let answers: [String: [String]]
    let validated: Bool
    let validatedAt: Date?
    /// Réponses reprises du Grand Prix précédent au verrouillage ; nil sinon (ou si le serveur change de forme : jamais bloquant).
    let carried: [String: [String]]?

    private enum Key: String, CodingKey { case answers, validated, validatedAt, carried }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        answers = try c.decode([String: [String]].self, forKey: .answers)
        validated = try c.decode(Bool.self, forKey: .validated)
        validatedAt = try c.decodeIfPresent(Date.self, forKey: .validatedAt)
        carried = try? c.decodeIfPresent([String: [String]].self, forKey: .carried)
    }
}

/// `GET /v1/season/answers` : `{answers: {question: {answers, streak}}}`. La série est privée au joueur.
nonisolated struct GameSeasonAnswers: Decodable, Sendable, Equatable {
    struct Entry: Decodable, Sendable, Equatable { let answers: [String]; let streak: Int? }
    let answers: [String: Entry]
}
nonisolated struct GameProjection: Decodable, Sendable, Equatable { let projectedPoints, max: Double }

nonisolated struct GamePlayerRef: Decodable, Sendable, Equatable {
    let userId, username: String
    let helmet: GameHelmet?
}
/// `GET /v1/weekends/<round>/best-bets` : meilleurs scores du dernier Grand Prix noté.
nonisolated struct GameBestBet: Decodable, Sendable, Equatable {
    let userId, username: String
    let helmet: GameHelmet?
    let score: Double
    let finish: [String]
}
/// `GET /v1/weekends/<round>/rivals` : entrées `{rank, user_id, username, helmet, score_gap, top3_finish}`.
nonisolated struct GameRival: Decodable, Sendable, Equatable {
    let rank: Int?
    let userId, username: String
    let helmet: GameHelmet?
    let scoreGap: Double
    let top3Finish: [String]
}
nonisolated struct GameRivals: Decodable, Sendable, Equatable {
    let friends, above, below: [GameRival]
}

nonisolated struct GameResult: Decodable, Sendable, Equatable {
    let perQuestion: [String: Int]
    let correct: [String: [String]]
    let total, max: Double
    let perfect: Bool
}

/// Erreur renvoyée par le serveur : `{"detail":{"code","message"}}`, ou `{"detail":"…"}` (501 de la préproduction).
nonisolated struct GameError: Error, Equatable, Sendable {
    let status: Int
    let code: String
    let message: String
    var isLocked: Bool { status == 423 }
    var isAlreadyValidated: Bool { status == 409 }
    var isNotReady: Bool { status == 503 }
    /// Route pas encore déployée en préproduction : l'écran affiche « Pas encore disponible ».
    var isNotImplemented: Bool { status == 501 }
}
