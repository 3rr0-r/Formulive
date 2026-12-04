//
//  PredictionsSocial.swift
//  Formulive
//
//  Classements, amis, favoris, fiches joueurs, groupes, blocages, signalements, notifications et suppression du compte :
//  routes des lots 2 à 6 du serveur Game. Un échec est montré tel que le serveur le dit (`message`).
//

import SwiftUI

extension PRankRow {
    init(_ row: GameRankRow) {
        self.init(id: row.userId, name: row.username, helmet: PHelmet(row.helmet), gp: row.gpShare, season: row.seasonShare, isMe: row.isMe,
                  events: Set(row.events.compactMap { $0 == "perfect" ? PRowEvent.perfect : $0 == "streak" ? .streak : nil }),
                  rank: row.rank, isFriend: row.isFriend, isFavourite: row.isFavourite)
    }
}

extension PredictionsStore {
    // MARK: Lecture

    func isFriend(_ id: String) -> Bool { state.friends.contains { $0.userId == id } }
    func isFavorite(_ id: String) -> Bool { state.favourites.contains { $0.userId == id } }
    func isBlocked(_ id: String) -> Bool { state.blocks.contains { $0.userId == id } }
    func hasSentRequest(to id: String) -> Bool { state.requestsOut.contains { $0.to?.userId == id } }
    func rows(_ filter: String) -> [PRankRow] { state.rankRows[filter] ?? [] }
    var ranking: [PRankRow] { rows("all") }
    var myRank: Int? { ranking.first(where: \.isMe)?.rank }
    func member(_ id: String) -> PMember? {
        if let p = state.players[id]?.member { return p }
        return ranking.first { $0.id == id }.map { PMember(id: $0.id, name: $0.name, helmet: $0.helmet, gp: $0.gp, season: $0.season) }
    }
    func playerData(_ id: String) -> PPlayerData? { state.players[id] }

    // MARK: Chargement

    /// Classements, amis, favoris, demandes, blocages et groupes ; chaque lot échoue seul.
    func loadSocial() async {
        await loadRanking("all")
        await loadRanking("friends")
        await loadRanking("favourites")
        await loadFriends()
        await loadGroups()
        if let list = try? await client.blocks() { state.blocks = list }
    }

    func loadRanking(_ filter: String) async {
        do {
            let page = try await client.rankings(filter: filter)
            state.rankRows[filter] = Self.merge(page.rowsTop + page.rowsAround, into: [])
            state.rankCursor[filter] = page.nextCursor
            state.rankTotal[filter] = page.total
        } catch { report(error) }
    }

    func loadMoreRanking(_ filter: String) async {
        let before = rows(filter).count
        // The server's cursor moves one row at a time, so one page can bring nothing new.
        // shortcut: at most 20 pages per tap; ask the server for real pages if rankings get long.
        for _ in 0..<20 {
            guard rows(filter).count == before, let cursor = state.rankCursor[filter] else { return }
            do {
                let page = try await client.rankings(filter: filter, cursor: cursor)
                state.rankRows[filter] = Self.merge(page.rowsTop + page.rowsAround, into: rows(filter))
                let done = rows(filter).count >= page.total
                state.rankCursor[filter] = done ? nil : page.nextCursor
            } catch { report(error); return }
        }
    }

    private static func merge(_ incoming: [GameRankRow], into current: [PRankRow]) -> [PRankRow] {
        var seen = Set(current.map(\.id))
        var out = current
        for row in incoming where seen.insert(row.userId).inserted { out.append(PRankRow(row)) }
        return out.sorted { ($0.rank ?? .max) < ($1.rank ?? .max) }
    }

    func loadFriends() async {
        do {
            state.friends = try await client.friends()
            state.favourites = try await client.favourites()
            state.requestsIn = try await client.friendRequests(incoming: true)
            state.requestsOut = try await client.friendRequests(incoming: false)
        } catch { report(error) }
    }

    func loadGroups() async {
        do { state.groupList = try await client.groups() } catch { report(error) }
    }

    func loadGroup(_ id: String) async {
        do { state.groupDetails[id] = try await client.group(id) } catch { report(error) }
    }

