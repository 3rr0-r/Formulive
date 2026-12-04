//
//  PredictionsStore.swift
//  Formulive
//
//  Magasin du jeu : tout vient du serveur Game (GameClient). Seul l'état de connexion est conservé sur l'appareil.
//  Classements, amis, groupes et fiches joueurs viennent des routes des lots 2 à 6 (PredictionsSocial.swift) ; aucune donnée inventée.
//

import SwiftUI
import Observation

/// Seul état conservé entre deux lancements ; le reste est relu du serveur.
nonisolated struct PAccount: Codable, Sendable {
    var signedIn = false
    var provider = "apple"
}

nonisolated struct PState: Sendable {
    var signedIn = false
    var needsUsername = false
    var userId = ""
    var username = ""
    var provider = "apple"
    var helmet = PHelmet()
    var remindersOn = false
    var lastRename: Date?
    var garage: [PHelmet] = []
    /// Numéro de case serveur de chaque casque de `garage` (même ordre).
    var garageSlots: [Int] = []
    var stats: GameMe.Stats?
    var badges: [String] = []

    var weekend: GameWeekend?
    var gp: [String: [String]] = [:]
    var gpValidated = false
    /// Réponses reprises du Grand Prix précédent au verrouillage (nil si aucune).
    var carried: [String: [String]]?
    var result: PResult?

    var season: [String: [String]] = [:]
    var streak: [String: Int] = [:]
    var seasonProjection: GameProjection?

    /// Classements par filtre (`all`, `friends`, `favourites`), page courante et curseur de la suite.
    var rankRows: [String: [PRankRow]] = [:]
    var rankCursor: [String: String] = [:]
    var rankTotal: [String: Int] = [:]
    var friends: [GameFriend] = []
    var favourites: [GamePerson] = []
    var requestsIn: [GameFriendRequest] = []
    var requestsOut: [GameFriendRequest] = []
    var blocks: [GamePerson] = []
    var groupList: [GameGroupSummary] = []
    var groupDetails: [String: GameGroupDetail] = [:]
    var players: [String: PPlayerData] = [:]
    var notificationSettings: [String: Bool] = [:]
    var inbox: [GameNotification] = []
}

extension PHelmet {
    init(_ wire: GameHelmet?) {
        guard let wire else { self.init(); return }
        self.init(shell: wire.shell, accent: wire.accent, visor: PVisor(rawValue: wire.visor) ?? .grey,
                  sticker: PSticker(rawValue: wire.sticker) ?? .none)
    }
    var wire: GameHelmet { GameHelmet(shell: shell, accent: accent, visor: visor.rawValue, sticker: sticker.rawValue) }
}

@MainActor @Observable
final class PredictionsStore {
    /// Partagé : l'écran Réglages > Debug pilote le même magasin que l'onglet.
    static let shared = PredictionsStore()
    private static let key = "predictions.account"
    var state = PState() {
        didSet {
            if state.helmet != oldValue.helmet, !applyingServer { scheduleHelmetSave() }
            if state.remindersOn != oldValue.remindersOn, !applyingServer { scheduleRemindersSave() }
        }
    }

    /// Dernier échec à montrer à l'écran (texte du serveur ou « pas de réseau »).
    var message: String?
    var isLoading = false
    /// false : routes de saison pas encore en ligne côté serveur.
    var seasonLive = true
    var trends: [String: [String: Double]] = [:]
    var bestBets: [GameBestBet] = []
    var rivalList: GameRivals?

    let client: GameClient
    private var applyingServer = false
    /// Écart horloge serveur − horloge de l'appareil, relevé avec le Grand Prix.
    private var clockOffset: TimeInterval = 0
    private var helmetTask: Task<Void, Never>?
    private var remindersTask: Task<Void, Never>?
    private var answersTask: Task<Void, Never>?
    private var lockTask: Task<Void, Never>?

    init(client: GameClient = .shared) {
        self.client = client
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let account = try? JSONDecoder().decode(PAccount.self, from: data) {
            state.signedIn = account.signedIn
            state.provider = account.provider
        }
    }
    private func saveAccount() {
        let account = PAccount(signedIn: state.signedIn, provider: state.provider)
        if let data = try? JSONEncoder().encode(account) { UserDefaults.standard.set(data, forKey: Self.key) }
    }

