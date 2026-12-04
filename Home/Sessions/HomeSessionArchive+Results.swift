//
//  HomeSessionArchive+Results.swift
//  Résultats de séance, calendrier, traces et échantillons de télémétrie.
//

import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

nonisolated extension HomeSessionArchive {
    struct Results: Sendable {
        let rows: [Row]
        let validityChecked: Bool

        var replayRows: [Row] {
            rows.filter { $0.best?.dateStart != nil }
        }
    }

    struct Location: Decodable, Sendable {
        let date: String
        let x: Double
        let y: Double
    }

    struct Telemetry: Decodable, Sendable {
        let date: String
        let speed: Double?
        let throttle: Double?
        let brake: Double?
        let nGear: Int?
    }

    struct Segment: Decodable, Sendable {
        let driverNumber: Int
        let lapNumber: Int
        let date: String
        let kind: String
        let sectorNumber: Int?
        let segmentIndex: Int?
        let status: Int?
        let sectorDuration: Double?
        let colour: String?
    }

    struct Sample<Value: Sendable>: Sendable {
        let time: Double
        let value: Value
    }

    struct Trace: Identifiable, Sendable {
        let driver: Row
        let duration: Double
        let positions: [Sample<CGPoint>]
        let telemetry: [Sample<Telemetry>]

        var id: Int { driver.id }

        func telemetry(at time: Double) -> Telemetry? {
            guard !telemetry.isEmpty, time >= telemetry[0].time, time <= telemetry[telemetry.count - 1].time else { return nil }
            let sample = telemetry[HomeSessionArchive.sampleIndex(telemetry, at: time)]
            return time - sample.time <= 0.8 ? sample.value : nil
        }
    }

    static func catalogue(season: Int, serverURL: URL, title: String, venue: String) async throws
        -> [HomeFIADecisions.Session: Session] {
        let query = [URLQueryItem(name: "year", value: String(season))]
        async let meetings = fetch([Meeting].self, "meetings", serverURL, query)
        async let sessions = fetch([Session].self, "sessions", serverURL, query)
        let (events, archive) = try await (meetings, sessions)
        let name = HomeFIADecisions.eventKey(title)
        let exact = events.filter { HomeFIADecisions.eventKey($0.meetingName) == name }
        let place = HomeFIADecisions.eventKey(venue)
        let byVenue = events.filter { meeting in
            !place.isEmpty && [meeting.circuitShortName, meeting.location].compactMap { $0 }
                .contains { HomeFIADecisions.eventKey($0) == place }
        }
        let matches = exact.isEmpty ? byVenue : exact
        guard matches.count == 1, let event = matches.first else { return [:] }
        var result: [HomeFIADecisions.Session: Session] = [:]
        for session in archive.filter({ $0.meetingKey == event.meetingKey }).sorted(by: { $0.dateStart < $1.dateStart }) {
            if session.filter != .unspecified { result[session.filter] = session }
        }
        return result
    }

    @concurrent static func results(for session: Session, serverURL: URL,
                                    documents: [HomeFIADecisions.Document], phase: Int? = nil) async throws -> Results {
        let query = sessionQuery(session)
        async let lapRows = fetch([Lap].self, "laps", serverURL, query)
        async let driverRows = optional([Driver].self, "drivers", serverURL, query)
        async let positionRows = optional([Position].self, "position", serverURL, query)
        async let controlRows = optional([Control].self, "race_control", serverURL, query)
        async let tyreRows = optional([TyreChange].self, "tyres", serverURL, query)
        async let markerRows: [QualifyingMarker]? = phase != nil
            ? optional([QualifyingMarker].self, "weather", serverURL, query + [URLQueryItem(name: "kind", value: "marker")])
            : nil
        var (laps, drivers, positions, controls) = try await (lapRows, driverRows, positionRows, controlRows)
        if let phase, let window = qualifyingWindow(await markerRows ?? [], part: phase) {
            // Un tour appartient à la manche où il a été lancé : le meilleur temps d'un pilote n'est pas toujours en Q3.
            laps = laps.filter { lap in lap.dateStart.flatMap(date).map { window.contains($0) } ?? false }
        }
        let tyreChanges = Dictionary(grouping: await tyreRows ?? [], by: \.driverNumber)
        try Task.checkCancellation()

        let deletionNotices = (controls ?? []).filter {
            $0.message.localizedCaseInsensitiveContains("deleted") &&
                $0.message.localizedCaseInsensitiveContains("lap")
        }
        let controlDeletions = deletionNotices.compactMap { notice -> (Int, Double)? in
            let car = notice.driverNumber ?? Int(capture(#"(?i)\bcar\s+(\d+)\b"#, notice.message) ?? "")
            guard let car, let time = capture(#"\b(\d{1,2}:\d{2}\.\d{3})\b"#, notice.message),
                  let seconds = lapSeconds(time) else { return nil }
            return (car, seconds)
        }
        let fiaDeletions = documents.filter { $0.kind == "deleted_lap_times" && $0.session == session.filter }
            .flatMap { $0.data.entries ?? [] }

        let byDriver = Dictionary(grouping: laps, by: \.driverNumber)
        var latestPositions: [Int: Position] = [:]
        for position in positions ?? [] {
            if let previous = latestPositions[position.driverNumber], previous.date > position.date { continue }
            latestPositions[position.driverNumber] = position
        }
        let roster = Dictionary(grouping: drivers ?? [], by: \.driverNumber)
        let numbers = phase == nil ? Set(byDriver.keys).union(roster.keys).union(latestPositions.keys) : Set(byDriver.keys)
        var rows: [Row] = []
        for number in numbers {
            let driverLaps = byDriver[number] ?? []
            let timed = driverLaps.filter { lap in
                guard let duration = lap.lapDuration, duration.isFinite, duration > 0,
                      lap.isPitOutLap != true, lap.isDeleted != true else { return false }
                if controlDeletions.contains(where: { $0.0 == number && abs($0.1 - duration) < 0.001 }) {
                    return false
                }
                return !fiaDeletions.contains { entry in
                    guard entry.carNumber == number else { return false }
                    return entry.lapNumber == lap.lapNumber
                        || (entry.lapTime.flatMap(lapSeconds).map { abs($0 - duration) < 0.001 } ?? false)
                }
            }.sorted { ($0.lapDuration ?? .infinity, $0.lapNumber) < ($1.lapDuration ?? .infinity, $1.lapNumber) }
            let middle = timed.count / 2
            let medianLap: Double?
            if timed.isEmpty {
                medianLap = nil
            } else if timed.count.isMultiple(of: 2) {
                medianLap = ((timed[middle - 1].lapDuration ?? 0) + (timed[middle].lapDuration ?? 0)) / 2
            } else {
                medianLap = timed[middle].lapDuration
            }
            let driver = roster[number]?.first
            rows.append(Row(id: number, name: driver?.fullName ?? "Pilote #\(number)",
                            code: driver?.nameAcronym ?? "#\(number)", teamColour: driver?.teamColour,
                            position: phase == nil ? latestPositions[number]?.position : nil, best: timed.first,
                            completedLaps: driverLaps.map(\.lapNumber).max() ?? 0,
                            timedLaps: timed.count, medianLap: medianLap, teamName: driver?.teamName,
                            compound: compound(on: timed.first, changes: tyreChanges[number] ?? [])))
        }
        let hasPositions = !latestPositions.isEmpty
        rows.sort { lhs, rhs in
            if hasPositions {
                let left = lhs.position ?? Int.max
                let right = rhs.position ?? Int.max
                if left != right { return left < right }
            }
            let left = lhs.best?.lapDuration ?? .infinity
            let right = rhs.best?.lapDuration ?? .infinity
            return left == right ? lhs.id < rhs.id : left < right
        }
        return Results(rows: rows, validityChecked: controls != nil && controlDeletions.count == deletionNotices.count)
    }

    /// Gomme au départ du meilleur tour : dernier changement antérieur au tour, sinon le premier connu.
    static func compound(on lap: Lap?, changes: [TyreChange]) -> String? {
        let ordered = changes.sorted { $0.date < $1.date }
        guard let lapDate = lap?.dateStart.flatMap(date) else { return ordered.first?.compound }
        return (ordered.last { (date($0.date) ?? .distantFuture) <= lapDate } ?? ordered.first)?.compound
    }

    struct TyreChange: Decodable, Sendable {
        let driverNumber: Int
        let date: String
        let compound: String
        let stintNumber: Int?
        let tyreAgeAtStart: Int?
        let isNew: Bool?
    }

    struct TyreStint: Decodable, Sendable {
        let driverNumber: Int
        let stintNumber: Int
        let lapStart: Int?
        let lapEnd: Int?
        let compound: String
        let tyreAgeAtStart: Int?
    }

    struct PitEntry: Decodable, Sendable {
        let driverNumber: Int
        let date: String
        let lapNumber: Int?
    }

    @concurrent static func trace(for row: Row, session: Session, serverURL: URL) async throws -> Trace {
        guard let lap = row.best, let start = lap.dateStart.flatMap(date),
              let duration = lap.lapDuration, duration > 0, duration < 3600 - circuitComparisonLeadIn - 4 else {
            throw URLError(.cannotParseResponse)
        }
        let query = sessionQuery(session) + [
            URLQueryItem(name: "driver_number", value: String(row.id)),
            URLQueryItem(name: "date>", value: timestamp(start.addingTimeInterval(-circuitComparisonLeadIn - 2))),
            URLQueryItem(name: "date<" + timestamp(start.addingTimeInterval(duration + 2)), value: nil)
        ]
        async let location = fetch([Location].self, "location", serverURL, query)
        async let telemetry = optional([Telemetry].self, "car_data", serverURL, query)
        let (locations, channels) = try await (location, telemetry)
        let positions = samples(locations, start: start, date: \.date) {
            CGPoint(x: $0.x, y: $0.y)
        }
        let timedLap = positions.filter { $0.time >= -0.5 && $0.time <= duration + 0.5 }
        // Require a driven lap and continuous GPS across it. Pre-roll may be partial.
        guard timedLap.count >= 3, let first = timedLap.first, let last = timedLap.last,
              first.time <= 0.5, last.time >= duration - 0.5,
              zip(timedLap, timedLap.dropFirst()).allSatisfy({ $1.time - $0.time <= 2 }),
              timedLap.contains(where: { hypot($0.value.x - first.value.x, $0.value.y - first.value.y) > 100 }) else {
            throw URLError(.dataNotAllowed)
        }
        return Trace(driver: row, duration: duration, positions: positions,
                     telemetry: samples(channels ?? [], start: start, date: \.date) { $0 })
    }

    static func segments(for session: Session, serverURL: URL) async -> [Segment] {
        await optional([Segment].self, "mini_sectors", serverURL, sessionQuery(session)) ?? []
    }

    static func samples<Input, Value: Sendable>(
        _ rows: [Input], start: Date, date dateKey: KeyPath<Input, String>, value: (Input) -> Value
    ) -> [Sample<Value>] {
        rows.compactMap { row in
            date(row[keyPath: dateKey]).map { Sample(time: $0.timeIntervalSince(start), value: value(row)) }
        }.sorted { $0.time < $1.time }
    }

    static func sampleIndex<Value>(_ samples: [Sample<Value>], at time: Double) -> Int {
        var low = 0
        var high = samples.count
        while low < high {
            let middle = (low + high) / 2
            if samples[middle].time <= time { low = middle + 1 } else { high = middle }
        }
        return max(0, low - 1)
    }
}
