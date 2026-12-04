//
//  GameSocial.swift
//  Formulive
//
//  Lots 2 à 6 du serveur Game : classements, fiches joueurs, amis, favoris, groupes, blocages, signalements,
//  notifications et suppression du compte (API.md, « Ranking », « Players », « Friends », « Groups »).
//

import Foundation

nonisolated struct GamePerson: Decodable, Sendable, Equatable {
    let userId, username: String
    let helmet: GameHelmet?
}

nonisolated struct GameRankRow: Decodable, Sendable, Equatable {
    /// nil : joueur sans week-end noté, listé en dernier.
    let rank: Int?
    let userId, username: String
    let helmet: GameHelmet?
    let score, gpShare, seasonShare: Double
    let events: [String]
    let isMe, isFriend, isFavourite: Bool

    /// Les lignes d'un classement de groupe omettent `season_share`, `events` et les drapeaux (préproduction, 2026-11-25).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        rank = try c.decodeIfPresent(Int.self, forKey: .rank)
        userId = try c.decode(String.self, forKey: .userId)
        username = try c.decode(String.self, forKey: .username)
        helmet = try c.decodeIfPresent(GameHelmet.self, forKey: .helmet)
        score = try c.decodeIfPresent(Double.self, forKey: .score) ?? 0
        gpShare = try c.decodeIfPresent(Double.self, forKey: .gpShare) ?? 0
        seasonShare = try c.decodeIfPresent(Double.self, forKey: .seasonShare) ?? 0
        events = try c.decodeIfPresent([String].self, forKey: .events) ?? []
        isMe = try c.decodeIfPresent(Bool.self, forKey: .isMe) ?? false
        isFriend = try c.decodeIfPresent(Bool.self, forKey: .isFriend) ?? false
        isFavourite = try c.decodeIfPresent(Bool.self, forKey: .isFavourite) ?? false
    }
    private enum Key: String, CodingKey { case rank, userId, username, helmet, score, gpShare, seasonShare, events, isMe, isFriend, isFavourite }
}

nonisolated struct GameRankingPage: Decodable, Sendable, Equatable {
    let rowsTop, rowsAround: [GameRankRow]
    let total: Int
    let nextCursor, prevCursor: String?
}

nonisolated struct GameFriend: Decodable, Sendable, Equatable {
    let userId, username: String
    let helmet: GameHelmet?
    let rank: Int?
    let isFavourite: Bool
}

nonisolated struct GameFriendRequest: Decodable, Sendable, Equatable {
    /// Le serveur envoie `from`/`to` soit comme objet `{user_id, username, helmet}`, soit comme simple identifiant (préproduction, 2026-11-25).
    struct Party: Decodable, Sendable, Equatable {
        let userId: String
        let username: String?
        let helmet: GameHelmet?
        init(from decoder: Decoder) throws {
            if let id = try? decoder.singleValueContainer().decode(String.self) { userId = id; username = nil; helmet = nil; return }
            let c = try decoder.container(keyedBy: Key.self)
            userId = try c.decode(String.self, forKey: .userId)
            username = try c.decodeIfPresent(String.self, forKey: .username)
            helmet = try c.decodeIfPresent(GameHelmet.self, forKey: .helmet)
        }
        private enum Key: String, CodingKey { case userId, username, helmet }
    }
    let id: String
    let from: Party?
    let to: Party?
}

nonisolated struct GameGroupSummary: Decodable, Sendable, Equatable, Identifiable {
    let id, name, code, ownerId, role: String
    let memberCount, maxMembers: Int
    var isOwner: Bool { role == "owner" }
}

nonisolated struct GameGroupDetail: Decodable, Sendable, Equatable {
    struct Group: Decodable, Sendable, Equatable {
        let id, name, code, ownerId: String
        let approveJoins: Bool
        let maxMembers: Int
        let gpQuestions, seasonQuestions: [String]
    }
    struct Member: Decodable, Sendable, Equatable { let userId, username: String; let helmet: GameHelmet?; let role: String }
    let group: Group
    let members: [Member]
    let ranking: [GameRankRow]
    /// Réservés au propriétaire (le serveur les met à la racine : `pending_requests`, `bans`).
    let pendingRequests: [GamePerson]
    let bans: [GamePerson]

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        group = try c.decode(Group.self, forKey: .group)
        members = try c.decode([Member].self, forKey: .members)
        ranking = try c.decode([GameRankRow].self, forKey: .ranking)
        pendingRequests = try c.decodeIfPresent([GamePerson].self, forKey: .pendingRequests) ?? []
        bans = try c.decodeIfPresent([GamePerson].self, forKey: .bans) ?? []
    }
    private enum Key: String, CodingKey { case group, members, ranking, pendingRequests, bans }
}

