//
//  HomeSessionArchive+Race.swift
//  Doublages, qualifications, pénalités, pneus, drapeaux et grille de départ.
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
    static func raceLappingGuides(_ traces: [PositionHistory.Trace], lapClock: PositionLapClock,
                                          finish: Double, end: Double) -> [PositionHistory.LappingGuide] {
        var groups: [Int: [PositionHistory.LappingGuide.Crossing]] = [:]
        for trace in traces {
            var recorded: Set<Int> = []
            for index in trace.points.indices.dropFirst() {
                let a = trace.points[index - 1]
                let b = trace.points[index]
                guard let firstLap = a.lap, firstLap > 0, let nextLap = b.lap,
                      nextLap == firstLap + 1, a.rank > 1, b.rank > 1 else { continue }
                let before = a.x - Double(firstLap)
                let after = b.x - Double(nextLap)
                let first = max(1, Int(floor(before + 1e-8)) + 1)
                let last = Int(floor(after + 1e-8))
                guard first <= last else { continue }
                for laps in first...last where !recorded.contains(laps) {
                    let fraction = min(1, max(0, (Double(laps) - before) / (after - before)))
                    let x = a.x + (b.x - a.x) * fraction
                    guard x <= finish else { continue }
                    let previous = trace.racePlayback[index - 1]
                    let next = trace.racePlayback[index]
                    let approach = lappingApproach(trace, crossing: x, segment: index, laps: laps, clock: lapClock)
                    let time = previous.playbackTime(toward: next, at: x)
                    groups[laps, default: []].append(.init(time: time, x: x, driver: trace.id,
                                                           approachTime: approach.time, approachX: approach.x))
                    recorded.insert(laps)
                }
            }
        }
        return groups.keys.sorted().map { laps in
            let crossings = (groups[laps] ?? []).sorted { $0.time < $1.time }
            let boundary = lappingBoundary(crossings, traces: traces, finish: finish, end: end)
            return .init(laps: laps, crossings: crossings, boundary: boundary)
        }
    }

    static func lappingApproach(_ trace: PositionHistory.Trace, crossing: Double,
                                        segment: Int, laps: Int,
                                        clock: PositionLapClock) -> (time: Double, x: Double) {
        var index = segment
        var upper = crossing
        while true {
            let a = trace.points[index - 1]
            let b = trace.points[index]
            let lap = Double(a.lap ?? 0)
            // Estimate when the leader is 1.2 seconds from the same location
            // on the lap taking place one or more tours ahead.
            func gap(at x: Double) -> Double {
                let progress = lap + (x - a.x) / (b.x - a.x)
                return (clock.minute(at: progress + Double(laps)) - clock.minute(at: x)) * 60
            }
            let alreadyClose = gap(at: a.x) <= 1.2
            if alreadyClose, index > 2, let previousLap = trace.points[index - 2].lap,
               a.lap == previousLap + 1 {
                upper = a.x
                index -= 1
                continue
            }
            var lower = a.x
            if alreadyClose { upper = lower }
            for _ in 0..<20 {
                let x = (lower + upper) / 2
                if gap(at: x) > 1.2 { lower = x }
                else { upper = x }
            }
            let time = trace.racePlayback[index - 1].playbackTime(toward: trace.racePlayback[index], at: upper)
            return (time, upper)
        }
    }

    static func lappingBoundary(_ crossings: [PositionHistory.LappingGuide.Crossing],
                                         traces: [PositionHistory.Trace], finish: Double,
                                         end: Double) -> [PositionHistory.LappingGuide.Boundary] {
        let startByDriver = Dictionary(lastWins: crossings.map { ($0.driver, $0.x) })
        let members = traces.filter { startByDriver[$0.id] != nil }
        var knots = Set(crossings.map(\.x) + [end])
        for trace in members {
            guard let start = startByDriver[trace.id], let last = trace.points.last else { continue }
            knots.formUnion(trace.points.lazy.map(\.x).filter { $0 >= start })
            knots.insert(start.nextDown)
            if last.x < finish { knots.insert(last.x.nextUp) }
        }
        var result: [PositionHistory.LappingGuide.Boundary] = []
        for x in knots.sorted() {
            let positions = members.compactMap { trace -> (rank: Double, gap: Double)? in
                guard let start = startByDriver[trace.id], x >= start, let last = trace.points.last,
                      x <= last.x || last.x >= finish else { return nil }
                guard let index = trace.points.firstIndex(where: { $0.x >= x }), index > 0 else {
                    return (Double(last.rank), last.gap ?? 0)
                }
                let a = trace.points[index - 1]
                let b = trace.points[index]
                let progress = (x - a.x) / (b.x - a.x)
                let rank = Double(a.rank) + Double(b.rank - a.rank) * progress
                let gap = (a.gap ?? 0) + ((b.gap ?? 0) - (a.gap ?? 0)) * progress
                return (rank, gap)
            }
            if let first = positions.min(by: { $0.rank < $1.rank }) {
                result.append(.init(x: x, rank: max(1.5, first.rank - 0.5), gap: first.gap))
            } else if let previous = result.last {
                result.append(.init(x: x, rank: previous.rank, gap: previous.gap))
            }
        }
        // Carry the upper edge of the lapped group backward and forward at a
        // bounded slope. This anticipates a jump instead of drawing it at one x.
        var ranks = result.map(\.rank)
        var gaps = result.map(\.gap)
        for index in result.indices.dropFirst() {
            let width = result[index].x - result[index - 1].x
            ranks[index] = min(ranks[index], ranks[index - 1] + 2.0 * width)
            gaps[index] = min(gaps[index], gaps[index - 1] + 18.0 * width)
        }
        for index in result.indices.dropLast().reversed() {
            let width = result[index + 1].x - result[index].x
            ranks[index] = min(ranks[index], ranks[index + 1] + 2.0 * width)
            gaps[index] = min(gaps[index], gaps[index + 1] + 18.0 * width)
        }
        return result.indices.map { .init(x: result[$0].x, rank: ranks[$0], gap: gaps[$0]) }
    }

    static func raceLappedFinish(_ traces: [PositionHistory.Trace],
                                        finish: Double) -> [PositionHistory.LappedFinish] {
        var firstRank: [Int: Int] = [:]
        for trace in traces {
            guard let last = trace.points.last, last.x >= finish - 1e-8, let lap = last.lap else { continue }
            let laps = Int(finish) - lap
            guard laps > 0 else { continue }
            firstRank[laps] = min(firstRank[laps] ?? last.rank, last.rank)
        }
        return firstRank.map { .init(rank: $0.value, laps: $0.key) }.sorted { $0.rank < $1.rank }
    }

    static func racePositionPlayback(_ points: [PositionHistory.Point]) -> [PositionHistory.PlaybackSample] {
        guard let first = points.first else { return [] }
        var anchors: [(time: Double, x: Double)] = [(first.x, first.x)]
        for point in points.dropFirst() {
            guard let previous = anchors.last else { continue }
            let lap = Double(point.lap ?? 0)
            let lag = max(0, point.x - lap)
            // Keep the chart coordinates measured. Apply the lag only to the
            // animation clock, so growing gaps slow the head continuously.
            let delay = 2 * lag / (2 + lag)
            let minimumStep = (point.x - previous.x) * 0.65
            anchors.append((max(point.x + delay, previous.time + minimumStep), point.x))
        }
        let slopes = zip(anchors, anchors.dropFirst()).map { first, second in
            (second.x - first.x) / (second.time - first.time)
        }
        return anchors.enumerated().map { index, anchor in
            let before = index > 0 ? slopes[index - 1] : slopes.first ?? 1
            let after = index < slopes.count ? slopes[index] : before
            // A positive shared tangent keeps the interpolation monotone
            // without making the head stop and restart at each crossing.
            let speed = 2 * before * after / (before + after)
            return .init(time: anchor.time, x: anchor.x, speed: speed)
        }
    }

    static func positionLaps(_ laps: [Lap], completions: [LapCompletion], start: Date) -> [Int: [PositionLap]] {
        let completed = Dictionary(grouping: completions, by: \.driverNumber)
        let raw = Dictionary(grouping: laps, by: \.driverNumber)
        var result: [Int: [PositionLap]] = [:]
        for id in Set(raw.keys).union(completed.keys) {
            let entries = (raw[id] ?? []).sorted { $0.lapNumber < $1.lapNumber }
            let rawByLap = Dictionary(grouping: entries, by: \.lapNumber)
            var finishes: [Int: PositionLap] = [:]
            for event in completed[id] ?? [] {
                guard event.lapNumber > 0, let finish = date(event.date), finish >= start else { continue }
                let lap = rawByLap[event.lapNumber]?.last
                let valid = lap?.isDeleted != true && lap?.isPitOutLap != true && lap?.isPitInLap != true
                let duration = valid ? lap?.lapDuration ?? event.lapDuration : nil
                finishes[event.lapNumber] = PositionLap(number: event.lapNumber, finish: finish, duration: duration)
            }
            for (index, lap) in entries.enumerated() where lap.lapNumber > 0 && finishes[lap.lapNumber] == nil {
                var finish = lap.dateStart.flatMap(date).flatMap { begin in
                    lap.lapDuration.map { begin.addingTimeInterval($0) }
                }
                if finish == nil, index + 1 < entries.count, entries[index + 1].lapNumber == lap.lapNumber + 1 {
                    finish = entries[index + 1].dateStart.flatMap(date)
                }
                guard let finish, finish >= start else { continue }
                let valid = lap.isDeleted != true && lap.isPitOutLap != true && lap.isPitInLap != true
                finishes[lap.lapNumber] = PositionLap(number: lap.lapNumber, finish: finish,
                                                      duration: valid ? lap.lapDuration : nil)
            }
            result[id] = finishes.values.sorted { $0.number < $1.number }
        }
        return result
    }

    static func validPositionLaps(_ laps: [Int: [PositionLap]], messages: [Control],
                                           documents: [HomeFIADecisions.Document],
                                           session: HomeFIADecisions.Session) -> [(id: Int, lap: PositionLap)] {
        let notices = messages.compactMap { message -> (Int, Double)? in
            guard message.message.localizedCaseInsensitiveContains("deleted"),
                  message.message.localizedCaseInsensitiveContains("lap"),
                  let id = message.driverNumber ?? Int(capture(#"(?i)\bcar\s+(\d+)\b"#, message.message) ?? ""),
                  let time = capture(#"\b(\d{1,2}:\d{2}\.\d{3})\b"#, message.message),
                  let seconds = lapSeconds(time) else { return nil }
            return (id, seconds)
        }
        let fia = documents.filter { $0.kind == "deleted_lap_times" && $0.session == session }
            .flatMap { $0.data.entries ?? [] }
        let ordered = laps.flatMap { id, entries in entries.map { (id: id, lap: $0) } }
            .sorted { ($0.lap.finish, $0.id) < ($1.lap.finish, $1.id) }
        return ordered.filter { id, lap in
            guard let time = lap.duration, time.isFinite, time > 0 else { return false }
            return !notices.contains { $0.0 == id && abs($0.1 - time) < 0.001 }
                && !fia.contains { entry in
                    guard entry.carNumber == id else { return false }
                    return entry.lapNumber == lap.number
                        || (entry.lapTime.flatMap(lapSeconds).map { abs($0 - time) < 0.001 } ?? false)
                }
        }
    }

    static func fastestPositionLaps(_ laps: [(id: Int, lap: PositionLap)]) -> [Int: Set<Int>] {
        var best = Double.infinity
        var records: [Int: Set<Int>] = [:]
        for (id, lap) in laps {
            guard let time = lap.duration, time < best else { continue }
            best = time
            records[id, default: []].insert(lap.number)
        }
        return records
    }

    struct QualifyingGap {
        let x: Double
        let phaseStart: Double
        let gaps: [Int: Double]
    }

    static func qualifyingPositionGaps(_ laps: [(id: Int, lap: PositionLap)],
                                               phases: [PositionHistory.Phase], start: Date) -> [QualifyingGap] {
        var best: [Int: Double] = [:]
        var phaseStart = 0.0
        var snapshots: [QualifyingGap] = []
        for (id, lap) in laps {
            guard let duration = lap.duration else { continue }
            let x = lap.finish.timeIntervalSince(start) / 60
            let currentPhase = phases.last { $0.start <= x }?.start ?? 0
            if currentPhase != phaseStart {
                phaseStart = currentPhase
                best.removeAll()
            }
            guard duration < best[id, default: .infinity] else { continue }
            best[id] = duration
            let lead = best.values.min() ?? duration
            snapshots.append(.init(x: x, phaseStart: phaseStart, gaps: best.mapValues { $0 - lead }))
        }
        return snapshots
    }

    static func qualifyingTimePoints(_ points: [PositionHistory.Point], id: Int,
                                             snapshots: [QualifyingGap],
                                             phases: [PositionHistory.Phase]) -> [PositionHistory.Point] {
        var events: [Double: PositionHistory.Point] = [:]
        for snapshot in snapshots {
            guard let gap = snapshot.gaps[id] else { continue }
            events[snapshot.x] = .init(x: snapshot.x, rank: 1, gap: gap)
        }
        for point in points where point.lap != nil || point.penalised {
            let phaseStart = phases.last { $0.start <= point.x }?.start ?? 0
            guard let snapshot = snapshots.last(where: { $0.x <= point.x }),
                  snapshot.phaseStart == phaseStart, let gap = snapshot.gaps[id] else { continue }
            var timed = point
            timed.gap = gap
            events[timed.x] = timed
        }
        for phase in phases where phase.start > 0 {
            events[phase.start] = .init(x: phase.start, rank: 1)
        }
        return events.values.sorted { $0.x < $1.x }
    }

    static func positionPenalties(_ messages: [Control], documents: [HomeFIADecisions.Document],
                                          laps: [Int: [PositionLap]], session: HomeFIADecisions.Session,
                                          start: Date, end: Date) -> [Int: Set<Int>] {
        var result: [Int: Set<Int>] = [:]
        let sanction = #"(?i)\b(?:\d+(?:\.\d+)?\s*(?:[-–]\s*)?(?:seconds?|secs?|s)\s+(?:time\s+)?penalt(?:y|ies)|time penalty|drive[- ]through(?: penalty)?|stop(?:[- ](?:and[- ]|&[- ]?)|/)go(?: penalty)?|grid (?:drop|penalty)|disqualified|disqualification)\b"#
        let excluded = #"(?i)\b(?:investigat\w*|noted|no further action|no penalty|served|serving|withdrawn|rescinded|summon\w*|will be reviewed|may be applied)\b"#
        for message in messages {
            guard message.message.range(of: sanction, options: .regularExpression) != nil,
                  message.message.range(of: excluded, options: .regularExpression) == nil,
                  let stamp = message.date.flatMap(date), stamp >= start, stamp <= end else { continue }
            let car = capture(#"(?i)\bcar\s+(\d+)\b"#, message.message).flatMap(Int.init)
            guard let id = message.driverNumber ?? car,
                  let lap = laps[id]?.first(where: { $0.finish >= stamp }) else { continue }
            result[id, default: []].insert(lap.number)
        }
        let carsWithAnnouncements = Set(result.keys)
        for document in documents where document.session == session && document.outcome == .driverPenalty {
            let data = document.data
            guard let id = data.carNumber, !carsWithAnnouncements.contains(id) else { continue }
            let explicitLap = data.entries?.first { $0.carNumber == id && $0.lapNumber != nil }?.lapNumber
            let incidentLap = capture(#"(?i)\b(?:on|during|at)\s+lap\s+(\d+)\b"#, data.fact ?? "").flatMap(Int.init)
            guard let lap = explicitLap ?? incidentLap, laps[id]?.contains(where: { $0.number == lap }) == true else { continue }
            result[id, default: []].insert(lap)
        }
        return result
    }

    static func positionTyres(_ laps: [PositionLap], tyres: [TyreChange], stints: [TyreStint],
                                      pits: [PitEntry], start: Date) -> [Int: String] {
        let known = stints.compactMap { stint -> (lap: Int, compound: String)? in
            guard let lap = stint.lapStart, let compound = positionCompound(stint.compound) else { return nil }
            return (max(0, lap - 1), compound)
        }
        var marks: [Int: String] = [:]
        for mark in known { marks[mark.lap] = mark.compound }

        let timeline = tyres.compactMap { tyre -> (date: Date, compound: String, stint: Int?)? in
            guard let stamp = date(tyre.date), let compound = positionCompound(tyre.compound) else { return nil }
            return (stamp, compound, tyre.stintNumber)
        }.sorted { $0.date < $1.date }
        let firstFinish = laps.first?.finish ?? start
        if marks[0] == nil {
            let initial = timeline.last { $0.date <= start } ?? timeline.first { $0.date <= firstFinish }
            marks[0] = initial?.compound
        }
        let visits = pits.compactMap { pit -> (date: Date, lap: Int?)? in
            guard let stamp = date(pit.date), stamp >= start else { return nil }
            return (stamp, pit.lapNumber)
        }.sorted { $0.date < $1.date }
        for (index, visit) in visits.enumerated() {
            let pit = visit.date
            let lapNumber = visit.lap ?? laps.first(where: { $0.finish >= pit.addingTimeInterval(-2) })?.number
            guard let lapNumber, lapNumber > 0, marks[lapNumber] == nil else { continue }
            let nextVisit = index + 1 < visits.count ? visits[index + 1].date : .distantFuture
            let nextFinish = laps.first { $0.number > lapNumber }?.finish ?? pit.addingTimeInterval(180)
            let cutoff = min(nextVisit, nextFinish)
            let lower = pit.addingTimeInterval(-2)
            let previous = timeline.last { $0.date < lower }
            let fitted = timeline.first {
                $0.date >= lower && $0.date <= cutoff && ($0.compound != previous?.compound
                    || ($0.stint != nil && $0.stint != previous?.stint))
            }
            if let fitted { marks[lapNumber] = fitted.compound }
        }
        return marks
    }

    static func positionCompound(_ value: String) -> String? {
        let compound = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return ["", "UNKNOWN", "UNDEFINED"].contains(compound) ? nil : compound
    }

    static func positionPoints(_ timeline: [(date: Date, rank: Int)], laps: [PositionLap], rank: Int,
                                       tyres: [Int: String], fastest: Set<Int>, penalties: Set<Int>,
                                       leaders: [Int: Date], lapClock: PositionLapClock,
                                       start: Date, end: Date, qualifying: Bool) -> [PositionHistory.Point] {
        var points = [PositionHistory.Point(x: 0, rank: rank, tyre: tyres[0], gap: 0, lap: 0)]
        if qualifying {
            points += timeline.filter { $0.date > start && $0.date <= end }.map {
                PositionHistory.Point(x: $0.date.timeIntervalSince(start) / 60, rank: $0.rank)
            }
        }
        for lap in laps {
            guard let position = timeline.last(where: { $0.date <= lap.finish })?.rank else { continue }
            let minute = lap.finish.timeIntervalSince(start) / 60
            let x = qualifying ? minute : lapClock.coordinate(minute) ?? Double(lap.number)
            guard x > 0 else { continue }
            let gap = leaders[lap.number].map { max(0, lap.finish.timeIntervalSince($0)) }
            points.append(.init(x: x, rank: position, tyre: tyres[lap.number], fastest: fastest.contains(lap.number),
                                penalised: penalties.contains(lap.number), gap: gap, lap: lap.number))
        }
        // A timed lap and a position update can share a timestamp.
        var unique: [Double: PositionHistory.Point] = [:]
        for point in points { unique[point.x] = point }
        return unique.values.sorted { $0.x < $1.x }
    }

    /// Fenêtre d'une manche de qualification (Q1 à Q3) d'après les marqueurs « Start Qn » / « End Qn ».
    static func qualifyingWindow(_ markers: [QualifyingMarker], part: Int) -> Range<Date>? {
        guard let start = markers.first(where: { $0.label == "Start Q\(part)" }).flatMap({ date($0.date) }) else { return nil }
        let end = markers.first { $0.label == "End Q\(part)" && (date($0.date) ?? .distantPast) > start }.flatMap { date($0.date) }
            ?? markers.first { $0.label == "Start Q\(part + 1)" }.flatMap { date($0.date) }
            ?? .distantFuture
        return end > start ? start..<end : nil
    }

    struct GridEntry: Identifiable, Sendable {
        let position: Int
        let driverNumber: Int
        let name: String
        let code: String
        let teamColour: String?
        let teamName: String?
        let lapDuration: Double?
        var id: Int { driverNumber }
    }

    /// Grille de départ d'une course ou d'un sprint ; la position 0 (départ des stands) est ignorée.
    @concurrent static func startingGrid(for session: Session, serverURL: URL) async throws -> [GridEntry] {
        let query = sessionQuery(session)
        async let gridRows = fetch([GridPosition].self, "starting_grid", serverURL, query)
        async let driverRows = optional([Driver].self, "drivers", serverURL, query)
        let (rows, drivers) = try await (gridRows, driverRows)
        let roster = Dictionary((drivers ?? []).map { ($0.driverNumber, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<Int>()
        return rows.filter { $0.position > 0 && seen.insert($0.position).inserted }
            .sorted { $0.position < $1.position }
            .map { row in
                let driver = roster[row.driverNumber]
                return GridEntry(position: row.position, driverNumber: row.driverNumber,
                                 name: driver?.fullName ?? "#\(row.driverNumber)",
                                 code: driver?.nameAcronym ?? "#\(row.driverNumber)",
                                 teamColour: driver?.teamColour, teamName: driver?.teamName, lapDuration: row.lapDuration)
            }
    }

    static func qualifyingPhases(_ markers: [QualifyingMarker], starts: [Date], start: Date,
                                         end: Double, sprint: Bool) -> [PositionHistory.Phase] {
        let explicit: [(Int, Date)] = (1...3).compactMap { part in
            guard let marker = markers.first(where: { $0.label == "Start Q\(part)" }),
                  let stamp = date(marker.date) else { return nil }
            return (part, stamp)
        }
        // SessionStatus can repeat Started after a red flag, so use it only
        // when all three starts are available and there is no explicit marker.
        let uniqueStarts = Array(Set(starts)).sorted()
        let boundaries = explicit.isEmpty && uniqueStarts.count == 3
            ? uniqueStarts.enumerated().map { ($0.offset + 1, $0.element) } : explicit
        return boundaries.enumerated().compactMap { index, boundary in
            let from = max(0, boundary.1.timeIntervalSince(start) / 60)
            let until = markers.first { $0.label == "End Q\(boundary.0)" && (date($0.date) ?? .distantPast) > boundary.1 }
                .flatMap { date($0.date) }
            let next = index + 1 < boundaries.count ? boundaries[index + 1].1 : nil
            let finish = min(end, (until ?? next).map { $0.timeIntervalSince(start) / 60 } ?? end)
            guard finish > from else { return nil }
            return .init(start: from, end: finish, title: "\(sprint ? "SQ" : "Q")\(boundary.0)")
        }
    }

    struct PositionLapClock: Sendable {
        private let crossings: [(minute: Double, lap: Double)]

        init(leaders: [Int: Date], start: Date) {
            var ordered: [(minute: Double, lap: Double)] = [(0, 0)]
            for lap in leaders.keys.sorted() {
                guard let finish = leaders[lap] else { continue }
                let minute = finish.timeIntervalSince(start) / 60
                if minute > (ordered.last?.minute ?? 0) { ordered.append((minute, Double(lap))) }
            }
            crossings = ordered
        }

        // Convert the session clock to fractions of the leader's laps. Beyond the
        // chequered flag, extend the last lap's scale for cars still finishing.
        func minute(at lap: Double) -> Double {
            guard lap > 0, crossings.count > 1 else { return 0 }
            let end = crossings.firstIndex { $0.lap >= lap } ?? crossings.count - 1
            let first = crossings[end - 1]
            let second = crossings[end]
            let fraction = (lap - first.lap) / (second.lap - first.lap)
            return first.minute + (second.minute - first.minute) * fraction
        }

        func coordinate(_ minute: Double) -> Double? {
            if minute <= 0 { return 0 }
            guard crossings.count > 1 else { return nil }
            let end = crossings.firstIndex { $0.minute >= minute } ?? crossings.count - 1
            let first = crossings[end - 1]
            let second = crossings[end]
            let fraction = (minute - first.minute) / (second.minute - first.minute)
            return first.lap + (second.lap - first.lap) * fraction
        }
    }

    static func positionFlags(_ samples: [TrackFlagSample], messages: [Control], start: Date,
                                      lapClock: PositionLapClock, end: Double,
                                      qualifying: Bool) -> [PositionHistory.Flag] {
        func coordinate(_ minute: Double) -> Double {
            let value = qualifying ? minute : lapClock.coordinate(minute) ?? end
            return min(end, max(0, value))
        }
        let scope = positionFlagScopes(messages, start: start)
        let times = Set(samples.map(\.minute) + scope.map(\.minute)).sorted()
        var flags: [PositionHistory.Flag] = []
        for (index, minute) in times.enumerated() {
            guard let state = samples.last(where: { $0.minute <= minute })?.flag,
                  [.yellow, .doubleYellow, .red, .safetyCar, .virtualSafetyCar].contains(state) else { continue }
            let from = coordinate(minute)
            let to = index + 1 < times.count ? coordinate(times[index + 1]) : end
            guard to > from else { continue }
            let zones = state == .yellow || state == .doubleYellow
                ? scope.last(where: { $0.minute <= minute })?.zones.filter(\.timed) ?? [] : []
            if let last = flags.last, last.state == state, last.zones == zones, last.end == from {
                flags[flags.count - 1] = .init(start: last.start, end: to, state: state, zones: zones)
            } else {
                flags.append(.init(start: from, end: to, state: state, zones: zones))
            }
        }
        return flags
    }

    static func positionFlagScopes(_ messages: [Control], start: Date)
    -> [(minute: Double, zones: [PositionHistory.FlagZone])] {
        let ordered = messages.enumerated().compactMap { index, row -> (Date, Int, Control)? in
            row.date.flatMap(date).map { ($0, index, row) }
        }.sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        var sectors: Set<PositionHistory.FlagZone> = []
        var trackYellow = false
        var result: [(minute: Double, zones: [PositionHistory.FlagZone])] = []
        for (date, _, row) in ordered {
            let flag = row.flag?.uppercased() ?? ""
            let isYellow = flag == "YELLOW" || flag == "DOUBLE YELLOW"
            let scope = row.scope?.uppercased()
            let category = row.category?.uppercased()
            let status = row.status?.uppercased() ?? ""
            let text = row.message.uppercased()
            if category == "SESSIONSTATUS" && ["STARTED", "FINISHED", "FINALISED", "ENDS"].contains(status) {
                sectors.removeAll()
                trackYellow = false
            } else if category == "FLAG", !text.contains("PIT EXIT") {
                if scope == "SECTOR" || scope == "TIMINGSECTOR", let sector = row.sector {
                    let timed = (1...3).contains(sector)
                        && (scope == "TIMINGSECTOR" || text.contains("TIMING SECTOR"))
                    let zone = PositionHistory.FlagZone(number: sector, timed: timed)
                    if isYellow { sectors.insert(zone) }
                    if flag == "CLEAR" || flag == "GREEN" { sectors.remove(zone) }
                } else if scope == "TRACK", text != "TRACK STATUS TRANSITION" {
                    if isYellow && !text.hasSuffix(" - TRACK STATUS") { trackYellow = true }
                    if ["CLEAR", "GREEN", "CHEQUERED"].contains(flag) {
                        sectors.removeAll()
                        trackYellow = false
                    }
                }
            }
            let zones = trackYellow ? [] : sectors.sorted {
                if $0.timed != $1.timed { return $0.timed }
                return $0.number < $1.number
            }
            if (result.last?.zones ?? []) != zones {
                result.append((date.timeIntervalSince(start) / 60, zones))
            }
        }
        return result
    }
}
