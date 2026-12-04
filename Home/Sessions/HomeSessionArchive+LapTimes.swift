//
//  HomeSessionArchive+LapTimes.swift
//  Temps au tour, météo du graphique, présence en piste et fenêtres d'arrêts.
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
    struct LapTimeSeries: Identifiable, Sendable {
        struct Point: Sendable {
            let minute: Double
            let duration: TimeInterval
            let stint: Int
            let compound: String?
            let lapNumber: Int
            let freshTyres: Bool?
        }

        let id: Int
        let driver: Driver?
        var points: [Point]

        var code: String { driver?.nameAcronym ?? "#\(id)" }
        var teamKey: String {
            let name = driver?.teamName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !name.isEmpty { return name.lowercased() }
            return driver?.teamColour?.uppercased() ?? "#\(id)"
        }
    }

    struct WeatherObservation: Decodable, Sendable {
        let date: String
        let kind: String
        let airTemperature: Double?
        let trackTemperature: Double?
        let rainfall: Double?
        let windSpeed: Double?
    }

    struct TrackPresenceWire: Decodable, Sendable {
        let driverNumber: Int
        let date: String
        let inPit: Bool?
        let retired: Bool?
    }

    struct TrackPresenceSample: Sendable {
        let minute: Double
        let count: Int
    }

    @concurrent static func trackPresence(for session: Session, serverURL: URL,
                                          start: Date) async throws -> [TrackPresenceSample] {
        let query = sessionQuery(session) + [URLQueryItem(name: "kind", value: "status")]
        let rows = try await fetch([TrackPresenceWire].self, "pit_detail", serverURL, query)
        let events = rows.compactMap { row -> (Date, TrackPresenceWire)? in
            date(row.date).map { ($0, row) }
        }.sorted { $0.0 < $1.0 }
        var inPit: [Int: Bool] = [:]
        var retired: Set<Int> = []
        var onTrack: Set<Int> = []
        var samples: [TrackPresenceSample] = []
        for (date, row) in events {
            if let value = row.inPit { inPit[row.driverNumber] = value }
            if let value = row.retired {
                if value { retired.insert(row.driverNumber) }
                else { retired.remove(row.driverNumber) }
            }
            if inPit[row.driverNumber] == false && !retired.contains(row.driverNumber) {
                onTrack.insert(row.driverNumber)
            } else {
                onTrack.remove(row.driverNumber)
            }
            guard !inPit.isEmpty else { continue }
            let minute = date.timeIntervalSince(start) / 60
            let sample = TrackPresenceSample(minute: minute, count: onTrack.count)
            if samples.last?.minute == minute {
                samples[samples.count - 1] = sample
            } else if samples.last?.count != sample.count {
                samples.append(sample)
            }
        }
        return samples
    }

    struct TrackFlagSample: Sendable {
        let minute: Double
        let flag: CircuitRaceFlag?
    }

    struct LapTimeChartData: Sendable {
        let series: [LapTimeSeries]
        let sessionStart: Date
        let endMinute: Double
        let pitWindowBoundaries: [Double]
        let raceControlAvailable: Bool
        let trackFlags: [TrackFlagSample]
    }

    struct PaceExclusions {
        struct Period {
            let start: TimeInterval
            let end: TimeInterval
        }

        let neutralisations: [Period]
        let blueFlags: [Int: [TimeInterval]]
        let trackFlags: [TrackFlagSample]

        init(_ messages: [Control], sessionStart: Date) {
            let events = messages.compactMap { row -> CircuitRaceControlEvent? in
                guard let stamp = row.date, let timestamp = HomeSessionArchive.date(stamp) else { return nil }
                let scope = row.scope?.uppercased() == "TIMINGSECTOR" ? "SECTOR" : row.scope
                let wire = CircuitRaceControlWire(date: stamp, message: row.message,
                    category: row.category, flag: row.flag, scope: scope, sector: row.sector,
                    driver_number: row.driverNumber, status: row.status)
                return CircuitRaceControlEvent(time: timestamp.timeIntervalSince1970, wire: wire)
            }
            let frames = CircuitRaceControlHistory(events: events, countsTrackLimits: false).frames
            var periods: [Period] = []
            var flags: [TrackFlagSample] = []
            var opened: TimeInterval?
            for (index, frame) in frames.enumerated() {
                // A synthetic TrackStatus clear and its replacement flag can share an instant.
                if index + 1 < frames.count, frames[index + 1].time == frame.time { continue }
                if flags.isEmpty || flags.last?.flag != frame.state.flag {
                    let minute = (frame.time - sessionStart.timeIntervalSince1970) / 60
                    flags.append(TrackFlagSample(minute: minute, flag: frame.state.flag))
                }
                switch frame.state.flag {
                case .some(.yellow), .some(.doubleYellow), .some(.red), .some(.safetyCar), .some(.virtualSafetyCar):
                    if opened == nil { opened = frame.time }
                default:
                    if let start = opened {
                        periods.append(Period(start: start, end: frame.time))
                        opened = nil
                    }
                }
            }
            if let start = opened { periods.append(Period(start: start, end: .infinity)) }
            neutralisations = periods
            trackFlags = flags

            var byDriver: [Int: [TimeInterval]] = [:]
            for event in events where event.wire.flag?.uppercased() == "BLUE"
                && event.wire.scope?.uppercased() == "DRIVER" {
                for driver in CircuitDecisionParser.drivers(event.wire) {
                    byDriver[driver, default: []].append(event.time)
                }
            }
            blueFlags = byDriver
        }

        func affects(driver: Int, from start: Date, to end: Date) -> Bool {
            let start = start.timeIntervalSince1970
            let end = end.timeIntervalSince1970
            return neutralisations.contains { $0.start < end && $0.end > start }
                || (blueFlags[driver]?.contains { start <= $0 && $0 < end } ?? false)
        }
    }

    @concurrent static func lapTimes(for session: Session, serverURL: URL,
                                     onDrivers: @MainActor @Sendable ([Driver]) -> Void) async throws -> LapTimeChartData {
        guard let start = date(session.dateStart) else { throw URLError(.cannotParseResponse) }
        let query = sessionQuery(session)
        async let lapRows = fetch([Lap].self, "laps", serverURL, query)
        async let driverRows = optional([Driver].self, "drivers", serverURL, query)
        async let tyres = optional([TyreChange].self, "tyres", serverURL, query)
        async let pit = optional([PitEntry].self, "pit", serverURL, query)
        async let controls = optional([Control].self, "race_control", serverURL, query)
        async let stints: [TyreStint]? = session.usesFinishOrder
            ? optional([TyreStint].self, "stints", serverURL, query) : nil
        let drivers = await driverRows ?? []
        try Task.checkCancellation()
        await onDrivers(drivers)
        let (laps, tyreRows, pitRows, messages, stintRows) =
            try await (lapRows, tyres, pit, controls, stints)
        try Task.checkCancellation()

        let statuses = (messages ?? []).filter { $0.category == "SessionStatus" }
        let actualStart = statuses.filter { $0.status == "Started" }
            .compactMap { $0.date.flatMap(date) }.filter { $0 >= start }.min() ?? start
        let actualEnd = statuses.filter { $0.status == "Finished" || $0.status == "Ends" }
            .compactMap { $0.date.flatMap(date) }.filter { $0 > actualStart }.max()
        let roster = Dictionary(grouping: drivers, by: \.driverNumber)
        let byDriver = Dictionary(grouping: laps, by: \.driverNumber)
        let tyresByDriver = Dictionary(grouping: tyreRows ?? [], by: \.driverNumber)
        let pitsByDriver = Dictionary(grouping: pitRows ?? [], by: \.driverNumber)
        let stintsByDriver = Dictionary(grouping: stintRows ?? [], by: \.driverNumber)
        let exclusions = PaceExclusions(messages ?? [], sessionStart: actualStart)

        let candidates = byDriver.mapValues { laps in
            guard let number = laps.first?.driverNumber else { return [LapTimeSeries.Point]() }
            return lapTimePoints(laps, start: actualStart, tyres: tyresByDriver[number] ?? [],
                                 pits: pitsByDriver[number] ?? [], stints: stintsByDriver[number] ?? [],
                                 exclusions: exclusions)
        }
        let sessionBest = candidates.values.flatMap { $0 }.map(\.duration).min() ?? .infinity
        let tolerance = session.usesFinishOrder ? 1.07 : 1.05
        let series = Set(candidates.keys).union(roster.keys).sorted().map { number in
            let points = candidates[number] ?? []
            let driverBest = points.map(\.duration).min() ?? .infinity
            let limit = min(driverBest * tolerance, sessionBest * 1.15)
            return LapTimeSeries(id: number, driver: roster[number]?.first,
                                 points: points.filter { $0.duration <= limit })
        }
        let lastLap = series.flatMap(\.points).map(\.minute).max() ?? 0
        let endMinute = max(lastLap, (actualEnd?.timeIntervalSince(actualStart) ?? 0) / 60)
        let boundaries = pitWindowBoundaries(pitsByDriver, start: actualStart, endMinute: endMinute)
        return LapTimeChartData(series: series, sessionStart: actualStart, endMinute: endMinute,
                                pitWindowBoundaries: boundaries,
                                raceControlAvailable: !(messages?.isEmpty ?? true),
                                trackFlags: exclusions.trackFlags)
    }

    @concurrent static func lapChartWeather(for session: Session, serverURL: URL, start: Date,
                                            endMinute: Double) async throws -> [HomeLapWeatherBand] {
        let rows = try await fetch([WeatherObservation].self, "weather", serverURL, sessionQuery(session))
        let observations = rows.compactMap { row -> (minute: Double, row: WeatherObservation)? in
            guard row.kind == "weather", let stamp = date(row.date) else { return nil }
            let minute = stamp.timeIntervalSince(start) / 60
            guard minute < endMinute else { return nil }
            return (minute, row)
        }.sorted { $0.minute < $1.minute }

        return HomeLapWeatherBand.Metric.allCases.compactMap { metric in
            let samples = observations.compactMap { observation -> HomeLapWeatherBand.Sample? in
                let value: Double?
                switch metric {
                case .air: value = observation.row.airTemperature
                case .track: value = observation.row.trackTemperature
                case .rain: value = observation.row.rainfall
                case .wind: value = observation.row.windSpeed
                }
                guard let value, value.isFinite else { return nil }
                return HomeLapWeatherBand.Sample(minute: observation.minute, value: value)
            }
            // Keep the last pre-session reading as the initial state.
            let segments = samples.enumerated().compactMap { index, sample -> HomeLapWeatherBand.Segment? in
                let next = index + 1 < samples.count ? samples[index + 1].minute : endMinute
                let from = max(0, sample.minute)
                let to = min(endMinute, next, sample.minute + 5)
                guard to > from else { return nil }
                return HomeLapWeatherBand.Segment(start: from, end: to, value: sample.value)
            }
            guard let minValue = segments.map(\.value).min(), let maxValue = segments.map(\.value).max() else {
                return nil
            }
            return HomeLapWeatherBand(metric: metric, segments: segments, range: minValue...maxValue)
        }
    }

    static func pitWindowBoundaries(_ pitsByDriver: [Int: [PitEntry]], start: Date,
                                            endMinute: Double) -> [Double] {
        let stops = pitsByDriver.values.map { rows in
            Set(rows.compactMap { row in
                date(row.date).map { $0.timeIntervalSince(start) / 60 }
            }).filter { $0 > 0 && $0 < endMinute }.sorted()
        }
        var boundaries: [Double] = []
        for index in 0..<2 {
            let times = stops.compactMap { $0.indices.contains(index) ? $0[index] : nil }.sorted()
            guard !times.isEmpty else { break }
            let middle = times.count / 2
            let median = (times[(times.count - 1) / 2] + times[middle]) / 2
            guard median > (boundaries.last ?? 0) else { break }
            boundaries.append(median)
        }
        return boundaries
    }

    static func lapTimePoints(_ laps: [Lap], start: Date, tyres: [TyreChange],
                                      pits: [PitEntry], stints: [TyreStint],
                                      exclusions: PaceExclusions) -> [LapTimeSeries.Point] {
        let tyreDates = tyres.compactMap { tyre in date(tyre.date).map { ($0, tyre) } }.sorted { $0.0 < $1.0 }
        let pitDates = pits.compactMap { date($0.date) }.sorted()
        var pitIndex = 0
        var tyreIndex = 0
        var run = 0
        var previousStint: Int?
        var previousCompound: String?
        var lastRecordedRun: Int?
        var recordedStint = 0
        var result: [LapTimeSeries.Point] = []
        for lap in laps.sorted(by: { $0.lapNumber < $1.lapNumber }) {
            if lap.isPitOutLap == true { run += 1 }
            guard let duration = lap.lapDuration, duration.isFinite, duration > 0,
                  let lapStart = lap.dateStart.flatMap(date) else { continue }
            let finish = lapStart.addingTimeInterval(duration)
            let minute = finish.timeIntervalSince(start) / 60
            guard minute.isFinite, minute >= 0 else { continue }
            while pitDates.indices.contains(pitIndex), pitDates[pitIndex] <= lapStart {
                run += 1
                pitIndex += 1
            }

            let midpoint = lapStart.addingTimeInterval(duration / 2)
            while tyreDates.indices.contains(tyreIndex), tyreDates[tyreIndex].0 <= midpoint { tyreIndex += 1 }
            let timedTyre = tyreIndex > 0 ? tyreDates[tyreIndex - 1].1 : nil
            let lapStint = stints.first {
                guard let first = $0.lapStart, let last = $0.lapEnd else { return false }
                return first <= lap.lapNumber && lap.lapNumber <= last
            }
            let stint = lapStint?.stintNumber ?? timedTyre?.stintNumber
            let rawCompound = (lapStint?.compound ?? timedTyre?.compound)?.trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            let compound = ["UNKNOWN", "UNDEFINED", ""].contains(rawCompound ?? "") ? nil : rawCompound
            if let stint, let previousStint, stint != previousStint { run += 1 }
            if let compound, let previousCompound, compound != previousCompound { run += 1 }
            previousStint = stint ?? previousStint
            previousCompound = compound ?? previousCompound

            let enteredPit = pitDates.indices.contains(pitIndex) && pitDates[pitIndex] < finish
            if lap.isPitInLap == true { run += 1 }
            guard !enteredPit, lap.isPitOutLap != true, lap.isPitInLap != true, lap.isDeleted != true else { continue }
            guard !exclusions.affects(driver: lap.driverNumber, from: lapStart, to: finish) else { continue }
            if lastRecordedRun != run {
                recordedStint += 1
                lastRecordedRun = run
            }
            let initialAge = lapStint?.tyreAgeAtStart ?? timedTyre?.tyreAgeAtStart
            let fresh = initialAge.map { $0 == 0 } ?? timedTyre?.isNew
            result.append(LapTimeSeries.Point(minute: minute, duration: duration, stint: recordedStint,
                                             compound: compound, lapNumber: lap.lapNumber, freshTyres: fresh))
        }
        return result
    }
}