nonisolated struct GamePlayer: Decodable, Sendable, Equatable {
    struct Stats: Decodable, Sendable, Equatable {
        let winRate, poleHitRate: Double?
        let racesPlayed: Int?
        let bestGpScore: Int?
        let avgScorePct: Double?
    }
    struct Score: Decodable, Sendable, Equatable { let round: Int; let score, max: Double; let perfect: Bool? }
    let userId, username: String
    let helmet: GameHelmet?
    let rank: Int?
    let stats: Stats
    let badges: [String]
    let scoreHistory: [Score]
    let seasonPicks: [String: [String]]
}

nonisolated struct GamePlayerPicks: Decodable, Sendable, Equatable {
    struct Round: Decodable, Sendable, Equatable {
        let round: Int
        let answers: [String: [String]]
        let score, max: Double
        let perfect: Bool?
    }
    let rounds: [Round]
}

nonisolated struct GameNotification: Decodable, Sendable, Equatable {
    let id: String?
    /// `lock_reminder`, `results`, `friend_request`, `group_invitation`.
    let type: String?
    let title, body: String?
    let read: Bool?
}

nonisolated struct GameReportReason {
    static let all = ["spam", "abuse", "cheating", "other"]
}

extension GameClient {
    // MARK: Classement et joueurs