    static func describe(_ error: Error) -> String {
        if let e = error as? GameError {
            if e.isNotImplemented { return String(localized: "Not available yet.") }
            return e.message.isEmpty ? e.code : e.message
        }
        if error is URLError { return String(localized: "No connection to the server.") }
        #if DEBUG
        return "\(error)"
        #else
        return String(localized: "Something went wrong.")
        #endif
    }

    // MARK: Compte

    func signInWithApple(identityToken: String, authorizationCode: String, nonce: String, fullName: String?, username: String?) async {
        await authenticate("apple") {
            try await self.client.signInWithApple(identityToken: identityToken, authorizationCode: authorizationCode, nonce: nonce,
                                                  fullName: fullName, username: username)
        }
    }

    /// Création : le serveur envoie un e-mail de vérification (validé d'office sur les installations de débogage de la préproduction).
    func register(email: String, password: String, username: String) async {
        do {
            try await client.register(email: email, password: password, username: username)
            await signInWithEmail(email: email, password: password)
        } catch { message = Self.describe(error) }
    }

    func signInWithEmail(email: String, password: String) async {
        await authenticate("email") { try await self.client.login(email: email, password: password) }
    }

    private func authenticate(_ provider: String, _ call: () async throws -> GameAuthReply) async {
        message = nil
        isLoading = true
        defer { isLoading = false }
        do {
            let reply = try await call()
            state.signedIn = true
            state.provider = provider
            state.needsUsername = reply.needsUsername
            saveAccount()
            await refresh()
        } catch { message = Self.describe(error) }
    }

