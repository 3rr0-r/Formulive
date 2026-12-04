import SwiftUI
import Observation

/// Calendrier de la saison (courses uniquement) pour la carte d'accueil : prochain Grand Prix, dernier, direct.
/// Une seule requête serveur par saison, gardée en mémoire ; aucune donnée inventée en cas d'échec.
@MainActor @Observable
final class HomeSeasonSnapshot {
    /// Une séance du week-end (essais, qualifications, sprint, course).
    struct WeekendSession: Equatable, Codable {
        let name: String
        let start: Date
        /// shortcut: durées estimées par type de séance (le serveur ne donne pas d'heure de fin fiable) ; à remplacer par dateEnd si besoin.
        var end: Date { start.addingTimeInterval(name == "Race" ? 7200 : name == "Sprint" ? 2400 : 3600) }
    }
    struct Race: Identifiable, Equatable, Codable {
        let id: Int
        let location: String
        let country: String
        let countryCode: String
        let start: Date
        var sessions: [WeekendSession] = []
        /// Nom officiel et dossier FIA (`/v1/calendar`) ; absents des anciens caches et du repli `/v1/sessions`.
        var name: String?
        var event: String?
        /// Premier jour du week-end (première séance connue, sinon la course).
        var weekendStart: Date { sessions.first?.start ?? start }
        /// Cette semaine : de 6 jours avant la première séance jusqu'à la fin de la course.
        func isThisWeek(_ now: Date = Date()) -> Bool {
            now >= weekendStart.addingTimeInterval(-6 * 86_400) && now <= end
        }
        /// Séance en cours ou prochaine séance.
        func currentOrNextSession(_ now: Date = Date()) -> (session: WeekendSession, inProgress: Bool)? {
            guard let s = sessions.first(where: { $0.end > now }) else { return nil }
            return (s, s.start <= now)
        }
        /// shortcut: durée de course estimée à 2 h 30, pas d'heure de fin dans le modèle ; à remplacer par dateEnd si besoin de précision.
        var end: Date { start.addingTimeInterval(9000) }
    }
    enum Phase { case live(Race), next(Race), last(Race), empty }

    private struct Points: Decodable {
        let driverNumber: Int
        let positionCurrent: Int?
        let pointsCurrent: Double?
        enum CodingKeys: String, CodingKey {
            case driverNumber = "driver_number", positionCurrent = "position_current", pointsCurrent = "points_current"
        }
    }

    /// Habillage du pays du Grand Prix affiché (dernier pays connu tant que le calendrier n'est pas chargé).
    private(set) var theme = HomeCountryTheme.resolve(nil)
    /// Tracé réel du circuit affiché ; vide tant qu'il n'est pas disponible (un tracé générique le remplace alors).
    private(set) var track: [CGPoint] = []
    private var trackCache: [Int: [CGPoint]] = HomeDiskCache.read("home-tracks") ?? [:]
    /// Calendriers déjà vus, relus du disque : la carte s'affiche tout de suite, le réseau ne fait que rafraîchir.
    private var diskRaces: [Int: [Race]] = HomeDiskCache.read("home-races-v2") ?? [:]
    private(set) var drivers: [HomeStandingRow] = []
    private(set) var teams: [HomeStandingRow] = []
    private(set) var podium: [HomeStandingRow] = []
    private var podiumTitle = ""
    private var standingsCache: [Int: (drivers: [HomeStandingRow], teams: [HomeStandingRow], podium: [HomeStandingRow], title: String, date: Date)] = [:]
    private(set) var races: [Race] = []
    private(set) var isLoading = true
    private(set) var failed = false
    /// Classements encore attendus : la carte garde sa place avec un contenu factice.
    private(set) var standingsLoading = true
    private var cache: [Int: [Race]] = [:]

    func load(year: Int) async {
        if let cached = cache[year] {
            races = cached; isLoading = false; failed = false
            theme = HomeCountryTheme.resolve(heroRace?.countryCode)
            return
        }
        if let disk = diskRaces[year], !disk.isEmpty {
            cache[year] = disk; races = disk; isLoading = false; failed = false
            theme = HomeCountryTheme.resolve(heroRace?.countryCode)
            Task { await fetch(year: year) }
            return
        }
        await fetch(year: year)
    }

