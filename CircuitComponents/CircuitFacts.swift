// CircuitFacts.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

struct CircuitFactsCollection: Decodable {
    let season: Int?
    let circuits: [CircuitFactsRecord]
}

struct CircuitFactsRecord: Decodable {
    let event: String?
    let circuit: String
    let fullName: String?
    let circuitID: String?
    let jolpicaID: String?
    let city: String?
    let country: String?
    let firstGP: Int?
    let racesHeld: Int?
    let direction: String?
    let circuitType: String?
    let lengthKm: Double?
    let turns: Int?
    let raceLaps: Int?
    let raceDistanceKm: Double?
    let raceDate2026: String?
    let lapRecord: CircuitFactsLapRecord?
    let winners: [CircuitFactsHistoryEntry]?
    let poles: [CircuitFactsHistoryEntry]?
    let podiums: [CircuitFactsPodium]?
    let constructorVictories: [CircuitFactsConstructorVictory]?
    let driverWinTotals: [CircuitFactsWinTotal]?
    let constructorWinTotals: [CircuitFactsWinTotal]?
    let currentLayoutID: String?
    let latitude: Double?
    let longitude: Double?

    enum CodingKeys: String, CodingKey {
        case event, circuit, city, country, direction, turns, latitude, longitude
        case fullName = "circuit_full_name"
        case circuitID = "circuit_id"
        case jolpicaID = "jolpica_circuit_id"
        case firstGP = "first_gp"
        case racesHeld = "race_held"
        case circuitType = "circuit_type"
        case lengthKm = "length_km"
        case raceLaps = "race_laps"
        case raceDistanceKm = "race_distance_km"
        case raceDate2026 = "race_date_2026"
        case lapRecord = "lap_record"
        case winners = "race_winner"
        case poles = "pole_sitter"
        case podiums = "race_podium"
        case constructorVictories = "constructor_winner"
        case driverWinTotals = "driver_wins"
        case constructorWinTotals = "constructor_wins"
        case currentLayoutID = "current_circuit_layout_id"
    }
}

struct CircuitFactsLapRecord: Decodable {
    let pilot: String?
    let year: Int?
    let lapTime: Double?
    let constructor: String?

    enum CodingKeys: String, CodingKey {
        case pilot, year, constructor
        case lapTime = "lap_time"
    }
}

enum CircuitFactsIdentity {
    static func raceKey(year: Int, round: Int?, date: String?, event: String?) -> String {
        if let round { return "\(year)|round:\(round)" }
        if let date { return "\(year)|date:\(date)" }
        return "\(year)|event:\(event ?? "")"
    }
}

struct CircuitFactsHistoryEntry: Decodable, Identifiable {
    let year: Int
    let round: Int?
    let date: String?
    let event: String?
    let pilotName: String?
    let constructor: String?
    let lapTime: Double?
    let qualifyingTime: Double?
    let qualifyingTimeType: String?
    let poleBasis: String?
    let sharedWin: Bool?
    let layoutID: String?
    let circuitLengthKm: Double?
    let isCurrentLayout: Bool?

    enum CodingKeys: String, CodingKey {
        case year, round, date, event, constructor
        case pilotName = "pilot_name"
        case lapTime = "lap_time"
        case qualifyingTime = "qualifying_time"
        case qualifyingTimeType = "qualifying_time_type"
        case poleBasis = "pole_basis"
        case sharedWin = "shared_win"
        case layoutID = "circuit_layout_id"
        case circuitLengthKm = "circuit_length_km"
        case isCurrentLayout = "is_current_layout"
    }

    var raceKey: String {
        CircuitFactsIdentity.raceKey(year: year, round: round, date: date, event: event)
    }
    var id: String { "\(raceKey)|\(pilotName ?? "")|\(constructor ?? "")" }
    var timeDescription: String? {
        if let lapTime { return CircuitFactsFormat.lapTime(lapTime) }
        if let qualifyingTime {
            let prefix = qualifyingTimeType == "aggregate_two_laps"
                ? "Two-lap aggregate: " : "Qualifying: "
            return prefix + CircuitFactsFormat.lapTime(qualifyingTime)
        }
        return nil
    }
}

struct CircuitFactsPodium: Decodable, Identifiable {
    let year: Int
    let round: Int?
    let date: String?
    let event: String?
    let results: [CircuitFactsPodiumDriver]
    var id: String {
        CircuitFactsIdentity.raceKey(year: year, round: round, date: date, event: event)
    }
}

