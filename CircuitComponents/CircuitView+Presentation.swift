import SwiftUI
import Foundation

private nonisolated struct CircuitVisibleOrder {
    var positions: [Int: Int]
    var estimated: Set<Int>
    let race: Bool
    let beforeStart: Bool
}

extension CircuitView {
    /// Timing/seek/download invalidations all enter here. The map needs only
    /// numeric positions; the hidden table never formats rows or computes gaps.
    func refreshReplayPresentation(force: Bool = true) {
        updatePerformanceContext()
        refreshRaceControlState()
        guard let cursor = visiblePlaybackDate(at: Date()) else {
            if !replayMapPositions.isEmpty { replayMapPositions = [:] }
            if isCircuitInfoPresented { replayStandings = [] }
            if followedDriverNumber != nil { driverFollowStandings = []; followCards = []; expandedFollowInfo = nil }
            return
        }
        let time = cursor.timeIntervalSince1970
        let order = minimalReplayOrder(at: time)
        if replayMapPositions != order.positions { replayMapPositions = order.positions }
        if isCircuitInfoPresented {
            rebuildReplayStandings(force: force)
        } else if followedDriverNumber != nil {
            rebuildVisibleFollowRows(order: order, at: time)
            rebuildFollowCards()
        }
    }

    private func minimalReplayOrder(at time: TimeInterval) -> CircuitVisibleOrder {
        let span = CircuitPerformanceDiagnostics.shared.begin("MapOrder")
        defer { CircuitPerformanceDiagnostics.shared.end(span) }
        let race = ["race", "sprint"].contains(selectedCircuitSession?.session_name.lowercased() ?? "")
        let start = race ? raceStartTimestamp : nil
        let beforeStart = race && (start.map { time < $0 } ?? true)
        let numbers = Set(replayDrivers.map(\.id)).union(replayPositions.keys)
            .union(replayStartingGrid.keys).union(carSamples.keys).union(followLapTiming.lapsByDriver.keys)
        if beforeStart {
            let grid = recordedStartingOrder
            return CircuitVisibleOrder(positions: grid,
                estimated: replayStartingGrid.isEmpty ? Set(grid.keys) : [], race: race, beforeStart: true)
        }
        var positions: [Int: Int] = [:]
        for number in numbers {
            if let event = timingSample(in: replayPositions[number] ?? [], at: time,
                timestamp: { $0.timestamp.timeIntervalSince1970 }),
               !race || (start.map { event.timestamp.timeIntervalSince1970 >= $0 } ?? false) {
                positions[number] = event.position
            }
        }
        // The normal fully loaded race path stops HERE: no track projection,
        // lap formatting, stint filtering, pit counts or interval estimation.
        let complete = positions.count == numbers.count && Set(positions.values).count == positions.count
        if complete { return CircuitVisibleOrder(positions: positions, estimated: [], race: race, beforeStart: false) }
        if !race {
            let best = bestLapDurations(at: time)
            let ranked = best.keys.sorted { best[$0] == best[$1] ? $0 < $1 : best[$0]! < best[$1]! }
            for (index, number) in ranked.enumerated() where positions[number] == nil { positions[number] = index + 1 }
            return CircuitVisibleOrder(positions: positions, estimated: [], race: false, beforeStart: false)
        }
        // Incomplete official feed: preserve the existing on-track ordering
        // fallback used for marker stacking / first driver of each team.
        let grid = recordedStartingOrder
        for (number, place) in grid where positions[number] == nil { positions[number] = place }
        var distances: [Int: Double] = [:]
        if let projector = trackGapProjector {
            var direction = circuitRaceDirection
            for number in numbers.sorted() {
                if let measured = trackTravelDirection(of: number, at: time, projector: projector) {
                    direction = measured
                    break
                }
            }
            if circuitRaceDirection != direction { circuitRaceDirection = direction }
            for number in numbers {
                guard let lap = timingSample(in: followLapTiming.lapsByDriver[number] ?? [], at: time, timestamp: { $0.start }),
                      let point = CircuitCarInterpolator.point(in: carSamples[number] ?? [], at: time)
                        ?? timingSample(in: carSamples[number] ?? [], at: time, timestamp: { $0.time })
                            .map({ CGPoint(x: $0.x, y: $0.y) }) else { continue }
                let projected = projector.progress(point)
                let progress = (direction < 0 ? 1 - projected : projected).truncatingRemainder(dividingBy: 1)
                var completed = lap.number - 1
                if time - lap.start < 5, progress > 0.8 { completed -= 1 }
                if let duration = lap.duration, time >= lap.start + duration,
                   progress < 0.2, time - (lap.start + duration) < 5 { completed += 1 }
                distances[number] = Double(completed) + progress
            }
        }
        var estimated: Set<Int> = []
        if distances.count >= 2 {
            let ranked = numbers.sorted { a, b in
                switch (distances[a], distances[b]) {
                case let (x?, y?): return x == y ? a < b : x > y
                case (_?, nil): return true
                case (nil, _?): return false
                case (nil, nil):
                    let x = positions[a] ?? Int.max, y = positions[b] ?? Int.max
                    return x == y ? a < b : x < y
                }
            }
            for (index, number) in ranked.enumerated() { positions[number] = index + 1; estimated.insert(number) }
        }
        return CircuitVisibleOrder(positions: positions, estimated: estimated, race: true, beforeStart: false)
    }