    private func fetch(year: Int) async {
        isLoading = races.isEmpty; failed = false
        do {
            // /v1/calendar lists the whole season, coming GPs included (no session key until LiveTiming publishes them).
            let calendar = (try? await LiveTimingAPI.fetch(CalendarRow.self, endpoint: .calendar, filters: ["year": String(year)])) ?? []
            if !calendar.isEmpty {
                var withoutRace: Set<String> = []
                let complete = calendar.enumerated().compactMap { index, row -> Race? in
                    guard let race = row.sessions.first(where: { $0.session_name == "Race" }),
                          let start = Self.date(race.date_start) else {
                        if let event = row.event { withoutRace.insert(event) }
                        return nil
                    }
                    return Race(id: race.session_key ?? -(index + 1), location: row.location ?? row.name,
                                country: row.country_name ?? "",
                                countryCode: row.country_code ?? Session.cioCodes[row.country_name ?? ""] ?? "",
                                start: start,
                                sessions: row.sessions.compactMap { slot in
                                    Self.date(slot.date_start).map { WeekendSession(name: slot.session_name, start: $0) }
                                }.sorted { $0.start < $1.start },
                                name: row.name, event: row.event)
                }
                let loaded = Self.keeping(complete, known: diskRaces[year] ?? [], withoutRace: withoutRace)
                if !loaded.isEmpty {
                    cache[year] = loaded; races = loaded; diskRaces[year] = loaded
                    HomeDiskCache.write(diskRaces, "home-races-v2")
                    theme = HomeCountryTheme.resolve(heroRace?.countryCode)
                    isLoading = false
                    return
                }
            }
            let sessions = try await LiveTimingAPI.fetch(Session.self, endpoint: .sessions, filters: ["year": String(year)])
                .filter { !$0.isCancelled }
            let byMeeting = Dictionary(grouping: sessions, by: \.meetingKey)
            let loaded = sessions.filter { $0.sessionName == "Race" }
                .map { race in
                    Race(id: race.sessionKey, location: race.location, country: race.countryName, countryCode: race.countryCode,
                         start: race.dateStart,
                         sessions: (byMeeting[race.meetingKey] ?? []).map { WeekendSession(name: $0.sessionName, start: $0.dateStart) }
                             .sorted { $0.start < $1.start })
                }
                .sorted { $0.start < $1.start }
            cache[year] = loaded; races = loaded; diskRaces[year] = loaded
            HomeDiskCache.write(diskRaces, "home-races-v2")
            theme = HomeCountryTheme.resolve(heroRace?.countryCode)
        } catch is CancellationError {
            return
        } catch {
            if races.isEmpty { failed = true }
        }
        isLoading = false
    }

    /// Un Grand Prix déjà connu n'est pas retiré parce que le serveur l'envoie sans sa course (réponse incomplète
    /// pendant le week-end) : la dernière version complète est gardée.
    static func keeping(_ loaded: [Race], known: [Race], withoutRace events: Set<String>) -> [Race] {
        let kept = known.filter { race in
            guard let event = race.event, events.contains(event) else { return false }
            return !loaded.contains { $0.event == event }
        }
        return (loaded + kept).sorted { $0.start < $1.start }
    }