struct CircuitFactsPodiumDriver: Decodable, Identifiable {
    let position: Int
    let pilotName: String?
    let constructor: String?
    let sharedResult: Bool?
    enum CodingKeys: String, CodingKey {
        case position, constructor
        case pilotName = "pilot_name"
        case sharedResult = "shared_result"
    }
    var id: String { "\(position)|\(pilotName ?? "")|\(constructor ?? "")" }
}

struct CircuitFactsConstructorVictory: Decodable, Identifiable {
    let year: Int
    let round: Int?
    let date: String?
    let event: String?
    let constructor: String
    let pilotNames: [String]?
    let wins: Int?
    enum CodingKeys: String, CodingKey {
        case year, round, date, event, constructor, wins
        case pilotNames = "pilot_names"
    }
    var raceKey: String {
        CircuitFactsIdentity.raceKey(year: year, round: round, date: date, event: event)
    }
    var id: String { raceKey + "|" + constructor }
}

struct CircuitFactsWinTotal: Decodable {
    let pilotName: String?
    let constructor: String?
    let wins: Int
    enum CodingKeys: String, CodingKey {
        case constructor, wins
        case pilotName = "pilot_name"
    }
}

enum CircuitFactsFormat {
    static func lapTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0,
              seconds < Double(Int.max / 1000) else { return "—" }
        let total = Int((seconds * 1000).rounded())
        return String(format: "%d:%02d.%03d", total / 60_000,
                      (total / 1000) % 60, total % 1000)
    }
    static func integer(_ value: Int?) -> String { value.map { String($0) } ?? "—" }
    static func direction(_ raw: String?) -> String {
        switch raw?.uppercased() {
        case "CLOCKWISE": return "Clockwise"
        case "ANTI_CLOCKWISE", "ANTICLOCKWISE", "COUNTERCLOCKWISE": return "Anticlockwise"
        default: return raw ?? "—"
        }
    }
    static func circuitType(_ raw: String?) -> String {
        switch raw?.uppercased() {
        case "RACE": return "Permanent"
        case "STREET": return "Street"
        case "HYBRID": return "Hybrid"
        default: return raw ?? "—"
        }
    }
    static func normalized(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive],
                      locale: Locale(identifier: "en_US_POSIX"))
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }
            .map(String.init).joined()
    }
    static func words(_ value: String) -> String {
        let folded = value.folding(options: [.diacriticInsensitive, .caseInsensitive],
                                   locale: Locale(identifier: "en_US_POSIX"))
        let components = folded.components(separatedBy: CharacterSet.alphanumerics.inverted)
        let words: [String] = components.filter { !$0.isEmpty }
        return " " + words.joined(separator: " ") + " "
    }
}

struct CircuitFactsRanking: Identifiable {
    let name: String
    let count: Int
    let rank: Int
    var id: String { name }
}

struct CircuitFactsSnapshot {
    let record: CircuitFactsRecord
    let upToYear: Int
    let winners: [CircuitFactsHistoryEntry]
    let poles: [CircuitFactsHistoryEntry]
    let podiums: [CircuitFactsPodium]
    let constructorVictories: [CircuitFactsConstructorVictory]
    let driverWins: [CircuitFactsRanking]
    let constructorWins: [CircuitFactsRanking]
    let driverPoles: [CircuitFactsRanking]
    let raceCount: Int?
    let lapRecord: CircuitFactsLapRecord?
    let currentLayoutID: String?
    let bestPoleOnCurrentLayout: CircuitFactsHistoryEntry?

