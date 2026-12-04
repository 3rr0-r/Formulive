import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

nonisolated struct HomeDriverSportingHistory: Sendable {
    private typealias Result = HomeDriverArchive.Participation.Result

    struct Score: Sendable {
        var ahead = 0
        var behind = 0
        var tied = 0

        mutating func compare(_ driver: Int, _ teammate: Int) {
            if driver < teammate { ahead += 1 }
            else if driver > teammate { behind += 1 }
            else { tied += 1 }
        }
    }

    struct Duel: Identifiable, Sendable {
        let id: String
        let name: String
        var qualifying = Score()
        var race = Score()
        var firstMeeting: String
    }

    struct Circuit: Sendable {
        let id: String
        let name: String
        var starts = 0
        var wins = 0
        var podiums = 0
        var points = 0.0
    }

    struct Summary: Sendable {
        let bestCircuit: Circuit?
        let retirements: Int
        let pointsFinishes: Int
        let averageGrid: String
        let averageFinish: String
        let placesGained: String
        let duels: [Duel]
    }

    private struct Race: Sendable {
        let event: HomeDriverArchive.GrandPrix
        let finish: Int?
        let grid: Int?
        let retired: Bool
        let racePoints: Double
        let weekendPoints: Double
    }

    private struct Comparison: Sendable {
        let year: Int
        let date: String
        let teammateID: String
        let name: String
        let qualifying: Bool
        let driver: Int?
        let teammate: Int?
    }

    private let races: [Race]
    private let comparisons: [Comparison]

    private static func raceRecords(_ entries: [HomeDriverArchive.Participation],
                                    events: [Int: HomeDriverArchive.GrandPrix]) -> [Race] {
        entries.compactMap { entry -> Race? in
            guard let event = events[entry.raceId] else { return nil }
            let rows = (entry.sessions[.race] ?? []).filter(isStart)
            guard !rows.isEmpty else { return nil }
            let finish = rows.compactMap(classifiedRank).min()
            let grid = entry.sessions[.grid]?.compactMap(\.positionNumber).filter { $0 > 0 }.min()
            let racePoints = rows.reduce(0) { $0 + ($1.points ?? 0) }
            let sprintPoints = (entry.sessions[.sprint] ?? []).reduce(0) { $0 + ($1.points ?? 0) }
            return Race(event: event, finish: finish, grid: grid,
                        retired: finish == nil && rows.contains { $0.reasonRetired != nil || $0.positionText == "DNF" },
                        racePoints: racePoints, weekendPoints: racePoints + sprintPoints)
        }
    }

    struct RankedDriver: Identifiable, Sendable {
        let id: String
        let name: String
        let rank: Int
        let display: String
    }

    @concurrent static func ranking(_ metric: HomeDriverMetric, archive: HomeDriverArchive,
                                    circuit: String?) async -> [RankedDriver] {
        let events = Dictionary(lastWins: archive.events.map { ($0.id, $0) })
        var candidates: [(driver: HomeDriverArchive.Driver, values: [Double], display: String)] = []
        for driver in archive.drivers where driver.totalRaceStarts > 0 {
            if Task.isCancelled { return [] }
            if metric.needsResults {
                guard let entries = try? await HomeDriverArchive.participations(for: driver) else { continue }
                let races = raceRecords(entries, events: events)
                if metric == .circuit {
                    let relevant = races.filter { ($0.event.circuitId ?? $0.event.name) == circuit }
                    guard !relevant.isEmpty else { continue }
                    let wins = relevant.filter { $0.finish == 1 }.count
                    let podiums = relevant.filter { ($0.finish ?? Int.max) <= 3 }.count
                    let points = relevant.reduce(0) { $0 + $1.weekendPoints }
                    let label = "\(wins) · \(podiums) · \(metric.formatted(points))"
                    candidates.append((driver, [Double(wins), Double(podiums), points], label))
                } else if let value = resultMetric(metric, races: races) {
                    candidates.append((driver, [value], metric.formatted(value)))
                }
            } else if let value = metric.value(driver) {
                candidates.append((driver, [value], metric.formatted(value)))
            }
        }
        if metric != .gains {
            let positive = candidates.filter { $0.values.contains(where: { $0 > 0 }) }
            if !positive.isEmpty { candidates = positive }
        }
        candidates.sort { lhs, rhs in
            if lhs.values != rhs.values {
                return metric.ascending ? lhs.values.lexicographicallyPrecedes(rhs.values)
                    : rhs.values.lexicographicallyPrecedes(lhs.values)
            }
            return (lhs.driver.name, lhs.driver.id) < (rhs.driver.name, rhs.driver.id)
        }
        var rank = 0
        return candidates.enumerated().map { index, row in
            if index == 0 || candidates[index - 1].values != row.values { rank = index + 1 }
            return RankedDriver(id: row.driver.id, name: row.driver.name, rank: rank, display: row.display)
        }
    }

    private static func resultMetric(_ metric: HomeDriverMetric, races: [Race]) -> Double? {
        guard !races.isEmpty else { return nil }
        switch metric {
        case .retirements: return Double(races.filter(\.retired).count)
        case .scoringFinishes: return Double(races.filter { $0.finish != nil && $0.racePoints > 0 }.count)
        case .averageGrid: return mean(races.compactMap(\.grid))
        case .averageFinish: return mean(races.compactMap(\.finish))
        case .finishRate: return Double(races.filter { $0.finish != nil }.count) / Double(races.count)
        case .scoringRate: return Double(races.filter { $0.finish != nil && $0.racePoints > 0 }.count) / Double(races.count)
        case .poleConversion: return Double(races.filter { $0.grid == 1 && $0.finish == 1 }.count)
        case .gains:
            let gains = races.compactMap { race -> Int? in
                guard let grid = race.grid, let finish = race.finish else { return nil }
                return grid - finish
            }
            return gains.isEmpty ? nil : Double(gains.reduce(0, +))
        default: return nil
        }
    }

    private static func mean(_ values: [Int]) -> Double? {
        values.isEmpty ? nil : Double(values.reduce(0, +)) / Double(values.count)
    }

    @concurrent static func resultsOnly(driver: HomeDriverArchive.Driver, archive: HomeDriverArchive) async -> Self {
        let entries = (try? await HomeDriverArchive.participations(for: driver)) ?? []
        let events = Dictionary(lastWins: archive.events.map { ($0.id, $0) })
        return Self(races: raceRecords(entries, events: events), comparisons: [])
    }

    @concurrent static func build(driver: HomeDriverArchive.Driver, archive: HomeDriverArchive,
                                  entries: [HomeDriverArchive.Participation]) async -> Self {
        let events = Dictionary(lastWins: archive.events.map { ($0.id, $0) })
        let own = Dictionary(lastWins: entries.map { ($0.raceId, $0) })
        let teamsByYear = Dictionary(lastWins: driver.seasons.map { ($0.year, Set($0.constructors)) })
        let races = raceRecords(entries, events: events)
        var comparisons: [Comparison] = []
        for teammate in archive.drivers where teammate.id != driver.id {
            if Task.isCancelled { break }
            let sharedYears = Set(teammate.seasons.compactMap { season -> Int? in
                guard let teams = teamsByYear[season.year], !teams.isDisjoint(with: season.constructors) else { return nil }
                return season.year
            })
            guard !sharedYears.isEmpty,
                  let entries = try? await HomeDriverArchive.participations(for: teammate) else { continue }
            for entry in entries {
                guard let event = events[entry.raceId], sharedYears.contains(event.year),
                      let driverEntry = own[entry.raceId] else { continue }
                for session in [HomeDriverArchive.Participation.Session.qualifying, .race] {
                    for left in driverEntry.sessions[session] ?? [] {
                        guard let team = left.constructorId,
                              let right = entry.sessions[session]?.first(where: { isTeammate(left, $0, team: team) })
                        else { continue }
                        comparisons.append(Comparison(year: event.year, date: event.date, teammateID: teammate.id,
                                                      name: teammate.name, qualifying: session == .qualifying,
                                                      driver: classifiedRank(left), teammate: classifiedRank(right)))
                        break
                    }
                }
            }
        }
        return Self(races: races, comparisons: comparisons)
    }

    static func isStart(_ row: HomeDriverArchive.Participation.Result) -> Bool {
        guard let code = row.positionText else { return (row.laps ?? 0) > 0 }
        return !["DNS", "DNQ", "DNPQ", "DNA", "WD", "EX", "EXC"].contains(code) || (row.laps ?? 0) > 0
    }

    private static func classifiedRank(_ row: Result) -> Int? {
        guard let text = row.positionText, let rank = Int(text), rank > 0 else { return nil }
        return row.positionNumber ?? rank
    }

    static func versusRank(_ entry: HomeDriverArchive.Participation?, session: HomeDriverArchive.Participation.Session) -> Int? {
        (entry?.sessions[session] ?? []).compactMap(classifiedRank).min()
    }

    private static func isTeammate(_ lhs: Result, _ rhs: Result, team: String) -> Bool {
        guard rhs.constructorId == team else { return false }
        if lhs.sharedCar == true, let number = lhs.driverNumber, number == rhs.driverNumber { return false }
        guard let lhsEntrants = lhs.entrantIds, !lhsEntrants.isEmpty,
              let rhsEntrants = rhs.entrantIds, !rhsEntrants.isEmpty else { return true }
        return !Set(lhsEntrants).isDisjoint(with: rhsEntrants)
    }

    private func circuitRecords(years: Set<Int>?) -> [String: Circuit] {
        var circuits: [String: Circuit] = [:]
        for race in races where years?.contains(race.event.year) ?? true {
            let circuit = race.event.circuitId
            let key = circuit ?? race.event.name
            let name = circuit?.replacingOccurrences(of: "-", with: " ").capitalized ?? race.event.name
            var record = circuits[key, default: Circuit(id: key, name: name)]
            record.starts += 1
            if race.finish == 1 { record.wins += 1 }
            if let finish = race.finish, finish <= 3 { record.podiums += 1 }
            record.points += race.weekendPoints
            circuits[key] = record
        }
        return circuits
    }

    func circuitRecord(_ id: String, years: Set<Int>?) -> Circuit? {
        circuitRecords(years: years)[id]
    }

    func bestCircuit(years: Set<Int>?) -> Circuit? {
        let best = circuitRecords(years: years).values.sorted {
            if $0.wins != $1.wins { return $0.wins > $1.wins }
            if $0.podiums != $1.podiums { return $0.podiums > $1.podiums }
            if $0.points != $1.points { return $0.points > $1.points }
            return $0.name < $1.name
        }.first
        return best.flatMap { $0.wins > 0 || $0.podiums > 0 || $0.points > 0 ? $0 : nil }
    }

    func summary(year: Int?) -> Summary {
        let selected = races.filter { year == nil || $0.event.year == year }
        var duels: [String: Duel] = [:]
        for comparison in comparisons where year == nil || comparison.year == year {
            let id = comparison.teammateID
            var duel = duels[id, default: Duel(id: id, name: comparison.name, firstMeeting: comparison.date)]
            duel.firstMeeting = min(duel.firstMeeting, comparison.date)
            if let own = comparison.driver, let other = comparison.teammate {
                if comparison.qualifying { duel.qualifying.compare(own, other) }
                else { duel.race.compare(own, other) }
            }
            duels[id] = duel
        }
        let gains = selected.compactMap { race -> Int? in
            guard let grid = race.grid, let finish = race.finish else { return nil }
            return grid - finish
        }
        return Summary(bestCircuit: bestCircuit(years: year.map { Set([$0]) }),
                       retirements: selected.filter(\.retired).count,
                       pointsFinishes: selected.filter { $0.finish != nil && $0.racePoints > 0 }.count,
                       averageGrid: Self.average(selected.compactMap(\.grid)),
                       averageFinish: Self.average(selected.compactMap(\.finish)),
                       placesGained: gains.isEmpty ? "—" : gains.reduce(0, +).formatted(.number.sign(strategy: .always())),
                       duels: duels.values.sorted {
                           ($0.firstMeeting, $0.name) < ($1.firstMeeting, $1.name)
                       })
    }

    func numeric(_ metric: HomeDriverMetric, year: Int?) -> Double? {
        numeric(metric, years: year.map { Set([$0]) })
    }

    func numeric(_ metric: HomeDriverMetric, years: Set<Int>?) -> Double? {
        let selected = years.map { years in races.filter { years.contains($0.event.year) } } ?? races
        return Self.resultMetric(metric, races: selected)
    }

    private static func average(_ values: [Int]) -> String {
        guard !values.isEmpty else { return "—" }
        return (Double(values.reduce(0, +)) / Double(values.count))
            .formatted(.number.precision(.fractionLength(0...1)))
    }
}

