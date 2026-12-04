import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

// MARK: - Driver directory and F1DB resources

nonisolated struct HomeDriverArchive: Decodable, Sendable {
    struct Source: Decodable, Sendable {
        let name: String
        let version: String
        let url: URL
        let license: String
        let licenseURL: URL
        let throughDate: String
        let scoringURL: URL
        let scoringNotes: String
    }

    struct Driver: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let fullName: String
        let abbreviation: String?
        let permanentNumber: String?
        let nationality: String
        let countryCode: String
        let birthCountryCode: String?
        let birthCountryName: String?
        let dateOfBirth: String?
        let dateOfDeath: String?
        let placeOfBirth: String?
        let bestChampionshipPosition: Int?
        let bestStartingGridPosition: Int?
        let bestRaceResult: Int?
        let bestSprintRaceResult: Int?
        let totalChampionshipWins: Int
        let totalRaceEntries: Int
        let totalRaceStarts: Int
        let totalRaceWins: Int
        let totalPodiums: Int
        let totalPoints: Double
        let totalChampionshipPoints: Double
        let totalPolePositions: Int
        let totalFastestLaps: Int
        let totalRaceLaps: Int
        let totalSprintRaceStarts: Int
        let totalSprintRaceWins: Int
        let totalDriverOfTheDay: Int
        let totalGrandSlams: Int
        let modernPoints: Double
        let seasons: [Season]
        let eventResource: String
        let eventOffset: UInt64
        let eventLength: Int
    }

    struct Season: Decodable, Identifiable, Sendable {
        var id: Int { year }
        let year: Int
        let positionText: String?
        let championshipWon: Bool
        let championshipPoints: Double?
        let totalPoints: Double
        let modernPoints: Double
        let constructors: [String]
        let totalRaceStarts: Int
        let totalRaceWins: Int
        let totalPodiums: Int
        let totalPolePositions: Int
        let totalFastestLaps: Int
        let totalRaceLaps: Int
        let totalSprintRaceStarts: Int
        let totalSprintRaceWins: Int
        let totalDriverOfTheDay: Int
        let totalGrandSlams: Int
    }

    struct GrandPrix: Decodable, Sendable {
        let id: Int
        let year: Int
        let round: Int
        let name: String
        let date: String
        let grandPrixId: String?
        let circuitId: String?
    }

    struct Participation: Decodable, Identifiable, Sendable {
        enum Session: String, CaseIterable, Sendable {
            case race, sprint, grid, sprintGrid, qualifying, qualifying1, qualifying2, preQualifying
            case sprintQualifying, practice1, practice2, practice3, practice4, warmUp
            case fastestLap, pitStops, driverOfTheDay, standing

            var title: String {
                switch self {
                case .race: "Course"
                case .sprint: "Sprint"
                case .grid: "Grille"
                case .sprintGrid: "Grille du sprint"
                case .qualifying: "Qualifications"
                case .qualifying1: "Qualifications 1"
                case .qualifying2: "Qualifications 2"
                case .preQualifying: "Préqualifications"
                case .sprintQualifying: "Qualifications sprint"
                case .practice1: "Essais libres 1"
                case .practice2: "Essais libres 2"
                case .practice3: "Essais libres 3"
                case .practice4: "Essais libres 4"
                case .warmUp: "Warm-up"
                case .fastestLap: "Meilleur tour"
                case .pitStops: "Arrêts aux stands"
                case .driverOfTheDay: "Pilote du jour"
                case .standing: "Classement du championnat après le GP"
                }
            }
        }

        struct Result: Decodable, Sendable {
            let positionNumber: Int?
            let positionText: String?
            let driverNumber: String?
            let constructorId: String?
            let entrantIds: [String]?
            let reasonRetired: String?
            let laps: Int?
            let lap: Int?
            let stop: Int?
            let time: String?
            let timePenalty: String?
            let gap: String?
            let q1: String?
            let q2: String?
            let q3: String?
            let gridPositionText: String?
            let positionsGained: Int?
            let points: Double?
            let modernPoints: Double?
            let fastestLap: Bool?
            let polePosition: Bool?
            let driverOfTheDay: Bool?
            let grandSlam: Bool?
            let sharedCar: Bool?
        }

        var id: Int { raceId }
        let raceId: Int
        let sessions: [Session: [Result]]

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Key.self)
            raceId = try container.decode(Int.self, forKey: Key(stringValue: "raceId"))
            var result: [Session: [Result]] = [:]
            for session in Session.allCases {
                result[session] = try container.decodeIfPresent([Result].self, forKey: Key(stringValue: session.rawValue))
            }
            sessions = result
        }

        private struct Key: CodingKey {
            let stringValue: String
            var intValue: Int? { nil }
            init(stringValue: String) { self.stringValue = stringValue }
            init?(intValue: Int) { return nil }
        }
    }

    let schemaVersion: Int
    let source: Source
    let drivers: [Driver]
    let constructors: [String: String]
    let entrants: [String: String]
    let events: [GrandPrix]

    var grandsPrixPerYear: [Int: Int] {
        events.reduce(into: [:]) { $0[$1.year, default: 0] += 1 }
    }
    let latestRaceDriverIDs: [String]?

    @concurrent static func load() async throws -> Self {
        guard let url = Bundle.main.url(forResource: "F1Drivers", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let archive = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url, options: .mappedIfSafe))
        guard archive.schemaVersion == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return archive
    }

    @concurrent static func participations(for driver: Driver) async throws -> [Participation] {
        guard let url = Bundle.main.url(forResource: driver.eventResource, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try file.seek(toOffset: driver.eventOffset)
        guard let data = try file.read(upToCount: driver.eventLength), data.count == driver.eventLength else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try JSONDecoder().decode([Participation].self, from: data)
    }

    static func nameKey(_ name: String) -> String {
        name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
            .filter { $0.isLetter || $0.isNumber }
    }
}