    init(record: CircuitFactsRecord, upToYear: Int, sourceSeason: Int?) {
        self.record = record
        self.upToYear = upToYear
        let wins: [CircuitFactsHistoryEntry] = (record.winners ?? [])
            .filter { $0.year <= upToYear }.sorted(by: Self.newestFirst)
        let poles: [CircuitFactsHistoryEntry] = (record.poles ?? [])
            .filter { $0.year <= upToYear }.sorted(by: Self.newestFirst)
        winners = wins
        self.poles = poles
        podiums = (record.podiums ?? []).filter { $0.year <= upToYear }.sorted { a, b in
            if a.year != b.year { return a.year > b.year }
            return (a.round ?? 0) > (b.round ?? 0)
        }
        let constructors: [CircuitFactsConstructorVictory]
        if let explicit = record.constructorVictories {
            constructors = explicit.filter { $0.year <= upToYear }.sorted { a, b in
                if a.year != b.year { return a.year > b.year }
                return (a.round ?? 0) > (b.round ?? 0)
            }
        } else {
            constructors = Self.constructorHistory(from: wins)
        }
        constructorVictories = constructors

        let mayUseTotals = sourceSeason.map { upToYear >= $0 } ?? false
        if mayUseTotals, let totals = record.driverWinTotals, !totals.isEmpty {
            driverWins = Self.rankingFromTotals(totals, constructors: false)
        } else {
            driverWins = Self.ranking(wins, name: { $0.pilotName })
        }
        if mayUseTotals, let totals = record.constructorWinTotals, !totals.isEmpty {
            constructorWins = Self.rankingFromTotals(totals, constructors: true)
        } else {
            var raceSets: [String: Set<String>] = [:]
            for victory in constructors {
                raceSets[victory.constructor, default: Set<String>()].insert(victory.raceKey)
            }
            constructorWins = Self.rankingFromRaceSets(raceSets)
        }
        driverPoles = Self.ranking(poles, name: { $0.pilotName })
        if record.winners != nil {
            raceCount = Set(wins.map(\.raceKey)).count
        } else if mayUseTotals {
            raceCount = record.racesHeld
        } else { raceCount = nil }
        lapRecord = record.lapRecord.flatMap { lap in
            guard lap.year.map({ $0 <= upToYear }) ?? true else { return nil }
            return lap
        }

        let latestKnownLayout = wins.first?.layoutID ?? poles.first?.layoutID
        let layout: String?
        if sourceSeason.map({ upToYear >= $0 }) ?? true {
            layout = record.currentLayoutID ?? latestKnownLayout
        } else {
            layout = latestKnownLayout
        }
        currentLayoutID = layout
        var best: CircuitFactsHistoryEntry?
        if let layout {
            for pole in poles {
                guard pole.layoutID == layout, let time = pole.lapTime else { continue }
                if time < (best?.lapTime ?? .infinity) { best = pole }
            }
        }
        bestPoleOnCurrentLayout = best
    }

    var firstGP: Int? { record.firstGP ?? winners.map(\.year).min() }
    var historyRange: String {
        guard let first = winners.map(\.year).min(), let last = winners.map(\.year).max() else {
            return "History unavailable"
        }
        return first == last ? String(first) : "\(first) – \(last)"
    }
    func usesCurrentLayout(_ pole: CircuitFactsHistoryEntry) -> Bool {
        if let currentLayoutID, let layout = pole.layoutID { return layout == currentLayoutID }
        return pole.isCurrentLayout == true
    }
    func usesOlderLayout(_ pole: CircuitFactsHistoryEntry) -> Bool {
        if let currentLayoutID, let layout = pole.layoutID { return layout != currentLayoutID }
        return pole.isCurrentLayout == false
    }
    nonisolated static func newestFirst(_ a: CircuitFactsHistoryEntry, _ b: CircuitFactsHistoryEntry) -> Bool {
        if a.year != b.year { return a.year > b.year }
        if a.round != b.round { return (a.round ?? 0) > (b.round ?? 0) }
        if a.date != b.date { return (a.date ?? "") > (b.date ?? "") }
        return (a.pilotName ?? "") < (b.pilotName ?? "")
    }
    static func poleRanking(_ entries: [CircuitFactsHistoryEntry]) -> [CircuitFactsRanking] {
        ranking(entries, name: { $0.pilotName })
    }

    private static func constructorHistory(from wins: [CircuitFactsHistoryEntry]) -> [CircuitFactsConstructorVictory] {
        var pilotsByID: [String: [String]] = [:]
        for win in wins {
            guard let constructor = win.constructor else { continue }
            let id = win.raceKey + "|" + constructor
            if let pilot = win.pilotName, !pilotsByID[id, default: []].contains(pilot) {
                pilotsByID[id, default: []].append(pilot)
            }
        }
        var seen: Set<String> = []
        var result: [CircuitFactsConstructorVictory] = []
        for win in wins {
            guard let constructor = win.constructor else { continue }
            let id = win.raceKey + "|" + constructor
            guard seen.insert(id).inserted else { continue }
            result.append(CircuitFactsConstructorVictory(
                year: win.year, round: win.round, date: win.date, event: win.event,
                constructor: constructor, pilotNames: pilotsByID[id], wins: 1
            ))
        }
        return result
    }

