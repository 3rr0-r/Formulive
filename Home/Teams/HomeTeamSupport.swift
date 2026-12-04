import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

nonisolated enum HomeTeamMetric: String, CaseIterable, Codable, Identifiable, Sendable {
    case titles = "Titres mondiaux"
    case seasons = "Saisons disputées"
    case rank = "Classement"
    case grandsPrix = "Grands Prix"
    case starts = "Départs voitures"
    case wins = "Victoires"
    case podiums = "Podiums"
    case poles = "Poles"
    case fastestLaps = "Meilleurs tours"
    case points = "Points marqués"
    case championship = "Points au championnat"
    case modernPoints = "Points · barème 2026"
    case retirements = "Abandons"
    case sprintWins = "Victoires en sprint"
    case laps = "Tours parcourus"
    case winRate = "Taux de victoires"
    case poleRate = "Taux de poles"
    case finishRate = "Taux d’arrivées"
    case scoringRaces = "GP dans les points"
    case podiumRaces = "GP avec podium"
    case pointsPerRace = "Points par GP"
    case startsPerRace = "Départs par GP"
    case lapsPerStart = "Tours par départ"
    case driverCount = "Pilotes différents"
    case clientCount = "Écuries équipées · total"
    case bestSeasonPoints = "Record de points sur une saison"
    case bestSeasonWins = "Record de victoires sur une saison"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .titles, .wins, .winRate, .bestSeasonWins: "trophy"
        case .rank, .podiums, .podiumRaces: "medal"
        case .seasons: "calendar"
        case .poles, .fastestLaps, .poleRate: "stopwatch"
        case .points, .championship, .modernPoints, .pointsPerRace, .scoringRaces, .bestSeasonPoints: "chart.bar"
        case .retirements: "exclamationmark.circle"
        case .finishRate: "checkmark.circle"
        case .driverCount: "person.2"
        case .clientCount: "car.side"
        case .sprintWins: "bolt"
        default: "flag.checkered"
        }
    }

    var span: Int {
        [.points, .championship, .modernPoints, .laps, .pointsPerRace,
         .winRate, .poleRate, .finishRate, .bestSeasonPoints, .bestSeasonWins].contains(self) ? 3 : 2
    }
    var preferredValueIsLower: Bool { self == .rank || self == .retirements }
    var isRate: Bool { [.winRate, .poleRate, .finishRate].contains(self) }

    var explanation: String {
        switch self {
        case .titles: "Titres constructeurs recensés depuis la création du championnat en 1958. En vue annuelle, le total va jusqu’à la saison affichée."
        case .seasons: "Saisons avec au moins un départ. En vue annuelle, le total va jusqu’à la saison affichée."
        case .rank: "Place officielle au championnat constructeurs pour la saison affichée. En vue Total, le classement est celui de la saison actuelle."
        case .grandsPrix: "Grands Prix auxquels au moins une voiture du constructeur a pris le départ."
        case .starts: "Départs en Grand Prix, comptés par voiture. Une voiture partagée entre plusieurs pilotes compte une fois."
        case .wins: "Grands Prix remportés par au moins une voiture du constructeur."
        case .podiums: "Voitures classées dans les trois premières positions en Grand Prix."
        case .poles: "Positions de pole en Grand Prix, telles qu’elles figurent dans les résultats historiques."
        case .fastestLaps: "Grands Prix dans lesquels une voiture du constructeur a signé le meilleur tour."
        case .points: "Somme des points des voitures dans les résultats de course et de sprint."
        case .championship: "Points retenus au classement officiel des constructeurs, avec les règles et sanctions de chaque époque. Lorsqu’un constructeur apparaît plusieurs fois avec différents moteurs, sa meilleure ligne de classement est utilisée."
        case .modernPoints: "Points des voitures en Grand Prix et en sprint recalculés au barème FIA 2026."
        case .retirements: "Voitures ayant pris le départ et abandonné sans être classées."
        case .sprintWins: "Courses sprint remportées, selon les résultats archivés."
        case .laps: "Tours de course parcourus, comptés par voiture."
        case .winRate: "Part des Grands Prix disputés qui ont été remportés."
        case .poleRate: "Part des Grands Prix disputés avec une pole recensée."
        case .finishRate: "Part des départs voitures sans abandon recensé."
        case .scoringRaces: "Nombre de Grands Prix où les voitures ont marqué des points, sprint compris."
        case .podiumRaces: "Nombre de Grands Prix avec au moins une voiture sur le podium."
        case .pointsPerRace: "Points de course et de sprint par Grand Prix disputé."
        case .startsPerRace: "Nombre moyen de voitures au départ par Grand Prix disputé."
        case .lapsPerStart: "Nombre moyen de tours de course par départ voiture."
        case .driverCount: "Nombre de pilotes distincts ayant pris le départ."
        case .clientCount: "Nombre d’écuries distinctes ayant pris le départ avec ce moteur. Les changements de nom regroupés comptent une fois."
        case .bestSeasonPoints: "Plus grand total de points de course et de sprint obtenu sur une saison."
        case .bestSeasonWins: "Plus grand nombre de Grands Prix remportés sur une saison."
        }
    }

    func value(_ record: HomeTeamArchive.Record) -> Double? {
        guard !record.seasons.isEmpty else { return nil }
        switch self {
        case .titles: return Double(record.seasons.filter(\.champion).count)
        case .seasons: return Double(record.seasons.count)
        case .rank: return record.seasons.compactMap(\.rank).min().map(Double.init)
        case .championship:
            let values = record.seasons.compactMap(\.championshipPoints)
            return values.isEmpty ? nil : values.reduce(0, +)
        case .driverCount: return Double(Set(record.races.flatMap(\.driverIDs)).count)
        case .clientCount: return Double(record.clientStarts.count)
        case .bestSeasonPoints: return record.seasons.map { $0.races.reduce(0) { $0 + $1.points } }.max()
        case .bestSeasonWins: return record.seasons.map { Double($0.races.reduce(0) { $0 + $1.wins }) }.max()
        case .winRate, .poleRate, .pointsPerRace, .startsPerRace:
            guard !record.races.isEmpty else { return nil }
            return record.races.compactMap(raceValue).reduce(0, +) / Double(record.races.count)
        case .finishRate, .lapsPerStart:
            let starts = record.races.reduce(0) { $0 + $1.starts }
            guard starts > 0 else { return nil }
            let total = record.races.reduce(0) { $0 + (self == .finishRate ? $1.starts - $1.retirements : $1.laps) }
            return Double(max(0, total)) / Double(starts)
        default:
            return record.races.compactMap(raceValue).reduce(0, +)
        }
    }

    func raceValue(_ race: HomeTeamArchive.Race) -> Double? {
        switch self {
        case .grandsPrix: return 1
        case .starts: return Double(race.starts)
        case .wins: return Double(race.wins)
        case .podiums: return Double(race.podiums)
        case .poles: return Double(race.poles)
        case .fastestLaps: return Double(race.fastestLaps)
        case .points: return race.points
        case .championship: return race.championshipPoints
        case .modernPoints: return race.modernPoints
        case .rank: return race.rank.map(Double.init)
        case .retirements: return Double(race.retirements)
        case .sprintWins: return Double(race.sprintWins)
        case .laps: return Double(race.laps)
        case .scoringRaces: return race.points > 0 ? 1 : 0
        case .podiumRaces: return race.podiums > 0 ? 1 : 0
        case .winRate: return Double(race.wins)
        case .poleRate: return Double(race.poles)
        case .pointsPerRace: return race.points
        case .startsPerRace: return Double(race.starts)
        case .lapsPerStart: return race.starts > 0 ? Double(race.laps) / Double(race.starts) : nil
        case .finishRate: return race.starts > 0 ? Double(max(0, race.starts - race.retirements)) / Double(race.starts) : nil
        case .driverCount, .clientCount, .bestSeasonPoints, .bestSeasonWins: return nil
        case .titles, .seasons: return nil
        }
    }

    func formatted(_ value: Double?) -> String {
        guard let value else { return "—" }
        if self == .rank { return "P\(Int(value))" }
        if isRate { return value.formatted(.percent.precision(.fractionLength(0...1))) }
        return value.formatted(.number.precision(.fractionLength(0...2)))
    }
}