    private struct CalendarRow: Decodable {
        struct Slot: Decodable { let session_key: Int?; let session_name: String; let date_start: String }
        let name: String
        let event: String?
        let location: String?
        let country_name: String?
        let country_code: String?
        let sessions: [Slot]
    }
    // shortcut: LiveTiming's coming rounds carry no UTC offset (e.g. 2026-11-19T16:30:00); read as UTC until the server adds one.
    private static func date(_ value: String) -> Date? { AppISO8601.parse(value, assumeUTC: true) }
    private struct TeamPoints: Decodable {
        let teamName: String
        let positionCurrent: Int?
        let pointsCurrent: Double?
        enum CodingKeys: String, CodingKey { case teamName = "team_name", positionCurrent = "position_current", pointsCurrent = "points_current" }
    }
    private struct ResultRow: Decodable {
        let position: Int?
        let driverNumber: Int
        let gap: String?
        enum CodingKeys: String, CodingKey { case position, driverNumber = "driver_number", gap = "gap_to_leader" }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            position = (try? c.decodeIfPresent(Int.self, forKey: .position)) ?? nil
            driverNumber = try c.decode(Int.self, forKey: .driverNumber)
            // l'écart est un nombre (secondes) ou un texte (« +1 LAP »)
            if let v = (try? c.decodeIfPresent(Double.self, forKey: .gap)) ?? nil { gap = String(format: "+%.3f s", v) }
            else { gap = (try? c.decodeIfPresent(String.self, forKey: .gap)) ?? nil }
        }
    }

    /// Après load(year:) : classements pilotes et constructeurs, podium de la dernière course. Requêtes séquentielles
    /// (le serveur répond 429 en rafale) ; échec silencieux : une page sans données n'est pas affichée.
    func loadStandings(year: Int) async {
        standingsLoading = true
        defer { if !Task.isCancelled { standingsLoading = false } }
        if let c = standingsCache[year], Date().timeIntervalSince(c.date) < 600 { // 10 min : un classement ne reste pas figé toute la session
             (drivers, teams, podium, podiumTitle) = (c.drivers, c.teams, c.podium, c.title); return }
        if standingsCache[year] == nil { (drivers, teams, podium) = ([], [], []) } // périmé : on garde l'ancien affichage pendant le rechargement
        guard let last = races.last(where: { $0.end < Date() }) else { return }
        let key = ["session_key": String(last.id)]
        do {
            let champD = try await retrying { try await LiveTimingAPI.fetch(Points.self, endpoint: .championshipDrivers, filters: key) }
            let people = try await retrying { try await LiveTimingAPI.fetch(Driver.self, endpoint: .drivers, filters: key) }
            let byNumber = Dictionary(people.map { ($0.driverNumber, $0) }, uniquingKeysWith: { a, _ in a })
            let teamColour = Dictionary(people.map { ($0.teamName, Self.colour($0.teamColour)) }, uniquingKeysWith: { a, _ in a })
            let dRows = champD.compactMap { p -> HomeStandingRow? in
                guard let pos = p.positionCurrent, let pts = p.pointsCurrent, let d = byNumber[p.driverNumber] else { return nil }
                return HomeStandingRow(id: "d\(p.driverNumber)", position: pos, title: d.fullName.capitalized, subtitle: d.teamName,
                                       colour: Self.colour(d.teamColour), valueText: Self.points(pts), points: pts)
            }.sorted { $0.position < $1.position }
            drivers = Self.withBars(dRows)
            if let champT = try? await retrying({ try await LiveTimingAPI.fetch(TeamPoints.self, endpoint: .championshipTeams, filters: key) }) {
                let tRows = champT.compactMap { t -> HomeStandingRow? in
                    guard let pos = t.positionCurrent, let pts = t.pointsCurrent else { return nil }
                    return HomeStandingRow(id: "t\(t.teamName)", position: pos, title: t.teamName, colour: teamColour[t.teamName] ?? .gray,
                                           valueText: Self.points(pts), points: pts)
                }.sorted { $0.position < $1.position }
                teams = Self.withBars(tRows)
            }
            if let result = try? await retrying({ try await LiveTimingAPI.fetch(ResultRow.self, endpoint: .sessionResult, filters: key) }) {
                podium = result.compactMap { r -> HomeStandingRow? in
                    guard let pos = r.position, pos <= 10, let d = byNumber[r.driverNumber] else { return nil }
                    return HomeStandingRow(id: "p\(r.driverNumber)", position: pos, title: d.fullName.capitalized, subtitle: d.teamName,
                                           colour: Self.colour(d.teamColour), valueText: pos == 1 ? "" : (r.gap ?? "—"), isWinner: pos == 1)
                }.sorted { $0.position < $1.position }
            }
            podiumTitle = last.location
            standingsCache[year] = (drivers, teams, podium, podiumTitle, Date())
        } catch { drivers = [] }
    }

    private static func points(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(0...1))) }
    private static func withBars(_ rows: [HomeStandingRow]) -> [HomeStandingRow] {
        let top = max(1, rows.first?.points ?? 1)
        return rows.map { var r = $0; r.fraction = r.points / top; return r }
    }

    /// Pages de la carte ; la page « écurie favorite » n'existe que si une écurie est choisie dans les réglages.
    func standingsPages(favouriteTeam: String) -> [HomeStandingsPage] {
        var pages: [HomeStandingsPage] = []
        if !drivers.isEmpty { pages.append(.init(id: "drivers", title: "Championnat pilotes", icon: "trophy.fill", rows: drivers)) }
        if !teams.isEmpty { pages.append(.init(id: "teams", title: "Championnat constructeurs", icon: "flag.2.crossed.fill", rows: teams)) }
        if !podium.isEmpty { pages.append(.init(id: "podium", title: podiumTitle, icon: "medal.fill", rows: podium)) }
        if !favouriteTeam.isEmpty, var team = teams.first(where: { HomeFavorites.sameTeam($0.title, favouriteTeam) }) {
            let gap = (teams.first?.points ?? 0) - team.points
            team = HomeStandingRow(id: team.id, position: team.position, title: team.title,
                                   colour: team.colour, valueText: team.valueText, points: team.points, isLeader: team.position == 1,
                                   gapToLeader: team.position == 1 ? nil : gap, fraction: team.fraction)
            let mine = drivers.filter { HomeFavorites.sameTeam($0.subtitle, favouriteTeam) }
            pages.append(.init(id: "favourite", title: favouriteTeam, icon: "star.fill", rows: [team] + mine))
        }
        return pages
    }
    private func retrying<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() }
        catch is CancellationError { throw CancellationError() }
        catch { try await Task.sleep(for: .seconds(1)); return try await work() }
    }
    private static func colour(_ hex: String) -> Color {
        guard hex.count == 6, let v = UInt32(hex, radix: 16) else { return .gray }
        return Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }

    /// Debug : index de course imposé à la carte principale (nil = course réelle).
    private(set) var previewIndex: Int?
    func setPreview(_ index: Int?) {
        previewIndex = index
        theme = HomeCountryTheme.resolve(heroRace?.countryCode)
    }

    /// Index affiché dans le calendrier (course imposée ou course réelle courante).
    var shownIndex: Int? {
        if let i = previewIndex, races.indices.contains(i) { return i }
        guard let r = heroRace else { return nil }
        return races.firstIndex(of: r)
    }

    /// Index du Grand Prix du moment (en cours, sinon prochain, sinon dernier), sans tenir compte de l'aperçu.
    var phaseIndex: Int? {
        switch phase() {
        case .live(let r), .next(let r), .last(let r): return races.firstIndex(of: r)
        case .empty: return nil
        }
    }

    var heroRace: Race? {
        if let i = previewIndex, races.indices.contains(i) { return races[i] }
        switch phase() {
        case .live(let r), .next(let r), .last(let r): return r
        case .empty: return nil
        }
    }

    /// Rotation de la carte principale : le Grand Prix suivant celui affiché ; après le dernier, retour au premier non terminé.
    /// nil : nulle part où aller.
    nonisolated static func rotationIndex(after current: Int, ends: [Date], now: Date) -> Int? {
        let next = current + 1 < ends.count ? current + 1 : ends.firstIndex { $0 >= now }
        return next == current ? nil : next
    }

    /// Tracé du circuit du Grand Prix affiché, tiré du catalogue FIA déjà utilisé par « Analyse des Grands Prix ».
    func loadTrack(year: Int, serverURL: URL) async {
        guard let race = heroRace else { track = []; return }
        // debug : tracé synthétique (le serveur d'archives n'est pas toujours joignable) pour voir l'animation du point
        if AppDebug.isOn(AppDebug.Key.fakeTrack) {
            let h = Double(abs(race.id.hashValue % 3)) + 2
            track = (0..<240).map { k in
                let t = Double(k) / 240 * 2 * .pi
                return CGPoint(x: 100 * cos(t) + 16 * cos((h - 1) * t), y: 70 * sin(t) + 10 * sin(h * t))
            }
            return
        }
        if let cached = trackCache[race.id] { track = cached; return }
        track = []
        guard let circuits = try? await FormuliveFIACatalog.load(season: year, serverURL: serverURL) else { return }
        let day: TimeInterval = 86_400
        let match = circuits.first { c in
            guard let a = c.startsAt else { return false }
            return race.start >= a.addingTimeInterval(-day) && race.start <= (c.endsAt ?? a).addingTimeInterval(1.5 * day)
        } ?? circuits.first { c in
            let hay = (c.title + " " + c.subtitle).folding(options: .diacriticInsensitive, locale: nil).lowercased()
            return hay.contains(race.location.folding(options: .diacriticInsensitive, locale: nil).lowercased())
        }
        guard let points = match?.points, points.count > 1 else { return }
        trackCache[race.id] = points
        // un chargement en retard ne remplace pas le tracé du Grand Prix affiché entre-temps
        if heroRace?.id == race.id { track = points }
        HomeDiskCache.write(trackCache, "home-tracks")
    }

    func phase(at now: Date = Date()) -> Phase {
        if let live = races.first(where: { $0.start <= now && now <= $0.end }) { return .live(live) }
        if let next = races.first(where: { $0.start > now }) { return .next(next) }
        if let last = races.last { return .last(last) }
        return .empty
    }
    var completedCount: Int { races.filter { $0.end < Date() }.count }
}

/// Petit cache JSON dans le dossier Caches (peut être purgé par iOS : on retombe alors sur le réseau).
enum HomeDiskCache {
    private static func url(_ name: String) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent(name + ".json")
    }
    static func read<T: Decodable>(_ name: String) -> T? {
        guard let url = url(name), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
    static func write<T: Encodable>(_ value: T, _ name: String) {
        guard let url = url(name), let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