    func loadPlayer(_ id: String) async {
        do {
            let p = try await client.player(id)
            let picks = (try? await client.playerPicks(id).rounds) ?? []
            let rounds = picks.map { r in
                PRound(round: r.round, score: Int(r.score), max: Int(r.max), perfect: r.perfect ?? false,
                       finish: r.answers["finish"] ?? [], grid: r.answers["grid"] ?? [], fastestLap: r.answers["fastestLap"]?.first)
            }.sorted { $0.round < $1.round }
            let row = ranking.first { $0.id == id }
            state.players[id] = PPlayerData(
                member: PMember(id: p.userId, name: p.username, helmet: PHelmet(p.helmet), gp: row?.gp ?? 0, season: row?.season ?? 0),
                isMe: p.userId == state.userId, rank: p.rank, rounds: rounds,
                season: PSeasonQ.allCases.map { ($0, p.seasonPicks[$0.rawValue] ?? []) }, bestStreak: 0,
                friendCount: p.userId == state.userId ? state.friends.count : 0,
                ownsGroup: state.groupList.contains { $0.isOwner && p.userId == state.userId },
                winRate: p.stats.winRate ?? 0, poleRate: p.stats.poleHitRate ?? 0, earnedBadges: Set(p.badges))
        } catch { report(error) }
    }

    func report(_ error: Error) {
        // Un écran quitté annule ses requêtes : ce n'est pas une panne réseau.
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return }
        message = Self.describe(error)
    }

    /// Exécute une action serveur, relit ce qu'elle change, et montre l'échec. Renvoie vrai si elle a réussi.
    @discardableResult
    private func perform(_ work: () async throws -> Void) async -> Bool {
        do { try await work(); return true } catch { report(error); return false }
    }

    // MARK: Amis, favoris, blocages, signalements

    func sendFriendRequest(to id: String) async {
        if await perform({ try await client.sendFriendRequest(to: id) }) { await loadFriends() }
    }
    func answerFriendRequest(_ request: GameFriendRequest, accept: Bool) async {
        let ok = await perform { accept ? try await client.acceptFriendRequest(request.id) : try await client.declineFriendRequest(request.id) }
        if ok { await loadFriends(); await loadRanking("friends") }
    }
    func cancelFriendRequest(_ request: GameFriendRequest) async {
        if await perform({ try await client.cancelFriendRequest(request.id) }) { await loadFriends() }
    }
    func removeFriend(_ id: String) async {
        if await perform({ try await client.removeFriend(id) }) { await loadFriends(); await loadRanking("friends") }
    }
    func toggleFavourite(_ id: String) async {
        let was = isFavorite(id)
        let ok = await perform { was ? try await client.removeFavourite(id) : try await client.addFavourite(id) }
        if ok { await loadFriends(); await loadRanking("favourites") }
    }
    func block(_ id: String) async {
        if await perform({ try await client.block(id) }) {
            do { state.blocks = try await client.blocks() } catch { message = Self.describe(error) }
            await loadFriends()
        }
    }
    func unblock(_ id: String) async {
        if await perform({ try await client.unblock(id) }) {
            do { state.blocks = try await client.blocks() } catch { message = Self.describe(error) }
        }
    }
    /// Renvoie vrai si le signalement est parti.
    func reportPlayer(_ id: String, reason: String, detail: String) async -> Bool {
        await perform { try await client.report(userId: id, reason: reason, detail: detail) }
    }

    // MARK: Groupes

    /// Renvoie l'identifiant du groupe créé.
    func createGroup(name: String, season: [String], gp: [String], approveJoins: Bool) async -> String? {
        do {
            let id = try await client.createGroup(name: name, seasonQuestions: season, gpQuestions: gp, approveJoins: approveJoins)
            await loadGroups()
            return id
        } catch { report(error); return nil }
    }
    /// nil : échec (message affiché) ; sinon vrai si membre, faux si en attente d'approbation.
    func joinGroup(code: String) async -> Bool? {
        do {
            let member = try await client.joinGroup(code: code.trimmingCharacters(in: .whitespaces).uppercased())
            await loadGroups()
            return member
        } catch { report(error); return nil }
    }
    func leaveGroup(_ id: String) async -> Bool {
        let ok = await perform { try await client.leaveGroup(id) }
        if ok { state.groupDetails[id] = nil; await loadGroups() }
        return ok
    }
    func updateGroup(_ id: String, name: String? = nil, approveJoins: Bool? = nil) async {
        if await perform({ try await client.updateGroup(id, name: name, approveJoins: approveJoins) }) { await loadGroup(id); await loadGroups() }
    }
    func resolveGroupRequest(_ id: String, user: String, approve: Bool) async {
        if await perform({ try await client.resolveGroupRequest(id, user: user, approve: approve) }) { await loadGroup(id); await loadGroups() }
    }
    func removeGroupMember(_ id: String, user: String, ban: Bool) async {
        let ok = await perform { ban ? try await client.banGroupMember(id, user: user) : try await client.removeGroupMember(id, user: user) }
        if ok { await loadGroup(id); await loadGroups() }
    }
    func unbanGroupMember(_ id: String, user: String) async {
        if await perform({ try await client.unbanGroupMember(id, user: user) }) { await loadGroup(id) }
    }
    func regenerateGroupCode(_ id: String) async {
        if await perform({ try await client.regenerateGroupCode(id) }) { await loadGroup(id); await loadGroups() }
    }

    // MARK: Notifications, suppression du compte

    func loadNotifications() async {
        if let settings = try? await client.notificationSettings() { state.notificationSettings = settings }
        if let list = try? await client.notifications() { state.inbox = list }
    }
    func setNotification(_ category: String, enabled: Bool) async {
        let previous = state.notificationSettings[category]
        state.notificationSettings[category] = enabled
        if !(await perform { try await client.setNotification(category: category, enabled: enabled) }) { state.notificationSettings[category] = previous }
    }
    /// `DELETE /v1/me` : le serveur efface le compte ; l'application oublie la session ensuite.
    func deleteAccount() async -> Bool {
        guard await perform({ try await client.deleteAccount() }) else { return false }
        signOut()
        return true
    }
}