    func rankings(filter: String, cursor: String? = nil) async throws -> GameRankingPage {
        var path = "/v1/rankings?filter=\(filter)"
        if let cursor, let encoded = cursor.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) { path += "&cursor=\(encoded)" }
        return try await get(path)
    }
    func player(_ id: String) async throws -> GamePlayer { try await get("/v1/players/\(id)") }
    func playerPicks(_ id: String, limit: Int = 20) async throws -> GamePlayerPicks { try await get("/v1/players/\(id)/picks?limit=\(limit)") }

    // MARK: Amis, favoris, blocages, signalements

    func friends() async throws -> [GameFriend] {
        struct Reply: Decodable { let friends: [GameFriend] }
        return try await get("/v1/friends", as: Reply.self).friends
    }
    func friendRequests(incoming: Bool) async throws -> [GameFriendRequest] {
        struct Reply: Decodable { let requests: [GameFriendRequest] }
        return try await get("/v1/friends/requests?dir=\(incoming ? "in" : "out")", as: Reply.self).requests
    }
    func sendFriendRequest(to id: String) async throws {
        _ = try await send("POST", "/v1/friends/requests", json: try JSONEncoder().encode(["to_user_id": id]))
    }
    func acceptFriendRequest(_ id: String) async throws { _ = try await send("POST", "/v1/friends/requests/\(id)/accept") }
    func declineFriendRequest(_ id: String) async throws { _ = try await send("POST", "/v1/friends/requests/\(id)/decline") }
    func cancelFriendRequest(_ id: String) async throws { _ = try await send("DELETE", "/v1/friends/requests/\(id)") }
    func removeFriend(_ id: String) async throws { _ = try await send("DELETE", "/v1/friends/\(id)") }

    func favourites() async throws -> [GamePerson] {
        struct Reply: Decodable { let favourites: [GamePerson] }
        return try await get("/v1/favourites", as: Reply.self).favourites
    }
    func addFavourite(_ id: String) async throws { _ = try await send("POST", "/v1/favourites", json: try JSONEncoder().encode(["user_id": id])) }
    func removeFavourite(_ id: String) async throws { _ = try await send("DELETE", "/v1/favourites/\(id)") }

    func blocks() async throws -> [GamePerson] {
        struct Reply: Decodable { let blocks: [GamePerson] }
        return try await get("/v1/blocks", as: Reply.self).blocks
    }
    func block(_ id: String) async throws { _ = try await send("POST", "/v1/blocks", json: try JSONEncoder().encode(["user_id": id])) }
    func unblock(_ id: String) async throws { _ = try await send("DELETE", "/v1/blocks/\(id)") }
    func report(userId: String, reason: String, detail: String? = nil) async throws {
        var body = ["user_id": userId, "reason": reason]
        if let detail, !detail.isEmpty { body["detail"] = detail }
        _ = try await send("POST", "/v1/reports", json: try JSONEncoder().encode(body))
    }

    // MARK: Groupes

    func groups() async throws -> [GameGroupSummary] {
        struct Reply: Decodable { let groups: [GameGroupSummary] }
        return try await get("/v1/groups", as: Reply.self).groups
    }
    /// `201 {group, code}` : seul l'identifiant est utile, le détail est relu ensuite.
    func createGroup(name: String, seasonQuestions: [String], gpQuestions: [String], approveJoins: Bool) async throws -> String {
        struct Body: Encodable { let name: String; let season_questions, gp_questions: [String]; let approve_joins: Bool }
        struct Reply: Decodable { struct G: Decodable { let id: String }; let group: G }
        let body = Body(name: name, season_questions: seasonQuestions, gp_questions: gpQuestions, approve_joins: approveJoins)
        return try Self.decoder.decode(Reply.self, from: try await send("POST", "/v1/groups", json: try JSONEncoder().encode(body))).group.id
    }
    /// `true` : membre tout de suite ; `false` : demande en attente d'approbation (`202`).
    func joinGroup(code: String) async throws -> Bool {
        guard let url = URL(string: base() + "/v1/groups/join") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(["code": code])
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, http) = try await transport(request)
        guard (200..<300).contains(http.statusCode) else { throw Self.error(status: http.statusCode, body: data) }
        return http.statusCode == 200
    }
    func group(_ id: String) async throws -> GameGroupDetail { try await get("/v1/groups/\(id)") }
    func groupAnswers(_ id: String, round: Int) async throws -> [String: [String]] {
        struct Reply: Decodable { let answers: [String: [String]] }
        let raw = try await send("GET", "/v1/groups/\(id)/answers?round=\(round)")
        return try Self.decoder.decode(Reply.self, from: raw).answers
    }
    func saveGroupAnswers(_ id: String, round: Int, _ answers: [String: [String]]) async throws {
        _ = try await send("PUT", "/v1/groups/\(id)/answers?round=\(round)", json: try JSONEncoder().encode(["answers": answers]))
    }
    func leaveGroup(_ id: String) async throws { _ = try await send("POST", "/v1/groups/\(id)/leave") }
    func updateGroup(_ id: String, name: String?, approveJoins: Bool?) async throws {
        struct Body: Encodable { let name: String?; let approve_joins: Bool? }
        _ = try await send("PATCH", "/v1/groups/\(id)", json: try JSONEncoder().encode(Body(name: name, approve_joins: approveJoins)))
    }
    func resolveGroupRequest(_ id: String, user: String, approve: Bool) async throws {
        _ = try await send("POST", "/v1/groups/\(id)/requests/\(user)/\(approve ? "approve" : "decline")")
    }
    func removeGroupMember(_ id: String, user: String) async throws { _ = try await send("DELETE", "/v1/groups/\(id)/members/\(user)") }
    func banGroupMember(_ id: String, user: String) async throws { _ = try await send("POST", "/v1/groups/\(id)/members/\(user)/ban") }
    func unbanGroupMember(_ id: String, user: String) async throws { _ = try await send("DELETE", "/v1/groups/\(id)/bans/\(user)") }
    func regenerateGroupCode(_ id: String) async throws {
        _ = try await send("POST", "/v1/groups/\(id)/code/regenerate")
    }

    // MARK: Notifications et compte

    func notificationSettings() async throws -> [String: Bool] {
        struct Reply: Decodable { let settings: [String: Bool] }
        return try await get("/v1/notifications/settings", as: Reply.self).settings
    }
    func setNotification(category: String, enabled: Bool) async throws {
        struct Body: Encodable { let category: String; let enabled: Bool }
        _ = try await send("PUT", "/v1/notifications/settings", json: try JSONEncoder().encode(Body(category: category, enabled: enabled)))
    }
    func notifications() async throws -> [GameNotification] {
        struct Reply: Decodable { let notifications: [GameNotification] }
        return try await get("/v1/notifications", as: Reply.self).notifications
    }
    func registerDevice(token: String) async throws {
        _ = try await send("POST", "/v1/notifications/device", json: try JSONEncoder().encode(["token": token, "platform": "ios"]))
    }
    /// Efface le compte et ses données côté serveur (`DELETE /v1/me`).
    func deleteAccount() async throws { _ = try await send("DELETE", "/v1/me") }
}