    /// Only the followed driver and its two visible neighbours get detailed
    /// rows. These are separate from the sheet's complete classification.
    private func rebuildVisibleFollowRows(order: CircuitVisibleOrder, at time: TimeInterval) {
        guard let followed = followedDriverNumber else { return }
        let span = CircuitPerformanceDiagnostics.shared.begin("VisibleFollowRows")
        defer { CircuitPerformanceDiagnostics.shared.end(span) }
        let ranked = order.positions.keys.sorted {
            order.positions[$0] == order.positions[$1] ? $0 < $1 : order.positions[$0]! < order.positions[$1]!
        }
        var needed: Set<Int> = [followed]
        if let index = ranked.firstIndex(of: followed) {
            if index > 0 { needed.insert(ranked[index - 1]) }
            if index + 1 < ranked.count { needed.insert(ranked[index + 1]) }
        } else if let projector = trackGapProjector,
                  let own = CircuitCarInterpolator.point(in: carSamples[followed] ?? [], at: time) {
            let origin = projector.progress(own)
            let direction = trackTravelDirection(of: followed, at: time, projector: projector) ?? 1
            let candidates = carSamples.compactMap { number, samples -> (Int, Double)? in
                guard number != followed, let point = CircuitCarInterpolator.point(in: samples, at: time) else { return nil }
                return (number, ((projector.progress(point) - origin) * direction + 1).truncatingRemainder(dividingBy: 1))
            }
            if let ahead = candidates.min(by: { $0.1 < $1.1 }) { needed.insert(ahead.0) }
            if let behind = candidates.max(by: { $0.1 < $1.1 }) { needed.insert(behind.0) }
        }
        let drivers = Dictionary(replayDrivers.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        let rows = needed.map { number -> CircuitReplayStanding in
            let driver = drivers[number]
            var row = CircuitReplayStanding(driverNumber: number, position: order.positions[number],
                acronym: driver?.name_acronym ?? "#\(number)", name: driver?.full_name ?? "Driver \(number)",
                teamColour: driver?.team_colour, teamName: driver?.team_name)
            row.positionEstimated = order.estimated.contains(number) || (order.beforeStart && replayStartingGrid.isEmpty)
            let laps = followLapTiming.lapsByDriver[number] ?? []
            row.lap = order.beforeStart ? nil : timingSample(in: laps, at: time, timestamp: { $0.start })?.number
            if let completed = laps.last(where: { lap in lap.duration.map { lap.start + $0 <= time } ?? false }),
               let duration = completed.duration {
                let ms = Int((duration * 1000).rounded())
                row.lastLap = String(format: "%d:%02d.%03d", ms / 60000, ms / 1000 % 60, ms % 1000)
            }
            if nativeTyresLoaded {
                if let tyre = timingSample(in: sessionTyres[number] ?? [], at: time, timestamp: { $0.time }) {
                    row.compound = tyre.compound.flatMap { ["SOFT":"S", "MEDIUM":"M", "HARD":"H", "INTERMEDIATE":"I", "WET":"W"][$0.uppercased()] }
                    row.tyreAge = tyre.age; row.stint = tyre.stint; row.tyreIsNew = tyre.isNew
                }
            } else if let lap = row.lap,
                      let stint = sessionStints.filter({ $0.driver_number == number && ($0.lap_start ?? Int.max) <= lap })
                        .max(by: { $0.stint_number < $1.stint_number }) {
                row.compound = stint.compound.flatMap { ["SOFT":"S", "MEDIUM":"M", "HARD":"H", "INTERMEDIATE":"I", "WET":"W"][$0.uppercased()] }
                row.stint = stint.stint_number
                if let age = stint.tyre_age_at_start, let start = stint.lap_start { row.tyreAge = max(0, age + lap - start) }
            }
            if pitsLoaded {
                let events = sessionPits.filter { $0.driver == number && $0.time <= time }
                if !events.contains(where: { $0.stopped == nil }) { row.pitStops = events.filter { $0.stopped == true }.count }
            }
            if let telemetry = timingSample(in: sessionTelemetry[number] ?? [], at: time, timestamp: { $0.time }), time - telemetry.time <= 2 {
                row.speed = telemetry.speed; row.drs = telemetry.drs
            }
            if order.race && !order.beforeStart {
                row.interval = row.position == 1 ? "LEADER" : intervalAtCursor(for: number, time: time)?.gap?.display
                if row.interval == nil, let index = ranked.firstIndex(of: number), index > 0,
                   let gap = estimatedTrackGap(trailing: number, leading: ranked[index - 1], at: time) {
                    row.interval = String(format: "≈ %.1f s", gap)
                }
            }
            return row
        }.sorted {
            let a = $0.position ?? Int.max, b = $1.position ?? Int.max
            return a == b ? $0.driverNumber < $1.driverNumber : a < b
        }
        if driverFollowStandings != rows { driverFollowStandings = rows }
    }
}