extension HomeDriverArchive.GrandPrix {
    nonisolated var flag: String? {
        let region: String?
        switch grandPrixId {
        case "70th-anniversary", "great-britain": region = "GB"
        case "abu-dhabi": region = "AE"
        case "argentina": region = "AR"
        case "australia": region = "AU"
        case "austria", "styria": region = "AT"
        case "azerbaijan": region = "AZ"
        case "bahrain": region = circuitId == "sepang" ? "MY" : "BH"
        case "sakhir": region = "BH"
        case "barcelona-catalunya", "spain": region = "ES"
        case "belgium": region = "BE"
        case "brazil", "sao-paulo": region = "BR"
        case "caesars-palace", "dallas", "detroit", "indianapolis", "las-vegas", "miami",
             "united-states", "united-states-west": region = "US"
        case "canada": region = "CA"
        case "china": region = "CN"
        case "eifel", "germany", "luxembourg": region = "DE"
        case "emilia-romagna", "italy", "pescara", "san-marino", "tuscany": region = "IT"
        case "europe":
            switch circuitId {
            case "baku": region = "AZ"
            case "brands-hatch", "donington": region = "GB"
            case "jerez", "valencia": region = "ES"
            case "nurburgring": region = "DE"
            default: region = nil
            }
        case "france": region = "FR"
        case "hungary": region = "HU"
        case "india": region = "IN"
        case "japan", "pacific": region = "JP"
        case "korea": region = "KR"
        case "malaysia": region = "MY"
        case "mexico": region = "MX"
        case "monaco": region = "MC"
        case "morocco": region = "MA"
        case "netherlands": region = "NL"
        case "portugal": region = "PT"
        case "qatar": region = "QA"
        case "russia": region = "RU"
        case "saudi-arabia": region = "SA"
        case "singapore": region = "SG"
        case "south-africa": region = "ZA"
        case "sweden": region = "SE"
        case "switzerland": region = circuitId == "dijon" ? "FR" : "CH"
        case "turkey": region = "TR"
        default: region = nil
        }
        guard let region else { return nil }
        return region.unicodeScalars.compactMap { UnicodeScalar($0.value + 127397) }.map { String($0) }.joined()
    }
}