    // Explicit arrays and separate sort steps avoid the type-checker timeout
    // caused by the earlier map(...).sorted(...) tuple expression.
    private static func ranking(_ entries: [CircuitFactsHistoryEntry],
                                name: (CircuitFactsHistoryEntry) -> String?) -> [CircuitFactsRanking] {
        var racesByName: [String: Set<String>] = [:]
        for entry in entries {
            guard let raw = name(entry) else { continue }
            let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            racesByName[key, default: Set<String>()].insert(entry.raceKey)
        }
        return rankingFromRaceSets(racesByName)
    }
    private static func rankingFromRaceSets(_ groups: [String: Set<String>]) -> [CircuitFactsRanking] {
        var counts: [String: Int] = [:]
        for (name, races) in groups { counts[name] = races.count }
        return rankedCounts(counts)
    }
    private static func rankingFromTotals(_ totals: [CircuitFactsWinTotal],
                                          constructors: Bool) -> [CircuitFactsRanking] {
        var counts: [String: Int] = [:]
        for total in totals {
            let raw: String? = constructors ? total.constructor : total.pilotName
            guard let name = raw, !name.isEmpty else { continue }
            counts[name] = total.wins
        }
        return rankedCounts(counts)
    }
    private static func rankedCounts(_ counts: [String: Int]) -> [CircuitFactsRanking] {
        var totals: [CircuitFactsRanking] = []
        for (name, count) in counts {
            totals.append(CircuitFactsRanking(name: name, count: count, rank: 0))
        }
        totals.sort { (a: CircuitFactsRanking, b: CircuitFactsRanking) -> Bool in
            if a.count == b.count { return a.name < b.name }
            return a.count > b.count
        }
        var result: [CircuitFactsRanking] = []
        var previousCount: Int?
        var rank = 0
        for (index, item) in totals.enumerated() {
            if previousCount != item.count { rank = index + 1; previousCount = item.count }
            result.append(CircuitFactsRanking(name: item.name, count: item.count, rank: rank))
        }
        return result
    }
}


enum CircuitFactsLoader {
    static func load() throws -> CircuitFactsCollection {
        guard let url = Bundle.main.url(forResource: "circuitinfos", withExtension: "json") else {
            throw NSError(domain: "CircuitFacts", code: 1, userInfo: [
                NSLocalizedDescriptionKey:
                    "circuitinfos.json was not found. Check its target membership and Copy Bundle Resources."
            ])
        }
        let collection = try CircuitPerformanceDiagnostics.decode(
            CircuitFactsCollection.self, from: Data(contentsOf: url)
        )
        guard !collection.circuits.isEmpty else {
            throw NSError(domain: "CircuitFacts", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "circuitinfos.json does not contain any circuits."
            ])
        }
        return collection
    }

    /// Circuit du GP en cours ou du plus récent : dernière course dont le week-end a commencé (J-3).
    static func latestRound(in circuits: [FIACircuit], now: Date = .now) -> FIACircuit? {
        guard let collection = try? load() else { return nil }
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        return circuits
            .filter { $0.metadata.year == collection.season }
            .compactMap { circuit -> (FIACircuit, Date)? in
                guard let raw = matching(circuit, in: collection)?.raceDate2026,
                      let date = parser.date(from: raw), date.addingTimeInterval(-3 * 86_400) <= now
                else { return nil }
                return (circuit, date)
            }
            .max { $0.1 < $1.1 }?.0
    }

    static func matching(_ circuit: FIACircuit,
                         in collection: CircuitFactsCollection) -> CircuitFactsRecord? {
        CircuitIdentityResolver.uniqueMatch(
            CircuitIdentityDescriptor(names: [circuit.metadata.circuit], events: [circuit.metadata.event],
                                      year: circuit.metadata.year),
            in: collection.circuits) { record in
                CircuitIdentityDescriptor(
                    names: [record.circuit, record.fullName, record.circuitID, record.jolpicaID, record.city].compactMap { $0 },
                    events: [record.event].compactMap { $0 }, year: collection.season)
            }
    }

}



enum CircuitFactsDetail: String {
    case driverWins, constructorWins, poles, lapRecord

    var title: String {
        switch self {
        case .driverWins: return "Driver wins"
        case .constructorWins: return "Constructor wins"
        case .poles: return "Pole positions"
        case .lapRecord: return "Pole position history"
        }
    }
}

