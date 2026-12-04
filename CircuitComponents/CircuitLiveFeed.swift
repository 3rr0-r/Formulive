// CircuitLiveFeed.swift — flux en direct `GET /v1/live/feed` (contrat : SERVER_MEMO_LIVE.md).
import Foundation

nonisolated let CIRCUIT_LIVE_POLL_SECONDS: Double = 1
/// Marge ajoutée au retard mesuré du flux : couvre un intervalle de sondage et un paquet de positions.
nonisolated let CIRCUIT_LIVE_BUFFER_SECONDS: Double = 2

/// Une réponse du flux. Chaque tableau absent signifie « rien de neuf » ; les lignes ont la forme de `/v1/<topic>`.
nonisolated struct CircuitLiveReply: Decodable, Sendable {
    let session_key: Int
    /// `waiting`, `live` ou `finished`.
    var status: String
    var cursor: Int
    var reset: Bool?
    var more: Bool?
    var data_time: String?
    var drivers: [CircuitReplayDriver]?
    var starting_grid: [CircuitStartingGridWire]?
    var location: [CircuitLocationWire]?
    var car_data: [CircuitTelemetryWire]?
    var position: [CircuitPositionWire]?
    var intervals: [CircuitIntervalWire]?
    var laps: [CircuitLapWire]?
    var mini_sectors: [CircuitMiniSectorWire]?
    var race_control: [CircuitRaceControlWire]?
    var session_progress: [CircuitSessionProgressWire]?
    var stints: [CircuitStintWire]?
    var tyres: [CircuitTyreWire]?
    var pit: [CircuitPitWire]?
    var pit_detail: [CircuitPitDetailWire]?
    var driver_status: [CircuitDriverRetirementWire]?
    var weather: [CircuitSessionWeatherWire]?

    /// Regroupe la page suivante. Les lignes se suivent dans l'ordre d'arrivée (la dernière valeur gagne) ;
    /// les tables complètes (`drivers`, `starting_grid`, `stints`) sont remplacées.
    mutating func append(_ next: CircuitLiveReply) {
        func join<T>(_ a: [T]?, _ b: [T]?) -> [T]? {
            guard let b else { return a }
            return a.map { $0 + b } ?? b
        }
        status = next.status; cursor = next.cursor; more = next.more
        reset = (reset == true || next.reset == true) ? true : nil
        data_time = next.data_time ?? data_time
        if next.drivers?.isEmpty == false { drivers = next.drivers }
        if next.starting_grid?.isEmpty == false { starting_grid = next.starting_grid }
        if next.stints != nil { stints = next.stints }
        location = join(location, next.location)
        car_data = join(car_data, next.car_data)
        position = join(position, next.position)
        intervals = join(intervals, next.intervals)
        laps = join(laps, next.laps)
        mini_sectors = join(mini_sectors, next.mini_sectors)
        race_control = join(race_control, next.race_control)
        session_progress = join(session_progress, next.session_progress)
        tyres = join(tyres, next.tyres)
        pit = join(pit, next.pit)
        pit_detail = join(pit_detail, next.pit_detail)
        driver_status = join(driver_status, next.driver_status)
        weather = join(weather, next.weather)
    }
}

/// Ce que l'interface observe du direct.
nonisolated struct CircuitLiveStatus: Equatable, Sendable {
    let session: Int
    var finished = false
    var delay: Double = 6
}

/// Estime le retard d'affichage : (heure de réception − heure de la donnée la plus récente) + marge.
/// L'écart d'horloge de l'appareil est absorbé par la mesure. Le retard varie par petits pas,
/// pour que l'heure affichée ne recule jamais.
nonisolated struct CircuitLiveClock: Sendable {
    private var lags: [Double] = []
    private var edge = -Double.infinity
    private(set) var delay: Double?

    mutating func observe(edge newEdge: Double, receivedAt: Double) {
        guard newEdge > edge else { return }
        edge = newEdge
        lags = Array((lags + [receivedAt - newEdge]).suffix(20))
        let target = (lags.max() ?? 0) + CIRCUIT_LIVE_BUFFER_SECONDS
        // Premier point, ou saut franc (retour d'arrière-plan, coupure) : on s'aligne d'un coup.
        guard let current = delay, abs(target - current) < 30 else { delay = target; return }
        delay = current + min(0.5, max(-0.25, target - current))
    }
}

