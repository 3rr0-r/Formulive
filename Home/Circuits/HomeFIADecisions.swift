import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

nonisolated enum HomeFIADecisions {
    enum Category: String, CaseIterable, Sendable {
        case rulings = "Décisions et infractions"
        case deletedLaps = "Tours supprimés"
        case procedures = "Procédures et parc fermé"
    }

    enum Outcome: String {
        case information = "Information"
        case summons = "Convocation"
        case infringement = "Infraction"
        case noPenalty = "Sans pénalité"
        case driverPenalty = "Pénalité pilote"
        case driverFine = "Amende pilote"
        case teamPenalty = "Pénalité écurie"

        var color: Color {
            switch self {
            case .information: .white
            case .summons: Color(red: 0.83, green: 0.66, blue: 0.12)
            case .infringement: Color(red: 0.87, green: 0.44, blue: 0.13)
            case .noPenalty: Color(red: 0.20, green: 0.68, blue: 0.32)
            case .driverPenalty: Color(red: 0.86, green: 0.24, blue: 0.28)
            case .driverFine, .teamPenalty: Color(red: 0.65, green: 0.34, blue: 0.85)
            }
        }
    }

    enum Session: String, CaseIterable, Sendable {
        case preEvent = "Avant GP"
        case practice1 = "EL1"
        case practice2 = "EL2"
        case practice3 = "EL3"
        case sprintQualifying = "Qualifs sprint"
        case sprint = "Sprint"
        case qualifying = "Qualifs"
        case race = "Course"
        case unspecified = "Sans session"

        static func resolve(_ value: String?, filename: String) -> Self {
            let label = HomeFIADecisions.words(value ?? "")
            let source = HomeFIADecisions.words(filename).replacingOccurrences(
                of: #"^\d+ (decision|infringement|summons) "#, with: "", options: .regularExpression
            )
            let sessionPrefix = #"^(free practice [123]|practice [123]|fp[123]|sprint|qualifying|race) "#
            let filenameSession = source.range(of: sessionPrefix, options: .regularExpression) == nil ? "" : source
            for candidate in [label, filenameSession] where !candidate.isEmpty {
                let words = " " + candidate + " "
                if words.contains(" practice 1 ") || words.contains(" fp1 ") { return .practice1 }
                if words.contains(" practice 2 ") || words.contains(" fp2 ") { return .practice2 }
                if words.contains(" practice 3 ") || words.contains(" fp3 ") { return .practice3 }
                if words.contains(" sprint qualifying ") || words.contains(" sprint shootout ")
                    || words.contains(" sprint qualification ") { return .sprintQualifying }
                if words.contains(" sprint ") { return .sprint }
                if words.contains(" qualifying ") || words.contains(" qualification ") { return .qualifying }
                if words.contains(" race "), candidate == label || !words.contains(" race director ") {
                    return .race
                }
            }
            return .unspecified
        }
    }

    struct Document: Decodable, Identifiable, Sendable {
        struct Publication: Decodable, Sendable {
            let documentNumber: Int?
        }

        struct Payload: Decodable, Sendable {
            struct Entry: Decodable, Sendable {
                let carNumber: Int?
                let driver: String?
                let competitor: String?
                let driverAndCompetitor: String?
                let turn: Int?
                let timeOfDay: String?
                let timeOfDayLabel: String?
                let lapValue: String?
                let lapNumber: Int?
                let lapTime: String?

                var summary: String {
                    let name = driver ?? driverAndCompetitor ?? competitor
                    return [carNumber.map { "#\($0)" }, name, turn.map { "Virage \($0)" },
                            timeOfDay ?? timeOfDayLabel, lapValue]
                        .compactMap { $0 }.joined(separator: " · ")
                }
            }

            let title: String?
            let session: String?
            let drivers: [ChampionshipDriver]?
            let carNumber: Int?
            let driver: String?
            let competitor: String?
            let team: String?
            let relatedCarNumbers: [Int]?
            let carNumbers: [Int]?
            let summonsDocumentNumbers: [Int]?
            let fact: String?
            let infringement: String?
            let decision: String?
            let reason: String?
            let incidentTime: String?
            let hearingTime: String?
            let text: String?
            let report: String?
            let notes: [String]?
            let thresholdHeatIndexC: Double?
            let centrelineKm: Double?
            let entries: [Entry]?
        }

        let sourcePdf: String
        let kind: String
        let publication: Publication?
        let data: Payload

        var id: String { sourcePdf }
        var number: Int? {
            publication?.documentNumber ?? Int(sourcePdf.prefix(while: { $0.isASCII && $0.isNumber }))
        }

        var session: Session {
            switch kind {
            case "pirelli_preview", "heat_hazard", "power_unit_information": return .preEvent
            default: return Session.resolve(data.session, filename: sourcePdf)
            }
        }

        var category: Category? {
            switch kind {
            case "decision", "infringement", "summons": return .rulings
            case "deleted_lap_times": return .deletedLaps
            case "sc2_sc1_times", "permission_to_start", "parc_ferme",
                 "pirelli_preview", "heat_hazard", "power_unit_information": return .procedures
            default: return nil
            }
        }

        private var subject: String {
            (sourcePdf as NSString).deletingPathExtension
                .replacingOccurrences(
                    of: #"(?i)^\d+[_ -]+(?:decision|infringement|summons)[_ -]+(?:car[_ -]+\d+[_ -]+)?"#,
                    with: "", options: .regularExpression
                )
                .replacingOccurrences(of: #"[_ -]+(?:copie|copy)[_ -]+\d+$"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: "_", with: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        }

        var title: String {
            if let title = data.title, !title.isEmpty { return restoringQualifyingPercentage(in: title) }
            switch kind {
            case "deleted_lap_times": return "Tours supprimés"
            case "sc2_sc1_times": return "Temps SC2–SC1"
            case "permission_to_start": return "Autorisation de prendre le départ"
            case "parc_ferme": return "Rapport de parc fermé"
            case "pirelli_preview": return "Notes pneumatiques Pirelli"
            case "heat_hazard": return "Déclaration de risque chaleur"
            case "power_unit_information": return "Informations sur les groupes propulseurs"
            default:
                return subject.isEmpty ? outcome.rawValue
                    : restoringQualifyingPercentage(in: subject.prefix(1).uppercased() + subject.dropFirst())
            }
        }

        private func restoringQualifyingPercentage(in title: String) -> String {
            title.replacingOccurrences(
                of: #"(?i)\b((?:within|of|the|over|exceeding)\s+107|107(?=\s+(?:rule|limit|threshold)\b))\b(?!\s*[%\d]|\.\d)"#,
                with: "$1%", options: .regularExpression
            )
        }

        var outcome: Outcome {
            if kind == "summons" { return .summons }
            if kind == "deleted_lap_times" { return .infringement }
            guard kind == "decision" || kind == "infringement" || kind == "sc2_sc1_times" else {
                return .information
            }

            let clauses = (data.decision ?? "").components(separatedBy: .newlines)
                .map(HomeFIADecisions.words)
            let noPenalty = #"^(?:the stewards (?:decide|determine) (?:that )?)?(?:no (?:further action|(?:(?:time|grid) )?penalt(?:y|ies)|breach|infringement)|take no further action)\b"#
            let positive = clauses.filter { $0.range(of: noPenalty, options: .regularExpression) == nil }
            let fine = #"\b(?:fine(?:d|s)?|financial penalty|monetary penalty)\b"#
            let driverName = HomeFIADecisions.words(data.driver ?? "")
            let driverRecipient = driverName.isEmpty
                ? #"\bdriver\b"#
                : #"\b(?:driver|"# + NSRegularExpression.escapedPattern(for: driverName) + #")\b"#
            let teamName = HomeFIADecisions.words(data.competitor ?? data.team ?? "")
            let teamRecipient = teamName.isEmpty
                ? #"\b(?:team|competitor|entrant)\b"#
                : #"\b(?:team|competitor|entrant|"# + NSRegularExpression.escapedPattern(for: teamName) + #")\b"#
            let recipientPattern = "(" + driverRecipient + ")|(?:" + teamRecipient + ")"
            let recipients = try? NSRegularExpression(pattern: recipientPattern)
            let directedFine = try? NSRegularExpression(
                pattern: #"^(?:(?:of )?(?:eur |usd |gbp )?\d+(?: \d+)*(?: euros?)? )?(?:imposed on|payable by|issued to|given to|on|to) (?:the )?(?:"#
                    + recipientPattern + ")"
            )
            let driverFineClauses = positive.filter { clause in
                guard let fineRange = clause.range(of: fine, options: .regularExpression) else { return false }
                let beforeFine = String(clause[..<fineRange.lowerBound])
                let afterFine = clause[fineRange.upperBound...].trimmingCharacters(in: .whitespaces)
                let recipient = directedFine?.firstMatch(in: afterFine, range: NSRange(afterFine.startIndex..., in: afterFine))
                    ?? recipients?.matches(in: beforeFine, range: NSRange(beforeFine.startIndex..., in: beforeFine)).last
                return recipient.map { $0.range(at: 1).location != NSNotFound } ?? false
            }
            let team = #"\b(?:fine(?:d|s)?|financial penalty|monetary penalty|(?:team|competitor|entrant) (?:is |will be )?(?:reprimand(?:ed)?|warn(?:ed)?|penali[sz]ed)|(?:reprimand|warning) (?:to|for) the (?:team|competitor|entrant)|(?:team|competitor|entrant) (?:warning|reprimand)|constructors? (?:championship )?points)\b"#
            let driver = #"\b(?:grid (?:positions?|places?|penalt(?:y|ies)|drop)|(?:second|seconds|time) penalt(?:y|ies)|penalty points?|drive through|stop and go|disqualif(?:ication|ied|y)|pit lane start|start .+ from (?:the )?pit lane|reprimand(?:ed)?|warn(?:ed|ing)?|suspended (?:race )?ban)\b"#
            if positive.contains(where: { $0.range(of: driver, options: .regularExpression) != nil
                && $0.range(of: team, options: .regularExpression) == nil }) { return .driverPenalty }
            if !driverFineClauses.isEmpty {
                return driverFineClauses.contains { $0.range(of: driver, options: .regularExpression) != nil }
                    ? .driverPenalty : .driverFine
            }
            if positive.contains(where: { $0.range(of: team, options: .regularExpression) != nil }) {
                return .teamPenalty
            }
            if clauses.count != positive.count { return .noPenalty }
            return kind == "decision" ? .information : .infringement
        }
    }

    struct CaseGroup: Identifiable {
        let document: Document
        let category: Category
        let summons: [Document]

        var id: String { document.id }
    }

    static func cases(_ documents: [Document]) -> [CaseGroup] {
        let summonsByNumber = Dictionary(grouping: documents.filter { $0.kind == "summons" }) { $0.number }
        var linkedIDs = Set<String>()
        let groups = documents.compactMap { document -> CaseGroup? in
            guard let category = document.category else { return nil }
            var seenNumbers = Set<Int>()
            let summons = (document.data.summonsDocumentNumbers ?? []).flatMap { number in
                guard category == .rulings, document.kind != "summons", seenNumbers.insert(number).inserted else { return [Document]() }
                return summonsByNumber[number] ?? []
            }
            linkedIDs.formUnion(summons.map(\.id))
            return CaseGroup(document: document, category: category, summons: summons)
        }
        return groups.filter { !linkedIDs.contains($0.id) }
    }

    struct Participants {
        private var namesByCar: [Int: Set<String>] = [:]
        private var teamsByCar: [Int: Set<String>] = [:]

        init(documents: [Document]) {
            for document in documents {
                let data = document.data
                if let car = data.carNumber {
                    if let driver = data.driver { namesByCar[car, default: []].insert(driver) }
                    if let team = data.competitor ?? data.team { teamsByCar[car, default: []].insert(team) }
                }
                for entry in data.entries ?? [] {
                    guard let car = entry.carNumber else { continue }
                    if let driver = entry.driver { namesByCar[car, default: []].insert(driver) }
                    if let team = entry.competitor { teamsByCar[car, default: []].insert(team) }
                }
            }
        }

        struct Line: Equatable {
            let driver: String
            let team: String
            let targeted: Bool
        }

        func lines(for document: Document) -> [Line] {
            let data = document.data
            var lines: [Line] = []
            var seenCars = Set<Int>()
            func add(_ car: Int?, driver: String?, team: String?, targeted: Bool) {
                if let car, !seenCars.insert(car).inserted { return }
                let names = car.flatMap { namesByCar[$0] }
                let knownName = names?.count == 1 ? names?.first : nil
                let teams = car.flatMap { teamsByCar[$0] }
                let knownTeam = teams?.count == 1 ? teams?.first : nil
                let person = [car.map { "#\($0)" }, driver ?? knownName]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
                let line = Line(driver: person, team: team ?? knownTeam ?? "", targeted: targeted)
                if (!line.driver.isEmpty || !line.team.isEmpty), !lines.contains(line) {
                    lines.append(line)
                }
            }
            add(data.carNumber, driver: data.driver, team: data.competitor ?? data.team, targeted: true)
            for entry in data.entries ?? [] {
                add(entry.carNumber, driver: entry.driver ?? entry.driverAndCompetitor,
                    team: entry.competitor, targeted: document.kind == "deleted_lap_times")
            }
            for car in (data.relatedCarNumbers ?? []) + (data.carNumbers ?? []) {
                add(car, driver: nil, team: nil, targeted: false)
            }
            return lines
        }
    }

    struct SeasonManifest: Decodable, Sendable { let circuits: [String] }

    private struct CircuitManifest: Decodable {
        struct Resource: Decodable { let name: String; var size: Int? }
        let resources: [Resource]
    }

    struct ChampionshipDriver: Decodable, Sendable {
        let position: Int
        let name: String
    }

    struct Result: Sendable {
        var documents: [Document] = []
        var championship: [ChampionshipDriver] = []
        var failures = 0
    }

    static func championshipPosition(for name: String?, in standings: [ChampionshipDriver]) -> Int? {
        guard let name else { return nil }
        let full = words(name)
        let parts = full.split(separator: " ")
        let abbreviated = parts.count > 1
            ? String(parts[0].prefix(1)) + " " + parts.dropFirst().joined(separator: " ") : full
        let matches = standings.filter { row in
            let listed = words(row.name)
            return listed == full || listed == abbreviated
        }
        if matches.count == 1 { return matches.first?.position }
        guard matches.isEmpty, let surname = parts.last else { return nil }
        let surnameMatches = standings.filter { words($0.name).split(separator: " ").last == surname }
        return surnameMatches.count == 1 ? surnameMatches.first?.position : nil
    }

    static func load(season: Int, serverURL: URL, title: String, folder: String?) async throws -> Result {
        let base = serverURL.appendingPathComponent("v1/fia/documents")
        let query = [URLQueryItem(name: "year", value: String(season))]
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase

        guard let manifest = try await request(base, query: query) else { return Result() }
        let folders = try decoder.decode(SeasonManifest.self, from: manifest).circuits
        guard let circuit = match(title: title, folder: folder, folders: folders) else { return Result() }
        let circuitQuery = query + [URLQueryItem(name: "circuit", value: circuit)]
        guard let listing = try await request(base, query: circuitQuery) else { return Result() }
        let resources = try decoder.decode(CircuitManifest.self, from: listing).resources
        let files = Set(resources.map { ($0.name as NSString).lastPathComponent }.filter { name in
            let label = words(name)
            return ["decision", "infringement", "summons", "parc ferme issues",
                    "pirelli preview", "heat hazard declaration", "power unit information",
                    "championship points", "championship classification"]
                .contains { label.contains($0) }
        }).sorted()

        var result = Result()
        var championshipDocumentNumber = -1
        for offset in stride(from: 0, to: files.count, by: 6) {
            try Task.checkCancellation()
            await withTaskGroup(of: Document?.self) { group in
                for file in files[offset..<min(offset + 6, files.count)] {
                    group.addTask {
                        let fileQuery = circuitQuery + [URLQueryItem(name: "file", value: file)]
                        guard let bytes = try? await request(base, query: fileQuery) else { return nil }
                        let decoder = JSONDecoder()
                        decoder.keyDecodingStrategy = .convertFromSnakeCase
                        return try? decoder.decode(Document.self, from: bytes)
                    }
                }
                for await document in group {
                    if let document {
                        if document.category != nil { result.documents.append(document) }
                        if document.kind.hasPrefix("championship"), let drivers = document.data.drivers,
                           !drivers.isEmpty, let number = document.number, number > championshipDocumentNumber {
                            result.championship = drivers
                            championshipDocumentNumber = number
                        }
                    } else {
                        result.failures += 1
                    }
                }
            }
        }
        try Task.checkCancellation()
        var seen = Set<String>()
        result.documents = result.documents.sorted {
            if ($0.number ?? 0) != ($1.number ?? 0) { return ($0.number ?? 0) > ($1.number ?? 0) }
            return $0.sourcePdf < $1.sourcePdf
        }.filter { seen.insert($0.id).inserted }
        return result
    }

    static func latestDriverStandings(season: Int, serverURL: URL, title: String) async throws -> [ChampionshipDriver] {
        let endpoint = serverURL.appendingPathComponent("v1/fia/documents")
        let query = [URLQueryItem(name: "year", value: String(season))]
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let bytes = try await request(endpoint, query: query) else { return [] }
        let folders = try decoder.decode(SeasonManifest.self, from: bytes).circuits
        guard let circuit = match(title: title, folder: nil, folders: folders) else { return [] }
        let circuitQuery = query + [URLQueryItem(name: "circuit", value: circuit)]
        guard let listing = try await request(endpoint, query: circuitQuery) else { return [] }
        let resources = try decoder.decode(CircuitManifest.self, from: listing).resources
        let files = Set(resources.map { ($0.name as NSString).lastPathComponent }).filter { name in
            let label = words(name)
            return label.contains("championship points") || label.contains("championship classification")
        }.sorted {
            let left = Int($0.prefix(while: \.isNumber)) ?? 0
            let right = Int($1.prefix(while: \.isNumber)) ?? 0
            return left == right ? $0 > $1 : left > right
        }
        for file in files {
            try Task.checkCancellation()
            let fileQuery = circuitQuery + [URLQueryItem(name: "file", value: file)]
            if let bytes = try? await request(endpoint, query: fileQuery),
               let document = try? decoder.decode(Document.self, from: bytes),
               let rows = document.data.drivers, !rows.isEmpty {
                return rows
            }
        }
        return []
    }

    private static func request(_ base: URL, query: [URLQueryItem]) async throws -> Data? {
        var parts = URLComponents(url: base, resolvingAgainstBaseURL: false)
        parts?.queryItems = query
        guard let url = parts?.url else { throw URLError(.badURL) }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { return nil }
        guard (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
        return data
    }

    private static func match(title: String, folder: String?, folders: [String]) -> String? {
        if let folder, folders.contains(folder) { return folder }
        let key = eventKey(title)
        guard !key.isEmpty else { return nil }
        let exact = folders.filter { eventKey($0) == key }
        if exact.count == 1 { return exact.first }
        let extended = folders.filter { eventKey($0).hasPrefix(key + " in ") }
        return exact.isEmpty && extended.count == 1 ? extended.first : nil
    }

    static func eventKey(_ value: String) -> String {
        words(value)
            .replacingOccurrences(of: #"^\d{4} | \d{4}$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "s o paulo", with: "sao paulo")
            .replacingOccurrences(of: "barcelona catalunya", with: "barcelona")
            .replacingOccurrences(of: "mexico city grand prix", with: "mexican grand prix")
    }

    private static func words(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .joined(separator: " ")
    }
}

/// Documents d'avant-séances pour l'aperçu du Grand Prix : pneus, énergie, risques, notes de course, horaires,
/// engagés, procédures, éléments moteur neufs. Évolutions des voitures et quotas moteur : vue technique.
nonisolated extension HomeFIADecisions {
    struct Preview: Sendable {
        struct Tyres: Decodable, Sendable {
            struct Compound: Decodable, Sendable { let compound: String }
            struct Slick: Decodable, Sendable {
                let minimumStartPsi: Double?
                var expectedRunningMinPsi: Double?
                var camberLimitDeg: Double?
            }
            struct Axle: Decodable, Sendable { let slick: Slick?; var intermediate: Slick?; var wet: Slick? }
            struct Pressures: Decodable, Sendable { let front: Axle?; let rear: Axle? }
            let compounds: [Compound]
            let pressures: Pressures?
            let mandatoryRaceCompounds: [String]?
            var q3Compounds: [String]?
            var notes: [String]?
        }
        struct Energy: Decodable, Sendable {
            struct Recharge: Decodable, Sendable {
                let qualifyingAndSprintQualifying: Double?
                let sprintRaceOvertakeInactive: Double?
                let sprintRaceOvertakeActive: Double?
                var freePractice: Double?
                var outLapsOutsideSprintAndRace: Double?
            }
            struct Sector: Decodable, Sendable {
                let sector: String?
                let startM: Double
                let endM: Double
                var qualifyingOnly: Bool?
                var maxReductionKw: Double?
            }
            struct Overtake: Decodable, Sendable {
                let detectionGapS: Double?
                let detectionLoop: String?
                let activationLoop: String?
                let detectionM: Double?
                let activationM: Double?
            }
            var maximumRechargeMjPerLap: Recharge?
            var centrelineKm: Double?
            var powerLimitedDistanceM: Double?
            var powerReductionRateKwPerS: Double?
            var alternativeCurveSectors: [Sector]?
            var higherReductionSectors: [Sector]?
            var reductionResetSectors: [Sector]?
            var overtake: Overtake?

            enum CodingKeys: String, CodingKey {
                case maximumRechargeMjPerLap, centrelineKm, powerLimitedDistanceM, powerReductionRateKwPerS
                case alternativeCurveSectors, higherReductionSectors, reductionResetSectors, overtake
            }
            // champ par champ : la FIA écrit parfois « TBC » à la place d'un nombre, le reste doit rester lisible
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                maximumRechargeMjPerLap = try? c.decode(Recharge.self, forKey: .maximumRechargeMjPerLap)
                centrelineKm = try? c.decode(Double.self, forKey: .centrelineKm)
                powerLimitedDistanceM = try? c.decode(Double.self, forKey: .powerLimitedDistanceM)
                powerReductionRateKwPerS = try? c.decode(Double.self, forKey: .powerReductionRateKwPerS)
                alternativeCurveSectors = try? c.decode([Sector].self, forKey: .alternativeCurveSectors)
                higherReductionSectors = try? c.decode([Sector].self, forKey: .higherReductionSectors)
                reductionResetSectors = try? c.decode([Sector].self, forKey: .reductionResetSectors)
                overtake = try? c.decode(Overtake.self, forKey: .overtake)
            }
        }
        /// Notes, horaires, engagés et autres documents : seuls les champs présents sont remplis.
        struct Paper: Decodable, Sendable {
            struct Section: Decodable, Sendable { let title: String?; let text: String? }
            struct Rule: Decodable, Sendable { let text: String? }
            struct Step: Decodable, Sendable { let time: String?; let text: String? }
            struct Day: Decodable, Sendable {
                struct Slot: Decodable, Sendable { let start: String?; let end: String?; let activity: String? }
                let day: String?
                let date: String?
                let entries: [Slot]?
            }
            struct Entrant: Decodable, Sendable { let carNumber: Int?; let driver: String?; let team: String? }
            var title: String?
            var text: String?
            var sections: [Section]?
            var steps: [Step]?
            var days: [Day]?
            var entries: [Entrant]?
            var pitLaneSpeedLimitKmh: Double?
            var sc2Sc1MaxTime: String?
            var trackLimits: Rule?
            var detectionLine: Rule?
            var driverAdjustableBodywork: Rule?
            var startingProcedure: Rule?
            var safetyCarProcedures: [Section]?
        }
        struct Named: Identifiable, Sendable { let id: String; let paper: Paper }
        struct Heat: Decodable, Sendable { let declared: Bool? }
        struct Element: Decodable, Hashable, Sendable {
            let carNumber: Int?
            let driver: String?
            let component: String?
            let newElementNumber: Int?
        }
        struct DriverElements: Identifiable, Sendable { let id: String; let parts: String }
        struct Elements: Decodable, Sendable { let entries: [Element]? }

        var tyres: Tyres?
        var energy: Energy?
        var heat: Heat?
        var rain: Heat?
        var notes: Paper?
        var safetyCarTimes: Paper?
        var timetable: Paper?
        var entryList: Paper?
        var procedures: [Named] = []
        var otherDocuments: [Named] = []
        var newElements: [Element] = []
        /// Au moins un document listé n'a pas pu être lu.
        var failed = false
        /// Une ligne par pilote, dans l'ordre d'apparition : « ICE #5 · TC #4 ».
        var elementsByDriver: [DriverElements] {
            var order: [String] = [], parts: [String: [String]] = [:]
            for element in newElements {
                let who = [element.carNumber.map { "#\($0)" }, element.driver].compactMap { $0 }.joined(separator: " ")
                guard !who.isEmpty, let component = element.component else { continue }
                if parts[who] == nil { order.append(who) }
                parts[who, default: []].append(element.newElementNumber.map { "\(component) #\($0)" } ?? component)
            }
            return order.map { DriverElements(id: $0, parts: parts[$0, default: []].joined(separator: " · ")) }
        }
        var isEmpty: Bool {
            tyres == nil && energy == nil && heat?.declared != true && rain?.declared != true && newElements.isEmpty
                && notes == nil && safetyCarTimes == nil && timetable == nil && entryList == nil
                && procedures.isEmpty && otherDocuments.isEmpty
        }
    }

    private struct Envelope<Payload: Decodable>: Decodable { let data: Payload }

    /// Le serveur republie chaque document sous de nouveaux numéros à chaque passage de son traitement. Les copies
    /// ont le même nom et la même taille au numéro près (il figure dans le contenu) : on garde la première.
    static func withoutRepublications(_ files: [(name: String, size: Int?)]) -> [String] {
        var seen = Set<String>()
        return files.sorted { (Int($0.name.prefix(while: \.isNumber)) ?? 0) < (Int($1.name.prefix(while: \.isNumber)) ?? 0) }
            .filter { file in
                guard let size = file.size else { return true }
                let digits = file.name.prefix(while: \.isNumber).count
                return seen.insert("\(file.name.dropFirst(digits))|\(size - digits)").inserted
            }
            .map(\.name)
    }

    /// Le plus récent des fichiers dont le nom, sans son numéro, correspond à `pattern`.
    static func latest(_ names: [String], matching pattern: String) -> String? {
        names.filter { words($0).replacingOccurrences(of: #"^\d+ "#, with: "", options: .regularExpression)
                .range(of: pattern, options: .regularExpression) != nil }
            .max { (Int($0.prefix(while: \.isNumber)) ?? 0, $0) < (Int($1.prefix(while: \.isNumber)) ?? 0, $1) }
    }

    /// Contenu `data` d'un document ; rien à lire sans fichier.
    private static func payload<Payload: Decodable & Sendable>(
        _ type: Payload.Type, _ base: URL, _ query: [URLQueryItem], _ file: String?
    ) async -> (value: Payload?, failed: Bool) {
        guard let file else { return (nil, false) }
        do {
            guard let bytes = try await request(base, query: query + [URLQueryItem(name: "file", value: file)]) else { return (nil, false) }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return (try decoder.decode(Envelope<Payload>.self, from: bytes).data, false)
        } catch {
            return (nil, true)
        }
    }

    /// Vide tant que la FIA n'a rien publié pour ce Grand Prix.
    static func preview(season: Int, serverURL: URL, title: String, folder: String?) async throws -> Preview {
        let base = serverURL.appendingPathComponent("v1/fia/documents")
        let query = [URLQueryItem(name: "year", value: String(season))]
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let manifest = try await request(base, query: query) else { return Preview() }
        let folders = try decoder.decode(SeasonManifest.self, from: manifest).circuits
        guard let circuit = match(title: title, folder: folder, folders: folders) else { return Preview() }
        let circuitQuery = query + [URLQueryItem(name: "circuit", value: circuit)]
        guard let listing = try await request(base, query: circuitQuery) else { return Preview() }
        let names = withoutRepublications(try decoder.decode(CircuitManifest.self, from: listing).resources
            .map { (($0.name as NSString).lastPathComponent, $0.size) })

        /// Documents contenant `label`, le plus récent (numéro le plus élevé) d'abord.
        func files(_ label: String) -> [String] {
            names.filter { words($0).contains(label) }
                .sorted { (Int($0.prefix(while: \.isNumber)) ?? 0, $0) > (Int($1.prefix(while: \.isNumber)) ?? 0, $1) }
        }

        // en parallèle : chaque fichier est un aller-retour vers le serveur
        async let tyres = payload(Preview.Tyres.self, base, circuitQuery, files("pirelli preview").first)
        async let energy = payload(Preview.Energy.self, base, circuitQuery, files("power unit information").first)
        async let heat = payload(Preview.Heat.self, base, circuitQuery, files("heat hazard").first)
        async let rain = payload(Preview.Heat.self, base, circuitQuery, files("rain hazard").first)
        // un fichier par rubrique, la dernière version ; préfixe ancré : une infraction cite souvent les notes dans son nom
        let paperFiles = [#"^race director.*(competition|event) notes"#, #"^race director.*sc2"#, #"timetable"#, #"^entry list"#,
                          #"^car display procedure"#, #"^pre race procedure"#,
                          #"competition visa"#, #"circuit map"#, #"^self scrutineering"#, #"^curfew"#]
            .map { latest(names, matching: $0) }
        let papers = await withTaskGroup(of: (Int, value: Preview.Paper?, failed: Bool).self) { group in
            for (index, file) in paperFiles.enumerated() {
                group.addTask {
                    let read = await payload(Preview.Paper.self, base, circuitQuery, file)
                    return (index, read.value, read.failed)
                }
            }
            var all: [(Int, value: Preview.Paper?, failed: Bool)] = []
            for await item in group { all.append(item) }
            return all.sorted { $0.0 < $1.0 }
        }
        // plusieurs annonces par week-end, parfois republiées : réunies sans doublons, dans l'ordre de publication
        let elementFiles = Array(files("new pu elements").reversed())
        let elements = await withTaskGroup(of: (Int, value: Preview.Elements?, failed: Bool).self) { group in
            for (index, file) in elementFiles.enumerated() {
                group.addTask {
                    let read = await payload(Preview.Elements.self, base, circuitQuery, file)
                    return (index, read.value, read.failed)
                }
            }
            var all: [(Int, value: Preview.Elements?, failed: Bool)] = []
            for await item in group { all.append(item) }
            return all.sorted { $0.0 < $1.0 }
        }
        let (tyreRead, energyRead, heatRead, rainRead) = await (tyres, energy, heat, rain)
        try Task.checkCancellation()
        var seen = Set<Preview.Element>()
        var result = Preview(tyres: tyreRead.value, energy: energyRead.value, heat: heatRead.value)
        result.newElements = elements.flatMap { $0.value?.entries ?? [] }.filter { seen.insert($0).inserted }
        result.rain = rainRead.value
        (result.notes, result.safetyCarTimes) = (papers[0].value, papers[1].value)
        (result.timetable, result.entryList) = (papers[2].value, papers[3].value)
        func named(_ range: Range<Int>) -> [Preview.Named] {
            range.compactMap { index in
                guard let file = paperFiles[index], let paper = papers[index].value else { return nil }
                return Preview.Named(id: file, paper: paper)
            }
        }
        result.procedures = named(4..<6)
        result.otherDocuments = named(6..<paperFiles.count)
        result.failed = tyreRead.failed || energyRead.failed || heatRead.failed || rainRead.failed
            || elements.contains { $0.failed } || papers.contains { $0.failed }
        return result
    }
}