nonisolated struct HomeDriverMedia: Decodable, Sendable {
    struct Portrait: Decodable, Sendable {
        let url: URL
        let transparent: Bool
        let credit: String
        let page: URL
        let depictsCar: Bool?
    }

    let portraits: [String: Portrait]
    let flags: [String: String]
    let teamLogos: [String: TeamLogo]?
    let engineLogos: [String: TeamLogo]?

    struct TeamLogo: Decodable, Sendable {
        let png: String
        let source: URL
        let accent: String?
        let needsGlow: Bool?

        var image: UIImage? {
            Data(base64Encoded: png).flatMap { UIImage(data: $0) }
        }

        var glow: Color? {
            needsGlow == true ? HomeLapTimesChart.teamColour(accent) : nil
        }
    }

    init(portraits: [String: Portrait] = [:], flags: [String: String] = [:]) {
        self.portraits = portraits
        self.flags = flags
        teamLogos = nil
        engineLogos = nil
    }

    @concurrent static func load() async -> Self {
        guard let url = Bundle.main.url(forResource: "F1DriverMedia", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let media = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return media
    }
}

nonisolated struct HomeTeamArchive: Decodable, Sendable {
    struct Source: Decodable, Sendable {
        let name: String
        let version: String
        let url: URL
        let license: String
        let licenseURL: URL
        let throughDate: String
    }

    struct Team: Decodable, Identifiable, Sendable {
        let id: String
        let name: String
        let fullName: String
        let country: String?
        let seasons: [Season]
        let identities: [Int: Identity]?
        let aliases: [String]?
        let logoIDs: [String]?

        var firstYear: Int { seasons.first?.year ?? 0 }
        var lastYear: Int { seasons.last?.year ?? 0 }
        var years: Set<Int> { Set(seasons.map(\.year)) }
        var period: String { firstYear == lastYear ? String(firstYear) : "\(firstYear)–\(lastYear)" }

        func season(_ year: Int) -> Season? { seasons.first { $0.year == year } }

        func identity(in year: Int?) -> Identity {
            identities?[year ?? lastYear] ?? Identity(id: id, name: name, fullName: fullName)
        }

        func engineLogoIDs(in year: Int?) -> [String] {
            year.flatMap { identities?[$0]?.logoIDs } ?? logoIDs ?? [id]
        }

        var brandingHistory: [BrandingEra] {
            guard let identities, Set(identities.values).count > 1 else { return [] }
            var eras: [BrandingEra] = []
            for season in seasons {
                let identity = identity(in: season.year)
                if let last = eras.last, last.identity == identity, last.end + 1 == season.year {
                    eras[eras.count - 1].end = season.year
                } else {
                    eras.append(BrandingEra(identity: identity, start: season.year, end: season.year))
                }
            }
            return eras
        }

        func matches(_ query: String) -> Bool {
            let compactQuery = query.filter { !$0.isWhitespace }
            func contains(_ name: String) -> Bool {
                name.localizedStandardContains(query) ||
                    name.filter { !$0.isWhitespace }.localizedStandardContains(compactQuery)
            }
            if ([name, fullName, country ?? ""] + (aliases ?? [])).contains(where: contains) {
                return true
            }
            return identities?.values.contains {
                contains($0.name) || contains($0.fullName)
            } ?? false
        }

        func record(years: Set<Int>?) -> Record {
            let selected = years.map { years in seasons.filter { years.contains($0.year) } } ?? seasons
            return Record(seasons: selected)
        }
    }

    struct Identity: Codable, Hashable, Sendable {
        let id: String
        let name: String
        let fullName: String
        var logoIDs: [String]? = nil
    }

    struct BrandingEra: Identifiable {
        var id: Int { start }
        let identity: Identity
        let start: Int
        var end: Int

        var period: String { start == end ? String(start) : "\(start)–\(end)" }
    }

    struct Season: Decodable, Identifiable, Sendable {
        var id: Int { year }
        let year: Int
        let rank: Int?
        let championshipPoints: Double?
        let champion: Bool
        let races: [Race]
    }

    struct Race: Decodable, Identifiable, Sendable {
        let id: Int
        let starts: Int
        let wins: Int
        let podiums: Int
        let poles: Int
        let fastestLaps: Int
        let retirements: Int
        let laps: Int
        let points: Double
        let modernPoints: Double
        let sprintWins: Int
        let rank: Int?
        let championshipPoints: Double?
        let driverIDs: [String]
        let engines: [String]
        let clientIDs: [String]?
        let driverPositions: [String: String]?
    }

    struct Record {
        let seasons: [Season]
        let races: [Race]

        init(seasons: [Season]) {
            self.seasons = seasons
            races = seasons.flatMap(\.races)
        }

        var drivers: [String: Int] {
            races.reduce(into: [:]) { result, race in
                for id in race.driverIDs { result[id, default: 0] += 1 }
            }
        }

        var engines: [String] { Set(races.flatMap(\.engines)).sorted() }

        var clientStarts: [String: Int] {
            seasons.reduce(into: [:]) { starts, season in
                for race in season.races {
                    let clients = Set((race.clientIDs ?? []).map {
                        HomeTeamArchive.directoryID(for: $0, in: season.year)
                    })
                    for id in clients { starts[id, default: 0] += 1 }
                }
            }
        }
    }

    let schemaVersion: Int
    let source: Source
    let teams: [Team]
    let engineSuppliers: [Team]?

    var engineArchive: Self {
        Self(schemaVersion: schemaVersion, source: source, teams: engineSuppliers ?? [], engineSuppliers: nil)
    }

    var latestYear: Int { teams.map(\.lastYear).max() ?? 0 }

    // An archive ID can cover several unrelated stints, so map each season independently.
    static func directoryID(for id: String, in year: Int) -> String {
        switch id {
        case "toro-rosso", "alphatauri", "rb": "racing-bulls"
        case "bmw-sauber", "kick-sauber": "sauber"
        case "alfa-romeo" where (2019...2023).contains(year): "sauber"
        case "renault" where (2016...2020).contains(year): "alpine"
        case "racing-point": "aston-martin"
        case "aston-martin" where year < 2021: "aston-martin-original"
        case "lotus-racing": "caterham"
        case "virgin", "marussia": "manor"
        case "footwork": "arrows"
        default: id
        }
    }

    func team(for id: String) -> Team? {
        if let team = teams.first(where: { $0.id == id }) { return team }
        return teams.first { $0.identities?.values.contains { $0.id == id } == true }
    }

    private func groupedTeams() throws -> [Team] {
        let originals = Dictionary(lastWins: teams.map { ($0.id, $0) })
        var byTeam: [String: [Season]] = [:]
        var identities: [String: [Int: Identity]] = [:]
        for team in teams {
            let identity = Identity(id: team.id, name: team.name, fullName: team.fullName)
            for season in team.seasons {
                let id = Self.directoryID(for: team.id, in: season.year)
                guard identities[id]?[season.year] == nil else { throw CocoaError(.fileReadCorruptFile) }
                byTeam[id, default: []].append(season)
                identities[id, default: [:]][season.year] = identity
            }
        }
        return try byTeam.keys.sorted().map { id in
            let seasons = (byTeam[id] ?? []).sorted { $0.year < $1.year }
            guard let lastYear = seasons.last?.year, let names = identities[id],
                  let latest = names[lastYear], let original = originals[id] ?? originals[latest.id] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            let usesAliases = names.values.contains { $0.id != id }
            return Team(id: id, name: original.name, fullName: original.fullName, country: original.country,
                        seasons: seasons, identities: usesAliases ? names : nil, aliases: nil, logoIDs: nil)
        }
    }

    @concurrent static func load() async throws -> Self {
        guard let url = Bundle.main.url(forResource: "F1Teams", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let archive = try JSONDecoder().decode(Self.self, from: data)
        guard archive.schemaVersion == 1 else { throw CocoaError(.fileReadCorruptFile) }
        return Self(schemaVersion: archive.schemaVersion, source: archive.source,
                    teams: try archive.groupedTeams(), engineSuppliers: archive.engineSuppliers)
    }
}