struct CircuitFactsMetricTile: View {
    let icon: String
    let value: String
    let unit: String?
    let title: String
    @ScaledMetric(relativeTo: .title3) private var valueFontSize: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white.opacity(0.65))
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: CircuitL10n.text(value))
                    .font(.system(size: valueFontSize, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.40)
                    .allowsTightening(true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                if let unit {
                    Text(verbatim: CircuitL10n.text(unit))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            Text(verbatim: CircuitL10n.text(title))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .allowsTightening(true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 94, alignment: .topLeading)
        .modifier(CircuitFactsCellGlass(radius: 18))
        .accessibilityElement(children: .combine)
    }
}

struct CircuitFactsActionCard: View {
    let icon: String
    let title: String
    let primary: String
    let secondary: String?
    let badge: String?
    let expandable: Bool
    @ScaledMetric(relativeTo: .title3) private var primaryFontSize: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                Text(verbatim: CircuitL10n.text(title)).font(.system(size: 11, weight: .semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .allowsTightening(true)
                    .layoutPriority(1)
                Spacer(minLength: 8)
                if expandable {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(0.10), in: Circle())
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(.white.opacity(0.65))

            // Badge is on its own line: neither a long driver name nor the
            // record time competes for width or gets truncated.
            ForEach(primary.components(separatedBy: "\n"), id: \.self) { line in
                Text(verbatim: CircuitL10n.text(line))
                    .font(.system(size: primaryFontSize, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .allowsTightening(true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let badge {
                Text(verbatim: CircuitL10n.text(badge))
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            if let secondary {
                Text(verbatim: CircuitL10n.text(secondary))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CircuitFactsCellGlass(radius: 18))
        .contentShape(RoundedRectangle(cornerRadius: 18))
        .accessibilityElement(children: .combine)
    }
}

struct CircuitFactsInfographic: View {
    @Environment(\EnvironmentValues.circuitDuoFactsRouter) private var duoRouter: CircuitDuoFactsRouter?
    @AppStorage(AppPreferenceKey.distance) private var distanceUnit = AppDistanceUnit.kilometres
    let circuit: FIACircuit
    let facts: CircuitFactsSnapshot?
    let loadingError: String?
    @Binding var detent: PresentationDetent
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var metricColumns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 1 : 3
        return Array(repeating: GridItem(.flexible(), alignment: .top), count: count)
    }

    private var length: Double? {
        facts?.record.lengthKm ?? circuit.circuitData?.circuitCentrelineLengthKm
    }
    private var turns: Int? { facts?.record.turns ?? circuit.corners?.count }
    private var sectors: [String: Double] { circuit.circuitData?.sectorLengthsKm ?? [:] }

    var body: some View {
        CircuitFactsGlassGroup {
            VStack(alignment: .leading, spacing: 22) {
                LazyVGrid(columns: metricColumns,
                          alignment: .leading, spacing: 10) {
                    CircuitFactsMetricTile(icon: "ruler", value: distanceUnit.distanceText(length),
                                           unit: length == nil ? nil : distanceUnit.distanceSymbol, title: "Length")
                    CircuitFactsMetricTile(icon: "number.circle", value: CircuitFactsFormat.integer(turns),
                                           unit: nil, title: "Corners")
                    CircuitFactsMetricTile(icon: "repeat", value: CircuitFactsFormat.integer(facts?.record.raceLaps),
                                           unit: nil, title: "Laps")
                }

                if !sectors.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        sectionTitle("SECTORS")
                        HStack(alignment: .top, spacing: 8) {
                            sector("S1", value: sectors["1"], accent: .red)
                            sector("S2", value: sectors["2"], accent: .yellow)
                            sector("S3", value: sectors["3"], accent: .blue)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    sectionTitle("MORE INFOS")
                    LazyVGrid(columns: metricColumns,
                              alignment: .leading, spacing: 10) {
                        CircuitFactsMetricTile(icon: "calendar", value: CircuitFactsFormat.integer(facts?.firstGP),
                                               unit: nil, title: "First GP")
                        CircuitFactsMetricTile(
                            icon: facts?.record.direction?.uppercased() == "ANTI_CLOCKWISE" ? "arrow.counterclockwise" : "arrow.clockwise",
                            value: CircuitFactsFormat.direction(facts?.record.direction), unit: nil, title: "Direction")
                        CircuitFactsMetricTile(icon: "building.2", value: CircuitFactsFormat.circuitType(facts?.record.circuitType),
                                               unit: nil, title: "Circuit type")
                    }
                    if let facts {
                        // Informational only: no plus button or NavigationLink.
                        HStack(alignment: .top, spacing: 10) {
                            CircuitFactsActionCard(
                                icon: "flag.checkered", title: "Races held",
                                primary: CircuitFactsFormat.integer(facts.raceCount),
                                secondary: facts.historyRange, badge: nil, expandable: false
                            )
                            CircuitFactsActionCard(
                                icon: "ruler", title: "Race distance",
                                primary: distanceUnit.distanceText(facts.record.raceDistanceKm),
                                secondary: distanceUnit.distanceSymbol, badge: nil, expandable: false
                            )
                        }

                        leaderCard(.driverWins, facts: facts, ranking: facts.driverWins,
                                   icon: "medal", title: "Most driver wins", unit: "wins")
                        leaderCard(.constructorWins, facts: facts, ranking: facts.constructorWins,
                                   icon: "trophy", title: "Most constructor wins", unit: "wins")

                        detailCard(.lapRecord, facts: facts, icon: "timer", title: "Pole position lap record",
                                   primary: facts.bestPoleOnCurrentLayout?.pilotName ?? "—",
                                   secondary: facts.bestPoleOnCurrentLayout.map { "Current layout · \($0.year)" },
                                   badge: facts.bestPoleOnCurrentLayout?.lapTime.map { CircuitFactsFormat.lapTime($0) },
                                   available: !facts.poles.isEmpty)

                        leaderCard(.poles, facts: facts, ranking: facts.driverPoles,
                                   icon: "flag.checkered", title: "Most pole positions", unit: "poles")
                    } else {
                        Label(CircuitL10n.text(loadingError ?? "No match for this circuit in circuitinfos.json."),
                              systemImage: "info.circle")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.65))
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .modifier(CircuitFactsCellGlass(radius: 16))
                    }


                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(verbatim: CircuitL10n.text(text)).font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white.opacity(0.46))
    }

    private func sector(_ name: String, value: Double?, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Circle().fill(accent).frame(width: 7, height: 7)
                Text(verbatim: CircuitL10n.text(name)).font(.system(size: 11, weight: .bold))
            }
            Text(verbatim: distanceUnit.distanceLabel(value))
                .font(.system(size: 14, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .allowsTightening(true)
        }
        .foregroundStyle(.white.opacity(0.90))
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)
        .modifier(CircuitFactsCellGlass(radius: 16))
    }

    private func leaderCard(_ detail: CircuitFactsDetail, facts: CircuitFactsSnapshot,
                            ranking: [CircuitFactsRanking], icon: String,
                            title: String, unit: String) -> some View {
        let count: Int? = ranking.first?.count
        var leaders: [String] = []
        if let count {
            for entry in ranking where entry.count == count { leaders.append(entry.name) }
        }
        let primary = leaders.isEmpty ? "—" : leaders.joined(separator: "\n")
        let secondary = leaders.count > 1 ? "Tied · " + facts.historyRange : facts.historyRange
        let badge = count.map { "\($0) \(unit)" }
        return detailCard(detail, facts: facts, icon: icon, title: title,
                          primary: primary, secondary: secondary,
                          badge: badge, available: !ranking.isEmpty)
    }

    @ViewBuilder
    private func detailCard(_ detail: CircuitFactsDetail, facts: CircuitFactsSnapshot,
                            icon: String, title: String, primary: String,
                            secondary: String?, badge: String?, available: Bool) -> some View {
        if available {
            if let duoRouter {
                Button {
                    AppHaptics.shared.play(.tap)
                    withAnimation(.easeInOut(duration: 0.3)) {
                        duoRouter.page = CircuitDuoFactsPage(facts: facts, detail: detail)
                    }
                } label: {
                    CircuitFactsActionCard(icon: icon, title: title, primary: primary,
                                           secondary: secondary, badge: badge, expandable: true)
                }
                .buttonStyle(.plain)
                .accessibilityHint(CircuitL10n.text("Show details"))
            } else {
                NavigationLink {
                    CircuitFactsDetailView(facts: facts, detail: detail)
                        .onAppear { detent = .large }
                } label: {
                    CircuitFactsActionCard(icon: icon, title: title, primary: primary,
                                           secondary: secondary, badge: badge, expandable: true)
                }
                .buttonStyle(.plain)
                .accessibilityHint(CircuitL10n.text("Show details"))
            }
        } else {
            CircuitFactsActionCard(icon: icon, title: title, primary: primary,
                                   secondary: secondary, badge: badge, expandable: false)
        }
    }
}



// ============================================================
// MARK: - PODIUMS, CONSTRUCTOR WINS AND POLE TIMES
// ============================================================

struct CircuitFactsDetailView: View {
    @Environment(\EnvironmentValues.circuitDuoFactsRouter) private var duoRouter: CircuitDuoFactsRouter?
    @AppStorage(AppPreferenceKey.distance) private var distanceUnit = AppDistanceUnit.kilometres
    let facts: CircuitFactsSnapshot
    let detail: CircuitFactsDetail
    @State private var showsHistory = true
    @State private var onlyCurrentLayout = false

    private var isPoleScreen: Bool { detail == .poles || detail == .lapRecord }
    private var filteredPoles: [CircuitFactsHistoryEntry] {
        if onlyCurrentLayout { return facts.poles.filter { facts.usesCurrentLayout($0) } }
        return facts.poles
    }
    private var rankings: [CircuitFactsRanking] {
        switch detail {
        case .driverWins: return facts.driverWins
        case .constructorWins: return facts.constructorWins
        case .poles:
            if onlyCurrentLayout { return CircuitFactsSnapshot.poleRanking(filteredPoles) }
            return facts.driverPoles
        case .lapRecord: return []
        }
    }

    @ViewBuilder
    var body: some View {
        Group {
            if duoRouter != nil {
                // Page confinée au panneau : aucun titre ni toolbar du navigateur principal.
                detailContent
            } else {
                detailContent
                    .navigationTitle(CircuitL10n.text(detail.title))
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar(.visible, for: .navigationBar)
                    .toolbar {
                        if isPoleScreen {
                            ToolbarItem(placement: .topBarTrailing) { layoutMenu }
                        }
                    }
            }
        }
        .onAppear { showsHistory = detail != .constructorWins }
    }

    private var detailContent: some View {
        ScrollView {
            CircuitFactsGlassGroup {
                LazyVStack(alignment: .leading, spacing: 18) {
                    header
                    if duoRouter != nil, isPoleScreen {
                        HStack { Spacer(); layoutMenu }
                    }
                    if detail == .lapRecord { lapRecordSummary }
                    if isPoleScreen { poleLegend }
                    if detail != .lapRecord && !rankings.isEmpty {
                        Picker(CircuitL10n.text("Display"), selection: $showsHistory.appHapticSelection()) {
                            Text(verbatim: CircuitL10n.text("History")).tag(true)
                            Text(verbatim: CircuitL10n.text("Standings")).tag(false)
                        }
                        .pickerStyle(.segmented)
                    }
                    if detail != .lapRecord && !showsHistory && !rankings.isEmpty {
                        rankingsList
                    } else {
                        historyContent
                    }
                    footer
                }
                .padding(22)
            }
        }.appScrollHaptics(axis: .vertical)
        .scrollBounceBehavior(.basedOnSize)
        .background(Color.clear)
    }

    private var layoutMenu: some View {
        AppHapticMenu(items: [
            AppHapticMenuItem(id: "all", title: CircuitL10n.text("All layouts"), selected: !onlyCurrentLayout) {
                onlyCurrentLayout = false
            },
            AppHapticMenuItem(id: "current", title: CircuitL10n.text("Current layout only"),
                selected: onlyCurrentLayout, enabled: facts.currentLayoutID != nil) { onlyCurrentLayout = true }
        ],
            accessibilityTitle: CircuitL10n.text("Filter pole positions by layout")) {
            Label(CircuitL10n.text("Layouts"), systemImage: onlyCurrentLayout
                  ? "line.3.horizontal.decrease.circle.fill"
                  : "line.3.horizontal.decrease.circle")
                .labelStyle(.titleAndIcon)
        }
        .accessibilityLabel(CircuitL10n.text("Filter pole positions by layout"))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: facts.record.fullName ?? facts.record.circuit)
                .font(.system(size: 21, weight: .bold, design: .rounded))
                .lineLimit(2).minimumScaleFactor(0.65)
            Text(verbatim: CircuitL10n.format("World Championship · %@", facts.historyRange))
                .font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var poleLegend: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: CircuitL10n.text(onlyCurrentLayout ? "Current layout only" : "All layouts"))
                .font(.subheadline.weight(.semibold))
            Text(verbatim: CircuitL10n.text("* Time set on a previous layout. Use the Layouts button in the top-right corner to hide these entries."))
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: CircuitL10n.poles(filteredPoles.count))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var historyContent: some View {
        switch detail {
        case .driverWins:
            if facts.podiums.isEmpty {
                Text(verbatim: CircuitL10n.text("Podium data is unavailable. Add the updated circuitinfos.json to the project."))
                    .font(.subheadline).foregroundStyle(.secondary)
            } else { podiumList }
        case .constructorWins:
            constructorHistory
        case .poles, .lapRecord:
            poleHistory
        }
    }

    private var rankingsList: some View {
        LazyVStack(spacing: 10) {
            ForEach(rankings) { item in
                HStack(alignment: .center, spacing: 12) {
                    Text(verbatim: CircuitL10n.text(String(item.rank))).font(.subheadline.weight(.bold))
                        .foregroundStyle(.secondary).frame(width: 24, alignment: .leading)
                    Text(verbatim: item.name)
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.55).allowsTightening(true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(1)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(verbatim: CircuitL10n.text(String(item.count)))
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                        Text(verbatim: CircuitL10n.text(isPoleScreen ? "poles" : "wins"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(CircuitFactsCellGlass(radius: 14))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var podiumList: some View {
        LazyVStack(spacing: 14) {
            ForEach(facts.podiums) { race in
                VStack(alignment: .leading, spacing: 12) {
                    raceHeader(year: race.year, event: race.event, date: race.date)
                    ForEach(race.results) { driver in
                        podiumDriverRow(driver)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(CircuitFactsCellGlass(radius: 16))
            }
        }
    }

    private func podiumDriverRow(_ driver: CircuitFactsPodiumDriver) -> some View {
        let accent: Color
        switch driver.position {
        case 1: accent = .yellow
        case 2: accent = .white.opacity(0.75)
        default: accent = .orange
        }
        return HStack(alignment: .top, spacing: 12) {
            Text(verbatim: CircuitL10n.text(String(driver.position)))
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .foregroundStyle(accent)
                .frame(width: 30, height: 30)
                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: driver.pilotName ?? CircuitL10n.text("Driver unavailable"))
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.55).allowsTightening(true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: driver.constructor ?? CircuitL10n.text("Constructor unavailable"))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.6)
                if driver.sharedResult == true {
                    Text(verbatim: CircuitL10n.text("Shared result")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var constructorHistory: some View {
        LazyVStack(spacing: 14) {
            ForEach(facts.constructorVictories) { victory in
                VStack(alignment: .leading, spacing: 10) {
                    raceHeader(year: victory.year, event: victory.event, date: victory.date)
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(verbatim: victory.constructor)
                            .font(.system(size: 21, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.5).allowsTightening(true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .layoutPriority(1)
                        Text(verbatim: CircuitL10n.wins(victory.wins ?? 1))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    ForEach(victory.pilotNames ?? [], id: \.self) { name in
                        Text(verbatim: CircuitL10n.format("Driver: %@", name))
                            .font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.6)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(CircuitFactsCellGlass(radius: 16))
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var poleHistory: some View {
        LazyVStack(spacing: 12) {
            if filteredPoles.isEmpty {
                Text(verbatim: CircuitL10n.text("No pole positions available for this layout."))
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            ForEach(filteredPoles) { pole in
                poleRow(pole)
            }
        }
    }

    private func poleRow(_ pole: CircuitFactsHistoryEntry) -> some View {
        let oldLayout = facts.usesOlderLayout(pole)
        let marker = oldLayout ? " *" : ""
        return VStack(alignment: .leading, spacing: 10) {
            raceHeader(year: pole.year, event: pole.event, date: pole.date)
            Text(verbatim: pole.pilotName ?? CircuitL10n.text("Driver unavailable"))
                .font(.system(size: 18, weight: .semibold))
                .lineLimit(1).minimumScaleFactor(0.55).allowsTightening(true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: pole.constructor ?? CircuitL10n.text("Constructor unavailable"))
                .font(.subheadline).foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.6)
            if let time = pole.timeDescription {
                Text(verbatim: CircuitL10n.text(time + marker))
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.55)
            } else {
                Text(verbatim: CircuitL10n.text((pole.poleBasis == "sprint_race"
                      ? "Pole determined by the sprint" : "Pole time unavailable") + marker))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if oldLayout {
                Text(verbatim: CircuitL10n.text(pole.circuitLengthKm.map {
                    CircuitL10n.format("Previous layout · %@", distanceUnit.distanceLabel($0))
                } ?? "Previous layout"))
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CircuitFactsCellGlass(radius: 16))
        .accessibilityElement(children: .combine)
    }

    private func raceHeader(year: Int, event: String?, date: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: String(year))
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.7))
            if let event { Text(verbatim: event).font(.caption).foregroundStyle(.secondary) }
            if let date { Text(verbatim: CircuitL10n.text(date)).font(.caption2).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder
    private var lapRecordSummary: some View {
        if let pole = facts.bestPoleOnCurrentLayout, let time = pole.lapTime {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: CircuitL10n.text("Pole position lap record · current layout"))
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(verbatim: CircuitL10n.text(CircuitFactsFormat.lapTime(time)))
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
                Text(verbatim: pole.pilotName ?? "—").font(.headline)
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(verbatim: String(pole.year)).font(.subheadline).foregroundStyle(.secondary)
                Text(verbatim: CircuitL10n.text("Fastest pole time on the current layout. Poles on previous layouts remain listed below with an asterisk."))
                    .font(.footnote).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(CircuitFactsCellGlass(radius: 18))
        }
    }

    private var footer: some View {
        Text(verbatim: CircuitL10n.text(isPoleScreen
             ? "Missing times are left blank. Early 2005 qualifying used a two-lap aggregate; those values are identified separately."
             : "World Championship Grands Prix at this circuit. Sprint races are excluded. Constructors use their names at the time."))
            .font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}


// Two glass layers: the sheet surface and independent category cells.
// Xcode 26 SDK is required; earlier iOS versions retain a material fallback.