    /// Premier pseudo (une seule fois, hors règle des 14 jours).
    func claimUsername(_ name: String) async -> PNameError? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if let e = PNameFilter.check(n) { return e }
        do {
            try await client.claimUsername(n)
            state.username = n
            state.needsUsername = false
            return nil
        } catch { return Self.nameError(error) }
    }

    /// Déconnexion : `POST /v1/auth/logout` détache le compte de l'installation (réponse : paire anonyme neuve, adoptée par le signer) ;
    /// l'état local est vidé tout de suite, même si l'appel échoue.
    func signOut() {
        if state.signedIn, let signer = ServerEnvironment.current.signer as? ServerInstallSigner {
            Task { try? await signer.logout() }
        }
        helmetTask?.cancel(); remindersTask?.cancel(); answersTask?.cancel(); lockTask?.cancel()
        applyingServer = true
        state = PState()
        applyingServer = false
        trends = [:]; bestBets = []; rivalList = nil
        message = nil
        saveAccount()
    }

    // MARK: Chargement

    /// Relit le profil, le Grand Prix, les réponses, le résultat et la saison.
    func refresh() async {
        guard state.signedIn else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let me = try await client.me()
            applyingServer = true
            state.userId = me.userId
            state.username = me.username
            state.needsUsername = me.needsUsername
            state.lastRename = me.lastRenameAt
            state.helmet = PHelmet(me.helmet)
            state.remindersOn = me.reminders.enabled
            state.stats = me.stats
            state.badges = me.badges
            let slots = me.garage.compactMap { $0 }
            state.garage = slots.map { PHelmet($0.helmet) }
            state.garageSlots = slots.map(\.slot)
            applyingServer = false
        } catch let e as GameError where e.status == 401 {
            signOut()
            message = String(localized: "Your session ended. Sign in again.")
            return
        } catch { message = Self.describe(error); return }
        await loadWeekend()
        await loadSeason()
        await loadSocial()
    }

    func loadWeekend() async {
        do {
            let w = try await client.currentWeekend()
            clockOffset = w.serverTime.timeIntervalSince(Date())
            state.weekend = w
            let a = try await client.answers(round: w.round)
            state.gp = a.answers
            state.gpValidated = a.validated
            state.carried = a.carried
            state.result = nil
            if w.status != .open { await loadResult(round: w.round) }
            scheduleLockRefresh()
        } catch { message = Self.describe(error) }
    }

    private func loadResult(round: Int) async {
        do {
            let r = try await client.result(round: round)
            state.result = PResult(answers: r.correct, earned: r.perQuestion, total: r.total, max: r.max, perfect: r.perfect)
        } catch let e as GameError where e.isNotReady {
            state.result = nil
        } catch { message = Self.describe(error) }
    }

    /// Au verrouillage le serveur complète les réponses manquantes : on les relit à ce moment-là.
    private func scheduleLockRefresh() {
        lockTask?.cancel()
        guard let w = state.weekend, w.status == .open else { return }
        let wait = lockDate.timeIntervalSinceNow + 1
        lockTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, wait)))
            guard !Task.isCancelled else { return }
            await self?.loadWeekend()
        }
    }

    func loadSeason() async {
        do {
            let s = try await client.seasonAnswers()
            state.season = s.answers.mapValues(\.answers)
            state.streak = s.answers.compactMapValues(\.streak)
            state.seasonProjection = try? await client.seasonProjection()
            seasonLive = true
        } catch let e as GameError where e.isNotImplemented || e.status == 404 {
            seasonLive = false
        } catch { message = Self.describe(error) }
    }

    /// Tendances, meilleurs paris du dernier Grand Prix et rivaux (les rivaux restent vides jusqu'au verrouillage).
    func loadAfterValidation() async {
        guard let round = state.weekend?.round else { return }
        trends = (try? await client.trends(round: round)) ?? [:]
        bestBets = (try? await client.bestBets(round: round)) ?? []
        rivalList = try? await client.rivals(round: round)
    }

    // MARK: Profil : pseudo, casque, garage, rappels

    static let renameDelay: TimeInterval = 14 * 86400
    var nextRename: Date? { state.lastRename.map { $0.addingTimeInterval(Self.renameDelay) } }
    var canRename: Bool { nextRename.map { Date() >= $0 } ?? true }

    private static func nameError(_ error: Error) -> PNameError {
        guard let e = error as? GameError else { return .network }
        switch e.status {
        case 429: return .tooSoon
        case 409: return e.code.contains("taken") ? .taken : .banned
        case 400: return e.code.contains("length") ? .length : .characters
        default: return .network
        }
    }

    /// Renvoie la raison du refus, nil si le changement est fait.
    func rename(_ name: String) async -> PNameError? {
        let n = name.trimmingCharacters(in: .whitespaces)
        if n == state.username { return nil }
        guard canRename else { return .tooSoon }
        if let e = PNameFilter.check(n) { return e }
        do {
            try await client.rename(n)
            state.username = n
            state.lastRename = Date()
            return nil
        } catch { return Self.nameError(error) }
    }

    private func scheduleHelmetSave() {
        helmetTask?.cancel()
        let helmet = state.helmet
        helmetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            do { try await client.saveHelmet(helmet.wire) } catch { message = Self.describe(error) }
        }
    }
    private func scheduleRemindersSave() {
        remindersTask?.cancel()
        let on = state.remindersOn
        remindersTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            do { try await client.setReminders(enabled: on, beforeLockMinutes: 120) } catch { message = Self.describe(error) }
        }
    }

    func saveToGarage() async {
        let h = state.helmet
        guard !state.garage.contains(h), state.garage.count < 6 else { return }
        do {
            let slot = try await client.addToGarage(h.wire)
            state.garage.append(h)
            state.garageSlots.append(slot)
        } catch { message = Self.describe(error) }
    }
    func removeFromGarage(_ h: PHelmet) async {
        guard let i = state.garage.firstIndex(of: h) else { return }
        do {
            try await client.removeFromGarage(slot: state.garageSlots[i])
            state.garage.remove(at: i)
            state.garageSlots.remove(at: i)
        } catch { message = Self.describe(error) }
    }

    // MARK: Grand Prix

    var weekend: PWeekend? { state.weekend.map(PWeekend.init) }
    /// Heure du verrou sur l'horloge de l'appareil (le serveur seul décide : `lock_at` + écart d'horloge).
    var lockDate: Date { (state.weekend?.lockAt ?? .distantFuture).addingTimeInterval(-clockOffset) }
    var isLocked: Bool { state.weekend.map { $0.status != .open || Date() >= lockDate } ?? true }
    var hasResult: Bool { state.result != nil }
    var questions: [PQ] { (state.weekend?.questions ?? []).compactMap { PQ(rawValue: $0.id) } }
    var riskyDriver: String { state.weekend?.riskyDriver ?? "" }
    var isValidated: Bool { state.gpValidated }
    var completeCount: Int { questions.filter(isComplete).count }
    var allComplete: Bool { !questions.isEmpty && completeCount == questions.count }
    var canEdit: Bool { state.weekend != nil && !isLocked && !state.gpValidated && !hasResult }

    func answer(_ q: PQ) -> [String] { state.gp[q.rawValue] ?? [] }
    func isComplete(_ q: PQ) -> Bool { q.isYesNo ? answer(q).count == 1 : answer(q).count >= q.minPlaces }
    /// Réponse reprise du Grand Prix précédent (affichée après le verrou).
    func isCarried(_ q: PQ) -> Bool { state.carried?[q.rawValue] != nil && !state.gpValidated }

    func setAnswer(_ q: PQ, _ values: [String]) {
        guard canEdit else { return }
        state.gp[q.rawValue] = values
        answersTask?.cancel()
        answersTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            await self?.pushAnswers()
        }
    }

    /// Le serveur refuse un classement plus court que le minimum (`400 bad_length`) : seules les questions complètes sont envoyées.
    private func pushAnswers() async {
        guard let round = state.weekend?.round else { return }
        let complete = Dictionary(uniqueKeysWithValues: questions.filter(isComplete).map { ($0.rawValue, answer($0)) })
        guard !complete.isEmpty else { return }
        do { try await client.saveAnswers(round: round, complete) } catch {
            message = Self.describe(error)
            if let e = error as? GameError, e.isLocked || e.isAlreadyValidated { await loadWeekend() }
        }
    }

    /// Validation unique pour tout le Grand Prix.
    func validateAll() async {
        guard canEdit, allComplete, let round = state.weekend?.round else { return }
        answersTask?.cancel()
        isLoading = true
        defer { isLoading = false }
        do {
            try await client.saveAnswers(round: round, Dictionary(uniqueKeysWithValues: questions.map { ($0.rawValue, answer($0)) }))
            try await client.validate(round: round)
            state.gpValidated = true
            await loadAfterValidation()
        } catch {
            message = Self.describe(error)
            if let e = error as? GameError, e.isLocked || e.isAlreadyValidated { await loadWeekend() }
        }
    }

    // MARK: Saison

    func seasonPicks(_ q: PSeasonQ) -> [String] { state.season[q.rawValue] ?? [] }
    func streak(_ q: PSeasonQ) -> Int { state.streak[q.rawValue] ?? 0 }
    /// min(2, 1 + 0,04 × série) : formule publiée par le serveur (API.md, « Season »), qui reste seul juge des points.
    func multiplier(_ q: PSeasonQ) -> Double { min(2, 1 + 0.04 * Double(streak(q))) }

    func setSeason(_ q: PSeasonQ, picks: [String]) async {
        var next = state.season
        next[q.rawValue] = picks
        do {
            try await client.saveSeason(next)
            if picks != seasonPicks(q) { state.streak[q.rawValue] = 0 }
            state.season = next
            state.seasonProjection = try? await client.seasonProjection()
        } catch { message = Self.describe(error) }
    }

    /// Points projetés / maximum (0…1), tels que calculés par le serveur.
    var seasonShare: Double {
        guard let p = state.seasonProjection, p.max > 0 else { return 0 }
        return min(1, p.projectedPoints / p.max)
    }

    // MARK: Autres joueurs (après le verrou)

    nonisolated struct Rival: Identifiable {
        let id: String, name: String, helmet: PHelmet, rank: Int?, gap: Double, isFriend: Bool, picks: [String]
    }
    var rivals: [Rival] {
        guard let r = rivalList else { return [] }
        func map(_ list: [GameRival], friend: Bool) -> [Rival] {
            list.map { Rival(id: $0.userId, name: $0.username, helmet: PHelmet($0.helmet), rank: $0.rank, gap: $0.scoreGap,
                             isFriend: friend, picks: $0.top3Finish) }
        }
        return map(r.above, friend: false) + map(r.friends, friend: true) + map(r.below, friend: false)
    }
    /// Pourcentage de joueurs par choix, trié du plus choisi au moins choisi (cinq premiers).
    func crowd(_ q: PQ) -> [(String, Int)] {
        (trends[q.rawValue] ?? [:]).sorted { $0.value > $1.value }.prefix(4).map { ($0.key, Int($0.value.rounded())) }
    }
}
