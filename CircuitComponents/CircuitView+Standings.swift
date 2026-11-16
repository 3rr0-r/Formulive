// CircuitView+Standings.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

extension CircuitView {
    func rebuildReplayStandings(force: Bool = true) {
        // The full table is presentation work: never build it off screen.
        guard isCircuitInfoPresented else { return }
        guard let cursor = visiblePlaybackDate(at: Date()) else { replayStandings = []; return }
        let time = cursor.timeIntervalSince1970
        if !force, let previous = historicalProgress.lastStandingsTime, abs(time - previous) < 0.0001 { return }
        let span = CircuitPerformanceDiagnostics.shared.begin("StandingsRebuild")
        defer { CircuitPerformanceDiagnostics.shared.end(span) }
        historicalProgress.lastStandingsTime = time
        let race = ["race", "sprint"].contains(selectedCircuitSession?.session_name.lowercased() ?? "")
        let raceStart = race ? raceStartTimestamp : nil
        let beforeRaceStart = race && (raceStart.map { time < $0 } ?? true)
        let initialOrder = recordedStartingOrder
        let bestLaps = bestLapDurations(at: time)
        let timedRanking = bestLaps.keys.sorted {
            let a = bestLaps[$0] ?? .infinity, b = bestLaps[$1] ?? .infinity
            return a == b ? $0 < $1 : a < b
        }
        let lapsByDriver = followLapTiming.lapsByDriver
        var drivers: [Int: CircuitReplayDriver] = [:]
        for driver in replayDrivers { drivers[driver.id] = driver }
        for number in Set(replayPositions.keys).union(replayStartingGrid.keys).union(lapsByDriver.keys).union(carSamples.keys) where drivers[number] == nil {
            drivers[number] = CircuitReplayDriver(driver_number: number, full_name: nil,
                name_acronym: nil, team_colour: nil, team_name: nil)
        }
        var raceDistances: [Int: Double] = [:]
        var raceDirection = circuitRaceDirection
        if race && !beforeRaceStart, let projector = trackGapProjector {
            for number in drivers.keys.sorted() {
                if let direction = trackTravelDirection(of: number, at: time, projector: projector) {
                    raceDirection = direction
                    if circuitRaceDirection != direction { circuitRaceDirection = direction }
                    break
                }
            }
        }
        var rows: [CircuitReplayStanding] = drivers.values.map { driver in
            let positionEvent = timingSample(in: replayPositions[driver.id] ?? [], at: time,
                timestamp: { $0.timestamp.timeIntervalSince1970 })
            // The official position feed has priority. Before it is available,
            // completed personal best laps supply the practice/qualifying order.
            let fallback: Int? = race ? initialOrder[driver.id]
                : timedRanking.firstIndex(of: driver.id).map { $0 + 1 }
            let racingPosition = positionEvent.flatMap { event -> Int? in
                guard !beforeRaceStart,
                      !race || (raceStart.map({ event.timestamp.timeIntervalSince1970 >= $0 }) ?? false)
                else { return nil }
                return event.position
            }
            let position: Int? = beforeRaceStart ? initialOrder[driver.id] : (racingPosition ?? fallback)
            var row = CircuitReplayStanding(driverNumber: driver.id, position: position,
                acronym: driver.name_acronym ?? "#\(driver.id)", name: driver.full_name ?? "Driver \(driver.id)",
                teamColour: driver.team_colour, teamName: driver.team_name)
            if beforeRaceStart {
                row.intervalTitle = replayStartingGrid.isEmpty ? "recorded starting order" : "starting grid"
                row.positionEstimated = replayStartingGrid.isEmpty
            } else if race {
                row.interval = position == 1 ? "LEADER" : intervalAtCursor(for: driver.id, time: time)?.gap?.display
            } else {
                row.intervalTitle = "best lap gap"
            }
            let laps = lapsByDriver[driver.id] ?? []
            let current = timingSample(in: laps, at: time, timestamp: { $0.start })
            row.lap = beforeRaceStart ? nil : current?.number
            if race && !beforeRaceStart, let lap = current, let projector = trackGapProjector {
                let point = CircuitCarInterpolator.point(in: carSamples[driver.id] ?? [], at: time)
                    ?? timingSample(in: carSamples[driver.id] ?? [], at: time, timestamp: { $0.time })
                        .map { CGPoint(x: $0.x, y: $0.y) }
                if let point {
                    let projected = projector.progress(point)
                    let progress = (raceDirection < 0 ? 1 - projected : projected)
                        .truncatingRemainder(dividingBy: 1)
                    var completed = lap.number - 1
                    // Lap date_start is approximate: avoid advancing a whole
                    // lap while the car is still just before the control line.
                    if time - lap.start < 5, progress > 0.8 { completed -= 1 }
                    if let duration = lap.duration, time >= lap.start + duration,
                       progress < 0.2, time - (lap.start + duration) < 5 { completed += 1 }
                    raceDistances[driver.id] = Double(completed) + progress
                }
            }
            if let completed = laps.last(where: { lap in
                guard let duration = lap.duration else { return false }
                return lap.start + duration <= time
            }), let duration = completed.duration {
                let milliseconds = Int((duration * 1000).rounded())
                row.lastLap = String(format: "%d:%02d.%03d", milliseconds / 60000, milliseconds / 1000 % 60, milliseconds % 1000)
            }
            if nativeTyresLoaded {
                if let tyre = timingSample(in: sessionTyres[driver.id] ?? [], at: time, timestamp: { $0.time }) {
                    row.compound = tyre.compound.flatMap { ["SOFT": "S", "MEDIUM": "M", "HARD": "H", "INTERMEDIATE": "I", "WET": "W"][$0.uppercased()] }
                    row.tyreAge = tyre.age; row.stint = tyre.stint; row.tyreIsNew = tyre.isNew
                }
            } else if let lap = row.lap,
               let stint = sessionStints.filter({ $0.driver_number == driver.id && ($0.lap_start ?? Int.max) <= lap })
                    .max(by: { $0.stint_number < $1.stint_number }) {
                row.compound = stint.compound.flatMap { ["SOFT": "S", "MEDIUM": "M", "HARD": "H", "INTERMEDIATE": "I", "WET": "W"][$0.uppercased()] }
                row.stint = stint.stint_number
                if let age = stint.tyre_age_at_start, let start = stint.lap_start {
                    row.tyreAge = max(0, age + lap - start)
                }
            }
            // The historical pit endpoint includes future stops: gate them by
            // timestamp before counting anything at a replay cursor.
            if pitsLoaded {
                let events = sessionPits.filter { $0.driver == driver.id && $0.time <= time }
                if !events.contains(where: { $0.stopped == nil }) {
                    row.pitStops = events.filter { $0.stopped == true }.count
                }
            }
            if let telemetry = timingSample(in: sessionTelemetry[driver.id] ?? [], at: time, timestamp: { $0.time }),
               time - telemetry.time <= 2 {
                row.speed = telemetry.speed; row.drs = telemetry.drs
            }
            return row
        }.sorted {
            let a = $0.position ?? Int.max, b = $1.position ?? Int.max
            return a == b ? $0.driverNumber < $1.driverNumber : a < b
        }
        if race && !beforeRaceStart {
            let positions = rows.compactMap(\.position)
            let officialComplete = positions.count == rows.count
                && Set(positions).count == positions.count
                && rows.allSatisfy { row in
                    guard let event = timingSample(in: replayPositions[row.driverNumber] ?? [], at: time,
                        timestamp: { $0.timestamp.timeIntervalSince1970 }), let start = raceStart else { return false }
                    return event.timestamp.timeIntervalSince1970 >= start
                }
            if !officialComplete, raceDistances.count >= 2 {
                // A static starting grid is not a running race classification.
                // Until the complete official snapshot is available, order by
                // completed laps plus centreline progress, including overtakes.
                rows.sort { a, b in
                    switch (raceDistances[a.driverNumber], raceDistances[b.driverNumber]) {
                    case let (x?, y?):
                        return x != y ? x > y : a.driverNumber < b.driverNumber
                    case (_?, nil): return true
                    case (nil, _?): return false
                    case (nil, nil):
                        let x = a.position ?? Int.max, y = b.position ?? Int.max
                        return x == y ? a.driverNumber < b.driverNumber : x < y
                    }
                }
                for index in rows.indices {
                    rows[index].position = index + 1
                    rows[index].positionEstimated = true
                }
            }
            for index in rows.indices {
                if index == 0, rows[index].position == 1 {
                    rows[index].interval = "LEADER"
                    continue
                }
                guard index > 0 else { continue }
                let ahead = rows[index - 1]
                let own = rows[index]
                let ownTiming = intervalAtCursor(for: own.driverNumber, time: time)
                let aheadTiming = intervalAtCursor(for: ahead.driverNumber, time: time)
                if officialComplete, let gap = ownTiming?.gap,
                   gap.number != nil || gap.text != nil {
                    rows[index].interval = gap.display
                } else if let a = ownTiming?.leaderGap?.number,
                          let b = aheadTiming?.leaderGap?.number, a >= b {
                    rows[index].interval = String(format: "%+.3f s", a - b)
                } else if index == 1, let gap = ownTiming?.leaderGap,
                          gap.number != nil || gap.text != nil {
                    rows[index].interval = gap.display
                } else {
                    rows[index].interval = nil
                    rows[index].intervalTitle = "estimated to car ahead"
                    if let a = raceDistances[ahead.driverNumber], let b = raceDistances[own.driverNumber], a - b >= 1 {
                        let laps = Int(floor(a - b))
                        rows[index].interval = "+\(laps) LAP\(laps > 1 ? "S" : "")"
                    } else if (isCircuitInfoPresented || followedDriverNumber != nil),
                              let seconds = estimatedTrackGap(trailing: own.driverNumber,
                        leading: ahead.driverNumber, at: time) {
                        rows[index].interval = String(format: "≈ %.1f s", seconds)
                    }
                }
            }
        }
        if !race {
            // Compare completed best laps with the preceding ranked driver.
            // No final-session result is used while replaying an earlier moment.
            for index in rows.indices {
                guard let own = bestLaps[rows[index].driverNumber] else { continue }
                if rows[index].position == 1 { rows[index].interval = "LEADER" }
                else if index > 0, let ahead = bestLaps[rows[index - 1].driverNumber] {
                    rows[index].interval = String(format: "%+.3f s", own - ahead)
                }
            }
        }
        if replayStandings != rows { replayStandings = rows }
        rebuildFollowCards()
    }

    // ========================================================
    // MARK: - NATIVE APPLE MENUS
    // ========================================================

}