// MARK: - Écrans

/// Amis, demandes reçues et favoris, dans la page de profil.
struct PFriendsBody: View {
    @Environment(PredictionsStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(store.state.requestsIn, id: \.id) { request in
                HStack {
                    PHelmetAvatar(helmet: PHelmet(request.from?.helmet) ?? PHelmet(), size: 26)
                    Text(verbatim: request.from?.username ?? store.member(request.from?.userId ?? "")?.name ?? "").font(.px(13))
                    Spacer()
                    Button("Accept") { Task { await store.answerFriendRequest(request, accept: true) } }.buttonStyle(PButtonStyle())
                    Button("Decline") { Task { await store.answerFriendRequest(request, accept: false) } }.buttonStyle(PButtonStyle(tint: .red, filled: false))
                }
            }
            ForEach(store.state.friends, id: \.userId) { f in
                PLink(value: PRoute.player(f.userId)) {
                    HStack {
                        PHelmetAvatar(helmet: PHelmet(f.helmet), size: 26)
                        Text(verbatim: f.username).font(.px(13))
                        if f.isFavourite { Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(PPalette.warn) }
                        Spacer()
                        Text(verbatim: f.rank.map { "#\($0)" } ?? "—").font(.px(12)).foregroundStyle(PPalette.dim)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            ForEach(store.state.favourites.filter { fav in !store.isFriend(fav.userId) }, id: \.userId) { p in
                PLink(value: PRoute.player(p.userId)) {
                    HStack {
                        PHelmetAvatar(helmet: PHelmet(p.helmet), size: 26)
                        Text(verbatim: p.username).font(.px(13))
                        Image(systemName: "star.fill").font(.system(size: 10)).foregroundStyle(PPalette.warn)
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if store.state.friends.isEmpty && store.state.favourites.isEmpty && store.state.requestsIn.isEmpty {
                Text("Open a player from the ranking to add them as a friend or favourite.").font(.px(12, .regular)).foregroundStyle(PPalette.dim)
            }
        }
    }
}

/// Réglages du jeu : notifications, joueurs bloqués, suppression du compte.
struct PAccountSettingsView: View {
    @Environment(PredictionsStore.self) private var store
    @State private var confirmDelete = false
    private static let categories: [(String, LocalizedStringKey)] = [
        ("lock_reminder", "Lock reminder"), ("results", "Results"), ("friend_request", "Friend requests"), ("group_invitation", "Group invitations"),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    PTitle("Notifications")
                    ForEach(Self.categories, id: \.0) { key, title in
                        Toggle(isOn: Binding(get: { store.state.notificationSettings[key] ?? true },
                                             set: { v in Task { await store.setNotification(key, enabled: v) } })) {
                            Text(title).font(.px(13))
                        }.tint(PPalette.good)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).pCard()

                VStack(alignment: .leading, spacing: 8) {
                    PTitle("Inbox")
                    if store.state.inbox.isEmpty { Text("Nothing yet.").font(.px(12, .regular)).foregroundStyle(PPalette.dim) }
                    ForEach(Array(store.state.inbox.enumerated()), id: \.offset) { _, n in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: n.title ?? n.type ?? "").font(.px(13))
                            if let body = n.body { Text(verbatim: body).font(.px(11, .regular)).foregroundStyle(PPalette.dim) }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).pCard()

                VStack(alignment: .leading, spacing: 8) {
                    PTitle("Blocked players")
                    if store.state.blocks.isEmpty { Text("Nobody blocked.").font(.px(12, .regular)).foregroundStyle(PPalette.dim) }
                    ForEach(store.state.blocks, id: \.userId) { p in
                        HStack {
                            Text(verbatim: p.username).font(.px(13))
                            Spacer()
                            Button("Unblock") { Task { await store.unblock(p.userId) } }.buttonStyle(PButtonStyle(filled: false))
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).pCard()

                #if DEBUG
                Button {
                    Task {
                        _ = try? await store.client.send("POST", "/v1/debug/test-fixtures")
                        await store.refresh()
                    }
                } label: { Text("Load staging test data").frame(maxWidth: .infinity) }
                    .buttonStyle(PButtonStyle(tint: PPalette.warn, filled: false))
                #endif
                VStack(alignment: .leading, spacing: 8) {
                    PTitle("Account")
                    Text("Deleting your account erases your profile, picks and groups from the server. This cannot be undone.")
                        .font(.px(11, .regular)).foregroundStyle(PPalette.dim)
                    Button { confirmDelete = true } label: { Text("Delete my account").frame(maxWidth: .infinity) }
                        .buttonStyle(PButtonStyle(tint: .red, filled: false))
                    if let message = store.message { Text(verbatim: message).font(.px(12, .regular)).foregroundStyle(.red) }
                }.frame(maxWidth: .infinity, alignment: .leading).pCard()
            }
            .frame(maxWidth: 700).padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: .infinity)
        }
        .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
        .task { store.message = nil; await store.loadNotifications() }
        .confirmationDialog("Delete your account for good?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete my account", role: .destructive) { Task { _ = await store.deleteAccount() } }
        }
    }
}

/// Boutons ami, favori, blocage et signalement d'une fiche joueur.
struct PPlayerActions: View {
    @Environment(PredictionsStore.self) private var store
    let id: String
    @State private var reporting = false
    @State private var reason = GameReportReason.all[0]
    @State private var reported = false
    @State private var confirmBlock = false

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                if store.isFriend(id) {
                    Button { Task { await store.removeFriend(id) } } label: { Label("Remove friend", systemImage: "person.badge.minus").frame(maxWidth: .infinity) }
                        .buttonStyle(PButtonStyle(tint: PPalette.warn, filled: false))
                } else if store.hasSentRequest(to: id) {
                    Text("Request sent").font(.px(12)).foregroundStyle(PPalette.dim).frame(maxWidth: .infinity)
                } else {
                    Button { Task { await store.sendFriendRequest(to: id) } } label: { Label("Add friend", systemImage: "person.badge.plus").frame(maxWidth: .infinity) }
                        .buttonStyle(PButtonStyle())
                }
                Button { Task { await store.toggleFavourite(id) } } label: {
                    Image(systemName: store.isFavorite(id) ? "star.fill" : "star").frame(minWidth: 24)
                }.buttonStyle(PButtonStyle(tint: PPalette.warn, filled: store.isFavorite(id))).accessibilityLabel("Favourite")
            }
            HStack(spacing: 8) {
                Button { reporting = true } label: { Label("Report", systemImage: "flag").frame(maxWidth: .infinity) }
                    .buttonStyle(PButtonStyle(tint: PPalette.dim, filled: false))
                Button { if store.isBlocked(id) { Task { await store.unblock(id) } } else { confirmBlock = true } } label: {
                    Label(store.isBlocked(id) ? "Unblock" : "Block", systemImage: "nosign").frame(maxWidth: .infinity)
                }.buttonStyle(PButtonStyle(tint: .red, filled: false))
            }
            if reported { Text("Report sent. Thank you.").font(.px(11, .regular)).foregroundStyle(PPalette.good) }
        }
        .confirmationDialog("Block this player?", isPresented: $confirmBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) { Task { await store.block(id) } }
        } message: { Text("They will not be able to send you friend requests.") }
        .confirmationDialog("Why are you reporting this player?", isPresented: $reporting, titleVisibility: .visible) {
            ForEach(GameReportReason.all, id: \.self) { r in
                Button(r.replacingOccurrences(of: "_", with: " ")) { Task { reported = await store.reportPlayer(id, reason: r, detail: "") } }
            }
        }
    }
}
