//
//  HomeSessionArchive+PositionData.swift
//  Historique des positions et détails de course (chargement et assemblage).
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
    struct PositionHistory: Sendable {
        struct Point: Sendable {
            let x: Double
            let rank: Int
            var tyre: String? = nil
            var fastest = false
            var penalised = false
            var gap: Double? = nil
            var lap: Int? = nil
        }

        struct Trace: Sendable {
            let id: Int
            let code: String
            let driver: Driver?
            let points: [Point]
            let timePoints: [Point]
            let racePlayback: [PlaybackSample]
            let positionUpdates: [Point]
        }

        struct PlaybackSample: Sendable {
            let time: Double
            let x: Double
            let speed: Double

            func position(toward next: Self, at time: Double) -> Double {
                let duration = next.time - self.time
                let progress = min(1, max(0, (time - self.time) / duration))
                let remaining = 1 - progress
                let blend = progress * progress * (3 - 2 * progress)
                let startTangent = progress * remaining * remaining * speed
                let endTangent = progress * progress * remaining * next.speed
                let position = x + (next.x - x) * blend + duration * (startTangent - endTangent)
                return min(next.x, max(x, position))
            }

            func playbackTime(toward next: Self, at position: Double) -> Double {
                var low = time
                var high = next.time
                for _ in 0..<20 {
                    let midpoint = (low + high) / 2
                    if self.position(toward: next, at: midpoint) < position { low = midpoint }
                    else { high = midpoint }
                }
                return (low + high) / 2
            }
        }

        struct LappingGuide: Sendable {
            struct Crossing: Sendable {
                let time: Double
                let x: Double
                let driver: Int
                let approachTime: Double
                let approachX: Double
            }

            struct Boundary: Sendable {
                let x: Double
                let rank: Double
                let gap: Double
            }

            let laps: Int
            let crossings: [Crossing]
            let boundary: [Boundary]
        }

        struct LappedFinish: Sendable {
            let rank: Int
            let laps: Int
        }

        struct Flag: Sendable {
            let start: Double
            let end: Double
            let state: CircuitRaceFlag
            let zones: [FlagZone]
        }

        struct FlagZone: Hashable, Sendable {
            let number: Int
            let timed: Bool

            var title: String { timed ? "S\(number)" : "Z\(number)" }
        }

        struct Phase: Sendable {
            let start: Double
            let end: Double
            let title: String
        }

        let traces: [Trace]
        let flags: [Flag]
        let phases: [Phase]
        let end: Double
        let nominalEnd: Double
        let playbackEnd: Double
        let lappingGuides: [LappingGuide]
        let lappedFinish: [LappedFinish]
        let lastRank: Int
        let overviewRanks: [Int: PositionDetails.RankPath]
        let isQualifying: Bool
        let start: Date
        let lapClock: PositionLapClock
        let laps: [Lap]

        static func loading(for session: Session) -> Self {
            let qualifying = !session.usesFinishOrder
            let length = qualifying ? 10.0 : 7.0
            let start = Date.distantPast
            return .init(traces: [], flags: [], phases: [], end: length, nominalEnd: length,
                         playbackEnd: length, lappingGuides: [], lappedFinish: [],
                         lastRank: (session.year ?? 0) >= 2026 ? 22 : 20,
                         overviewRanks: [:], isQualifying: qualifying, start: start,
                         lapClock: PositionLapClock(leaders: [:], start: start), laps: [])
        }

        func coordinate(at stamp: Date) -> Double? {
            let minute = stamp.timeIntervalSince(start) / 60
            guard minute >= 0 else { return nil }
            return isQualifying ? minute : lapClock.coordinate(minute)
        }
    }

    struct PositionDetails: Sendable {
        struct Split: Sendable {
            let x: Double
            let lap: Int
            let sector: Int
            let segment: Int?
            let fastest: Bool
        }

        struct RankChange: Sendable {
            let event: Double
            let start: Double
            let end: Double
            let delta: Double
            let measured: Double
        }

        struct RankVertex: Sendable {
            let x: Double
            let rank: Double
        }

        struct RankPath: Sendable {
            let initial: Double
            let start: Double
            let end: Double
            let changes: [RankChange]
            let anchors: [RankVertex]
            let vertices: [RankVertex]
        }

        enum Resolution: Hashable, Sendable {
            case lap, sector, miniSector

            var minimumWidthPerRank: Double {
                switch self {
                case .lap: 0.28
                case .sector: 0.085
                case .miniSector: 0.024
                }
            }

            var maximumInterval: Double {
                switch self {
                case .lap: 0
                case .sector: 0.65
                case .miniSector: 0.16
                }
            }

            var fallbackHalfWidth: Double {
                switch self {
                case .lap: 0.24
                case .sector: 0.11
                case .miniSector: 0.055
                }
            }
        }

        let splits: [Int: [Split]]
        let reference: [Split]
        struct MiniAxisLabels: Sendable {
            struct Tick: Sendable {
                let x: Double
                let title: String
            }

            let ticks: [Tick]
            let minimumScale: Double
        }

        let miniLabels: (even: MiniAxisLabels, all: MiniAxisLabels)
        let rankPaths: [Resolution: [Int: RankPath]]
        let retirements: [Int: PositionHistory.Point]
    }

    struct GridPosition: Decodable, Sendable {
        let driverNumber: Int
        let position: Int
        var lapDuration: Double? = nil
    }

    struct PositionLap: Sendable {
        let number: Int
        let finish: Date
        let duration: Double?
    }

    struct LapCompletion: Decodable, Sendable {
        let driverNumber: Int
        let lapNumber: Int
        let date: String
        let lapDuration: Double?
    }

    struct QualifyingMarker: Decodable, Sendable {
        let date: String
        let label: String?
    }

    @concurrent static func positionHistory(for session: Session, serverURL: URL,
                                            documents: [HomeFIADecisions.Document]) async throws -> PositionHistory {
        guard let scheduled = date(session.dateStart) else { throw URLError(.cannotParseResponse) }
        let query = sessionQuery(session)
        let qualifying = !session.usesFinishOrder
        async let positions = fetch([Position].self, "position", serverURL, query)
        async let laps = optional([Lap].self, "laps", serverURL, query)
        async let completions = optional([LapCompletion].self, "mini_sectors", serverURL,
                                         query + [URLQueryItem(name: "kind", value: "lap_complete")])
        async let drivers = optional([Driver].self, "drivers", serverURL, query)
        async let tyres = optional([TyreChange].self, "tyres", serverURL, query)
        async let pits = optional([PitEntry].self, "pit", serverURL, query)
        async let controls = optional([Control].self, "race_control", serverURL, query)
        async let stints: [TyreStint]? = session.filter == .race
            ? optional([TyreStint].self, "stints", serverURL, query) : nil
        async let grid: [GridPosition]? = session.filter == .race
            ? optional([GridPosition].self, "starting_grid", serverURL, query) : nil
        async let markers: [QualifyingMarker]? = qualifying
            ? optional([QualifyingMarker].self, "weather", serverURL, query + [URLQueryItem(name: "kind", value: "marker")])
            : nil
        let rows = try await positions
        let (lapRows, completionsRows, driverRows, tyreRows, pitRows, controlRows, stintRows, gridRows, markerRows) =
            await (laps, completions, drivers, tyres, pits, controls, stints, grid, markers)
        try Task.checkCancellation()

        let messages = controlRows ?? []
        let starts = messages.filter { $0.category == "SessionStatus" && $0.status == "Started" }
            .compactMap { $0.date.flatMap(date) }.filter { $0 >= scheduled.addingTimeInterval(-60) }.sorted()
        let firstPhase = (markerRows ?? []).first { $0.label == "Start Q1" }.flatMap { date($0.date) }
        let start = firstPhase ?? starts.first ?? scheduled
        let byDriver = Dictionary(grouping: rows.filter { $0.position > 0 }, by: \.driverNumber)
        let timelines = byDriver.mapValues { samples in
            samples.compactMap { row in date(row.date).map { (date: $0, rank: row.position) } }
                .sorted { $0.date < $1.date }
        }
        let finishByDriver = positionLaps(lapRows ?? [], completions: completionsRows ?? [], start: start)
        let lastLap = finishByDriver.values.flatMap { $0 }.map(\.number).max() ?? 0
        let recordedEnd = messages.filter { $0.category == "SessionStatus" && ["Finished", "Ends"].contains($0.status ?? "") }
            .compactMap { $0.date.flatMap(date) }.max()
        let latestPosition = timelines.values.compactMap { $0.last?.date }.max()
        let latestFinish = finishByDriver.values.compactMap { $0.last?.finish }.max()
        let observedEnd = max(recordedEnd ?? latestPosition ?? start, latestFinish ?? start)
        let endDate = observedEnd > start ? observedEnd : session.dateEnd.flatMap(date) ?? start
        let nominalEnd = qualifying ? max(1, endDate.timeIntervalSince(start) / 60) : Double(max(1, lastLap))
        let raceLeaders = Dictionary(grouping: finishByDriver.values.flatMap { $0 }, by: \.number)
            .compactMapValues { $0.map(\.finish).min() }
        let lapClock = PositionLapClock(leaders: raceLeaders, start: start)
        let latestMinute = (latestFinish?.timeIntervalSince(start) ?? 0) / 60
        let end = qualifying ? nominalEnd : max(nominalEnd, lapClock.coordinate(latestMinute) ?? 0)

        let roster = Dictionary(grouping: driverRows ?? [], by: \.driverNumber)
        let tyreGroups = Dictionary(grouping: tyreRows ?? [], by: \.driverNumber)
        let stintGroups = Dictionary(grouping: stintRows ?? [], by: \.driverNumber)
        let pitGroups = Dictionary(grouping: pitRows ?? [], by: \.driverNumber)
        let startingGrid = Dictionary(grouping: gridRows ?? [], by: \.driverNumber)
        let flags = positionFlags(PaceExclusions(messages, sessionStart: start).trackFlags,
                                  messages: messages, start: start, lapClock: lapClock,
                                  end: end, qualifying: qualifying)
        let unambiguousStarts = flags.contains { $0.state == .red } ? [] : starts
        let phases = qualifying ? qualifyingPhases(markerRows ?? [], starts: unambiguousStarts, start: start,
                                                   end: end, sprint: session.filter == .sprintQualifying) : []
        let timedLaps = validPositionLaps(finishByDriver, messages: messages,
                                          documents: documents, session: session.filter)
        let fastest = fastestPositionLaps(timedLaps)
        let penalties = positionPenalties(messages, documents: documents, laps: finishByDriver,
                                          session: session.filter, start: start, end: endDate)
        let qualifyingGaps = qualifying ? qualifyingPositionGaps(timedLaps, phases: phases, start: start) : []

        // Qualifying has no grid. Anchor the labels to the first archived order.
        let candidates = timelines.keys.compactMap { id -> (id: Int, rank: Int, hasGrid: Bool)? in
            guard let timeline = timelines[id], let first = timeline.first else { return nil }
            if let gridRank = startingGrid[id]?.first?.position, gridRank > 0 { return (id, gridRank, true) }
            return (id, timeline.last(where: { $0.date <= start })?.rank ?? first.rank, false)
        }.sorted {
            if $0.hasGrid != $1.hasGrid { return $0.hasGrid }
            return ($0.rank, $0.id) < ($1.rank, $1.id)
        }
        var occupied: Set<Int> = []
        var traces: [PositionHistory.Trace] = []
        for entry in candidates {
            var rank = entry.rank
            while !occupied.insert(rank).inserted { rank += 1 }
            let id = entry.id
            let completed = finishByDriver[id] ?? []
            let equipment = positionTyres(completed, tyres: tyreGroups[id] ?? [], stints: stintGroups[id] ?? [],
                                          pits: pitGroups[id] ?? [], start: start)
            let points = positionPoints(timelines[id] ?? [], laps: completed, rank: rank, tyres: equipment,
                                        fastest: fastest[id] ?? [], penalties: penalties[id] ?? [],
                                        leaders: raceLeaders, lapClock: lapClock, start: start, end: endDate,
                                        qualifying: qualifying)
            var timePoints = points
            if qualifying {
                timePoints = qualifyingTimePoints(points, id: id, snapshots: qualifyingGaps, phases: phases)
            }
            guard points.count > 1 else { continue }
            let driver = roster[id]?.first
            let playback = qualifying ? [] : racePositionPlayback(points)
            let updates: [PositionHistory.Point] = (timelines[id] ?? []).compactMap { stamp, rank in
                guard !qualifying, stamp > start,
                      let x = lapClock.coordinate(stamp.timeIntervalSince(start) / 60), x <= end else { return nil }
                return .init(x: x, rank: rank)
            }
            traces.append(.init(id: id, code: driver?.nameAcronym ?? "#\(id)", driver: driver,
                                points: points, timePoints: timePoints, racePlayback: playback,
                                positionUpdates: updates))
        }

        let ordered = traces.sorted { ($0.points.first?.rank ?? Int.max) < ($1.points.first?.rank ?? Int.max) }
        let playbackEnd = max(end, traces.compactMap { $0.racePlayback.last?.time }.max() ?? end)
        let guides = qualifying ? [] : raceLappingGuides(ordered, lapClock: lapClock,
                                                        finish: nominalEnd, end: end)
        let lappedFinish = qualifying ? [] : raceLappedFinish(ordered, finish: nominalEnd)
        let lastRank = ordered.compactMap { $0.points.map(\.rank).max() }.max() ?? 1
        let overview = Dictionary(lastWins: ordered.map { trace in
            var points = Dictionary(lastWins: trace.points.map { ($0.x, $0) })
            let end = trace.points.last?.x ?? 0
            for update in trace.positionUpdates where update.x <= end && points[update.x] == nil {
                points[update.x] = update
            }
            return (trace.id, points.values.sorted { $0.x < $1.x })
        })
        let anchors = Dictionary(lastWins: ordered.map { trace in
            let markers = trace.points.filter { $0.lap != nil }.map {
                PositionDetails.RankVertex(x: $0.x, rank: Double($0.rank))
            }
            return (trace.id, markers)
        })
        let overviewRanks = positionRankPaths(overview, reference: [], resolutions: [.lap], anchorsByDriver: anchors)[.lap] ?? [:]
        return PositionHistory(traces: ordered, flags: flags, phases: phases, end: end,
                               nominalEnd: nominalEnd, playbackEnd: playbackEnd, lappingGuides: guides,
                               lappedFinish: lappedFinish, lastRank: lastRank, overviewRanks: overviewRanks,
                               isQualifying: qualifying,
                               start: start, lapClock: lapClock, laps: lapRows ?? [])
    }

    struct PositionSplitKey: Hashable {
        let driver: Int
        let lap: Int
        let sector: Int
        let segment: Int?
    }

    struct PositionSplitRecord {
        let x: Double
        let duration: Double?
        let fastest: Bool
    }

    @concurrent static func positionDetails(for session: Session, serverURL: URL,
                                            history: PositionHistory) async -> PositionDetails {
        let query = sessionQuery(session)
        async let segmentRows = optional([Segment].self, "mini_sectors", serverURL, query)
        async let statusRows: [TrackPresenceWire]? = history.isQualifying ? nil
            : optional([TrackPresenceWire].self, "driver_status", serverURL, query)
        let (events, status) = await (segmentRows, statusRows)
        let splits = positionSplits(events ?? [], history: history)
        let reference = positionSplitReference(splits, history: history)
        let statusByDriver = Dictionary(grouping: (status ?? []).filter { $0.retired != nil }, by: \.driverNumber)
        var paths: [Int: [PositionHistory.Point]] = [:]
        var retirements: [Int: PositionHistory.Point] = [:]
        for trace in history.traces {
            guard !history.isQualifying else {
                paths[trace.id] = trace.points
                continue
            }
            guard let last = trace.points.last else { continue }
            let row = statusByDriver[trace.id]?.max { $0.date < $1.date }
            let retiredX = row?.retired == true ? (row?.date).flatMap(date).flatMap { history.coordinate(at: $0) } : nil
            let end = retiredX.map { max(last.x, $0) } ?? last.x
            var points = Dictionary(lastWins: trace.points.map { ($0.x, $0) })
            for update in trace.positionUpdates where update.x <= end && points[update.x] == nil {
                points[update.x] = update
            }
            if let x = retiredX, x >= last.x, x <= history.end {
                let rank = trace.positionUpdates.last { $0.x <= x }?.rank ?? last.rank
                let marker = PositionHistory.Point(x: x, rank: rank, gap: last.gap)
                points[x] = marker
                retirements[trace.id] = marker
            }
            paths[trace.id] = points.values.sorted { $0.x < $1.x }
        }
        let rankPaths = positionRankPaths(paths, reference: reference, resolutions: [.sector, .miniSector],
                                          anchorsByDriver: history.overviewRanks.mapValues(\.anchors), driverSplits: splits)
        let mini = reference.filter { $0.segment != nil }
        let even = mini.filter { (($0.segment ?? 0) + 1).isMultiple(of: 2) }
        let labels = (even: positionMiniAxisLabels(even), all: positionMiniAxisLabels(mini))
        return PositionDetails(splits: splits, reference: reference, miniLabels: labels,
                               rankPaths: rankPaths, retirements: retirements)
    }
}