/// Lignes cumulées, remplacées quand la même clé revient (correction du chronométrage).
nonisolated struct CircuitLiveTable<Row: Sendable>: Sendable {
    private var index: [String: Int] = [:]
    private(set) var rows: [Row] = []

    mutating func upsert(_ new: [Row], key: (Row) -> String) {
        for row in new {
            let id = key(row)
            if let position = index[id] { rows[position] = row }
            else { index[id] = rows.count; rows.append(row) }
        }
    }
}

/// Prochaine minute d'historique à charger : la plus récente qui manque avant le bloc continu du direct.
nonisolated enum CircuitLiveHistory {
    static func nextWindow(loaded: [DateInterval], floor: Date, edge: Date) -> DateInterval? {
        var covered = edge
        var previousEnd = floor
        for interval in loaded.sorted(by: { $0.start < $1.start }).reversed() {
            if interval.end >= covered.addingTimeInterval(-0.001) {
                covered = min(covered, interval.start)
            } else {
                previousEnd = max(floor, interval.end)
                break
            }
        }
        let start = max(previousEnd, covered.addingTimeInterval(-60))
        return covered.timeIntervalSince(start) > 0.001 ? DateInterval(start: start, end: covered) : nil
    }
}

nonisolated enum CircuitLiveError: Error {
    /// Le serveur ne sert pas cette séance en direct : l'app revient aux archives.
    case unavailable
    case http(Int)
}

nonisolated protocol CircuitLiveSource: Sendable {
    func reply(session: Int, after: Int) async throws -> CircuitLiveReply
}

/// Réponses brutes du serveur (ou de la simulation), pour l'enregistrement de l'app.
nonisolated protocol CircuitLiveUpstream: Sendable {
    func data(session: Int, after: Int) async throws -> Data
}

/// Requête directe, hors du cache et des relances de `CircuitLocalHTTP` : une donnée en direct ne se rejoue pas.
nonisolated struct CircuitLiveHTTPSource: CircuitLiveSource, CircuitLiveUpstream {
    let network: URLSession
    let baseURL: String

    func reply(session: Int, after: Int) async throws -> CircuitLiveReply {
        try JSONDecoder().decode(CircuitLiveReply.self, from: await data(session: session, after: after))
    }

    func data(session: Int, after: Int) async throws -> Data {
        let url = try CircuitLocalURL.make(base: baseURL, endpoint: "live/feed", filters: [
            URLQueryItem(name: "session_key", value: String(session)),
            URLQueryItem(name: "after", value: String(after))])
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        let (data, response) = try await network.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { throw CircuitLiveError.unavailable }
        guard http.statusCode == 200 else { throw CircuitLiveError.http(http.statusCode) }
        return data
    }
}

/// État du direct conservé entre deux relances de la tâche de lecture (arrière-plan, changement d'onglet).
/// Classe : les tableaux grossissent chaque seconde et ne doivent pas être recopiés par SwiftUI.
@MainActor
final class CircuitLiveFeed {
    let session: Int
    var cursor = 0
    var clock = CircuitLiveClock()
    /// Positions reçues avant la fin du premier calage.
    var pendingLocations: [CircuitLocationWire] = []
    var transform: CircuitCalibrationRecord.Transform?
    var nextTransform: CircuitCalibrationRecord.Transform?
    /// Change à chaque calage : une fenêtre d'historique demandée avec l'ancien est rejetée.
    var transformVersion = 0
    var dataEdge: Date?
    var coveredEdge: Date?

    var progress = CircuitLiveTable<CircuitSessionProgressWire>()
    var laps = CircuitLiveTable<CircuitLapWire>()
    var raceControl = CircuitLiveTable<CircuitRaceControlWire>()
    var tyres = CircuitLiveTable<CircuitTyreWire>()
    var pits = CircuitLiveTable<CircuitPitWire>()
    var pitDetails = CircuitLiveTable<CircuitPitDetailWire>()
    var driverStatus = CircuitLiveTable<CircuitDriverRetirementWire>()
    var weather = CircuitLiveTable<CircuitSessionWeatherWire>()

    init(session: Int) { self.session = session }

    func resetTables() {
        progress = .init(); laps = .init(); raceControl = .init(); tyres = .init(); pits = .init()
        pitDetails = .init(); driverStatus = .init(); weather = .init()
    }
}