func homeConstructorColour(_ team: String, media: HomeDriverMedia, isEngine: Bool = false) -> Color {
    let colourID = isEngine && team == "honda-rbpt" ? "honda" : team
    if isEngine, let accent = HomeLapTimesChart.teamColour(media.engineLogos?[colourID]?.accent) { return accent }
    if colourID == "red-bull" || (isEngine && ["rbpt", "red-bull-ford"].contains(colourID)),
       let blue = HomeLapTimesChart.teamColour("3671C6") { return blue }
    if let accent = HomeLapTimesChart.teamColour(media.teamLogos?[colourID]?.accent) { return accent }
    let hue = colourID.utf8.reduce(UInt32(0)) { ($0 &* 31) &+ UInt32($1) }
    return Color(hue: Double(hue % 360) / 360, saturation: 0.58, brightness: 0.92)
}

enum HomeCareerColour {
    static func gradient(_ palette: [Color], progress: Double) -> Color {
        let colours = palette.reduce(into: [Color]()) { result, colour in
            if result.last != colour { result.append(colour) }
        }
        guard colours.count > 1 else { return colours.first ?? .gray }
        let slot = min(1, max(0, progress)) * Double(colours.count)
        let index = Int(slot.rounded())
        if index > 0, index < colours.count, abs(slot - Double(index)) < 0.35 {
            let fraction = (slot - Double(index) + 0.35) / 0.70
            return colours[index - 1].mix(with: colours[index], by: ease(fraction))
        }
        return colours[min(colours.count - 1, Int(slot))]
    }

    static func transition(from: Color, to: Color, began: Date, at date: Date) -> Color {
        let progress = min(1, max(0, date.timeIntervalSince(began) / 0.35))
        return from.mix(with: to, by: ease(progress))
    }

    private static func ease(_ progress: Double) -> Double {
        progress * progress * (3 - 2 * progress)
    }
}

struct HomeTeamLogo: View {
    let id: String
    let media: HomeDriverMedia
    var fallbackSymbol = "car.side.fill"
    var isEngine = false

    var body: some View {
        if let asset = (isEngine ? media.engineLogos?[id] : nil) ?? media.teamLogos?[id], let logo = asset.image {
            Image(uiImage: logo).resizable().scaledToFit()
                .shadow(color: asset.glow?.opacity(0.60) ?? .clear, radius: 5)
                .accessibilityHidden(true)
        } else {
            Image(systemName: fallbackSymbol)
                .resizable().scaledToFit()
                .foregroundStyle(homeConstructorColour(id, media: media, isEngine: isEngine))
                .accessibilityHidden(true)
        }
    }
}
