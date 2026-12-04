//
//  HomeSessionArchive+PositionRanks.swift
//  Rangs, intervalles et sommets des courbes de position.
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
    static func positionMiniAxisLabels(_ splits: [PositionDetails.Split]) -> PositionDetails.MiniAxisLabels {
        var groups: [(x: Double, numbers: [Int])] = []
        for split in splits {
            guard let number = split.segment.map({ $0 + 1 }) else { continue }
            if let last = groups.last, split.x - last.x < 0.003 {
                if !last.numbers.contains(number) { groups[groups.count - 1].numbers.append(number) }
            } else {
                groups.append((split.x, [number]))
            }
        }
        let ticks = groups.map {
            PositionDetails.MiniAxisLabels.Tick(x: $0.x, title: $0.numbers.map { "M\($0)" }.joined(separator: "/"))
        }
        let minimum = zip(ticks, ticks.dropFirst()).map { a, b in
            let labelWidth = Double(a.title.count + b.title.count) * 2.2 + 5
            return labelWidth / (b.x - a.x)
        }.max() ?? 0
        return .init(ticks: ticks, minimumScale: minimum)
    }

    static func positionRankPaths(_ paths: [Int: [PositionHistory.Point]],
                                          reference: [PositionDetails.Split],
                                          resolutions: [PositionDetails.Resolution],
                                          anchorsByDriver: [Int: [PositionDetails.RankVertex]],
                                          driverSplits: [Int: [PositionDetails.Split]] = [:])
    -> [PositionDetails.Resolution: [Int: PositionDetails.RankPath]] {
        let timestamps = Set(paths.values.flatMap { points -> [Double] in
            zip(points, points.dropFirst()).compactMap { a, b in a.rank == b.rank ? nil : b.x }
        }).sorted()
        // Reciprocal rank updates may arrive in adjacent packets. Keep their
        // transitions on the same timing interval.
        var matchingTimes: [Double: Double] = [:]
        var cluster = -Double.infinity
        for time in timestamps {
            if time - cluster > 0.012 { cluster = time }
            matchingTimes[time] = cluster
        }

        let anchors = Set(matchingTimes.values).sorted()
        return Dictionary(lastWins: resolutions.map { resolution in
            let boundaries = reference.reduce(into: [Double]()) { values, split in
                guard resolution != .lap, resolution == .miniSector || split.segment == nil,
                      split.x - (values.last ?? -.infinity) >= 0.008 else { return }
                values.append(split.x)
            }
            let ranges = positionRankRanges(anchors, boundaries: boundaries, resolution: resolution)
            var ranked: [Int: PositionDetails.RankPath] = [:]
            for (driver, points) in paths {
                guard let first = points.first, let last = points.last else { continue }
                let splits = resolution == .lap ? [] : (driverSplits[driver] ?? []).filter {
                    resolution == .miniSector || $0.segment == nil
                }.map(\.x)
                let measuredBoundaries = Array(Set(splits + [first.x, last.x])).sorted()
                var changes: [PositionDetails.RankChange] = []
                for (a, b) in zip(points, points.dropFirst()) where a.rank != b.rank {
                    let x = matchingTimes[b.x] ?? b.x
                    let measured = splits.isEmpty ? nil : measuredRankRange(at: b.x, boundaries: measuredBoundaries,
                                                                              limit: resolution.maximumInterval)
                    guard let range = measured ?? ranges[x] else { continue }
                    let delta = Double(b.rank - a.rank)
                    changes.append(.init(event: b.x, start: range.lowerBound, end: range.upperBound,
                                         delta: delta, measured: measured == nil ? 0 : 1))
                }
                let initial = Double(first.rank)
                let anchors = anchorsByDriver[driver] ?? []
                let vertices = positionRankVertices(changes, initial: initial, start: first.x,
                                                    end: last.x, widthPerRank: resolution.minimumWidthPerRank, anchors: anchors)
                ranked[driver] = .init(initial: initial, start: first.x, end: last.x, changes: changes,
                                       anchors: anchors, vertices: vertices)
            }
            return (resolution, ranked)
        })
    }

    static func measuredRankRange(at event: Double, boundaries: [Double],
                                          limit: Double) -> ClosedRange<Double>? {
        guard let upper = boundaries.firstIndex(where: { $0 >= event }), upper > 0 else { return nil }
        let end = boundaries[upper]
        let start = boundaries[upper - 1]
        guard end - start >= 0.001, end - start <= limit else { return nil }
        return start...end
    }

    static func positionRankRanges(_ anchors: [Double], boundaries: [Double],
                                           resolution: PositionDetails.Resolution) -> [Double: ClosedRange<Double>] {
        var ranges: [Double: ClosedRange<Double>] = [:]
        for (index, x) in anchors.enumerated() {
            let upper = boundaries.firstIndex { $0 > x } ?? boundaries.count
            let base: ClosedRange<Double>
            if upper > 0, upper < boundaries.count, boundaries[upper] - boundaries[upper - 1] <= resolution.maximumInterval {
                base = boundaries[upper - 1]...boundaries[upper]
            } else {
                let half = resolution.fallbackHalfWidth
                base = max(0, x - half)...(x + half)
            }
            // Keep separate passes in the same interval distinct, while paired
            // changes in the same timing packet retain identical coordinates.
            let before = index > 0 && base.contains(anchors[index - 1])
                ? (anchors[index - 1] + x) / 2 : base.lowerBound
            let after = index + 1 < anchors.count && base.contains(anchors[index + 1])
                ? (x + anchors[index + 1]) / 2 : base.upperBound
            ranges[x] = before...after
        }
        return ranges
    }

    static func positionRankVertices(_ changes: [PositionDetails.RankChange], initial: Double,
                                     start: Double, end: Double, widthPerRank: Double,
                                     anchors: [PositionDetails.RankVertex])
    -> [PositionDetails.RankVertex] {
        var vertices: [PositionDetails.RankVertex] = []
        var origin = PositionDetails.RankVertex(x: start, rank: initial)
        let ordered = changes.sorted { $0.event < $1.event }
        var next = 0
        // Each recorded lap marker fixes the rank at its own crossing. An
        // exchange can be drawn diagonally only inside the adjoining laps.
        for anchor in anchors where anchor.x > start && anchor.x <= end {
            let first = next
            while next < ordered.count && ordered[next].event <= anchor.x { next += 1 }
            var local = Array(ordered[first..<next])
            let delta = anchor.rank - origin.rank - local.reduce(0) { $0 + $1.delta }
            if delta != 0 {
                let from = max(origin.x, anchor.x - abs(delta) * widthPerRank)
                local.append(.init(event: anchor.x, start: from, end: anchor.x, delta: delta, measured: 1))
            }
            let segment = positionRankSegment(local, initial: origin.rank, start: origin.x,
                                              end: anchor.x, widthPerRank: widthPerRank)
            vertices.append(contentsOf: segment.dropLast())
            origin = anchor
        }
        let tail = positionRankSegment(Array(ordered[next...]), initial: origin.rank, start: origin.x,
                                       end: end, widthPerRank: widthPerRank)
        vertices.append(contentsOf: tail)
        return vertices
    }

    static func positionRankSegment(_ changes: [PositionDetails.RankChange], initial: Double,
                                            start: Double, end: Double, widthPerRank: Double)
    -> [PositionDetails.RankVertex] {
        guard end > start else { return [.init(x: start, rank: initial)] }
        var transitions: [(start: Double, end: Double, delta: Double, measured: Double)] = []
        let ordered = changes.sorted { $0.start + $0.end < $1.start + $1.end }
        for change in ordered {
            let desired = max(change.end - change.start, abs(change.delta) * widthPerRank * (1 - change.measured))
            let width = min(end - start, desired)
            let midpoint = (change.start + change.end) / 2
            let measuredStart = max(start, change.start)
            let measuredEnd = min(end, change.end)
            let locked = change.measured == 1 && measuredEnd > measuredStart
            let from = locked ? measuredStart : max(start, min(midpoint - width / 2, end - width))
            let to = locked ? measuredEnd : min(end, from + width)
            if let previous = transitions.last, previous.start == from, previous.end == to {
                transitions[transitions.count - 1].delta += change.delta
            } else {
                transitions.append((from, to, change.delta, change.measured))
            }
        }
        transitions.removeAll { $0.delta == 0 }

        // Keep measured pivots fixed. Only two fallback ranges can need to
        // share the space between them.
        var dividers: [Double] = [start]
        for (a, b) in zip(transitions, transitions.dropFirst()) {
            let centerA = (a.start + a.end) / 2
            let centerB = (b.start + b.end) / 2
            let boundary: Double
            if a.end <= b.start {
                boundary = (a.end + b.start) / 2
            } else if a.measured == 1 && b.measured < 1 && b.end > a.end {
                boundary = a.end
            } else if b.measured == 1 && a.measured < 1 && a.start < b.start {
                boundary = b.start
            } else {
                boundary = (centerA + centerB) / 2
            }
            dividers.append(max(dividers.last ?? start, min(end, boundary)))
        }
        dividers.append(end)

        var segments: [(start: Double, end: Double, delta: Double)] = []
        var pending = 0.0
        for (index, transition) in transitions.enumerated() {
            let from = min(dividers[index + 1], max(dividers[index], transition.start))
            let to = min(dividers[index + 1], max(from, transition.end))
            pending += transition.delta
            if to > from {
                segments.append((from, to, pending))
                pending = 0
            }
        }
        if pending != 0 && !segments.isEmpty { segments[segments.count - 1].delta += pending }

        var vertices: [PositionDetails.RankVertex] = [.init(x: start, rank: initial)]
        var rank = initial
        for segment in segments where segment.delta != 0 {
            if vertices.last?.x != segment.start { vertices.append(.init(x: segment.start, rank: rank)) }
            rank += segment.delta
            vertices.append(.init(x: segment.end, rank: rank))
        }
        if vertices.last?.x != end { vertices.append(.init(x: end, rank: rank)) }
        return vertices
    }

    static func positionSplits(_ events: [Segment], history: PositionHistory)
    -> [Int: [PositionDetails.Split]] {
        var records: [PositionSplitKey: PositionSplitRecord] = [:]
        for event in events {
            guard event.lapNumber > 0, let sector = event.sectorNumber, (1...3).contains(sector),
                  let stamp = date(event.date), let x = history.coordinate(at: stamp), x <= history.end else { continue }
            let mini = event.kind == "segment"
            guard event.kind == "sector" || (mini && [2048, 2049, 2051].contains(event.status ?? 0)),
                  !mini || event.segmentIndex != nil else { continue }
            let key = PositionSplitKey(driver: event.driverNumber, lap: event.lapNumber,
                                       sector: sector, segment: mini ? event.segmentIndex : nil)
            let purple = mini ? event.status == 2051 : event.colour?.lowercased() == "purple"
            let old = records[key]
            records[key] = .init(x: min(old?.x ?? x, x), duration: event.sectorDuration ?? old?.duration,
                                 fastest: purple || old?.fastest == true)
        }
        let validLaps = history.laps.filter { $0.isDeleted != true && $0.isPitOutLap != true && $0.isPitInLap != true }
        for lap in validLaps {
            guard let start = lap.dateStart.flatMap(date) else { continue }
            var elapsed = 0.0
            for (index, split) in [lap.durationSector1, lap.durationSector2, lap.durationSector3].enumerated() {
                guard let split, split.isFinite, split > 0 else { break }
                elapsed += split
                let key = PositionSplitKey(driver: lap.driverNumber, lap: lap.lapNumber, sector: index + 1, segment: nil)
                guard records[key] == nil,
                      let x = history.coordinate(at: start.addingTimeInterval(elapsed)), x <= history.end else { continue }
                records[key] = .init(x: x, duration: split, fastest: false)
            }
        }
        var best: [Int: Double] = [:]
        var result: [Int: [PositionDetails.Split]] = [:]
        for (key, record) in records.sorted(by: { ($0.value.x, $0.key.driver) < ($1.value.x, $1.key.driver) }) {
            var fastest = record.fastest
            if key.segment == nil, let time = record.duration, time.isFinite, time > 0,
               time < best[key.sector, default: .infinity] {
                best[key.sector] = time
                fastest = true
            }
            result[key.driver, default: []].append(.init(x: record.x, lap: key.lap, sector: key.sector,
                                                         segment: key.segment, fastest: fastest))
        }
        return result
    }

    static func positionSplitReference(_ splits: [Int: [PositionDetails.Split]], history: PositionHistory)
    -> [PositionDetails.Split] {
        if history.isQualifying {
            return splits.max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }?.value ?? []
        }
        let byDriverAndLap = splits.mapValues { Dictionary(grouping: $0, by: \.lap) }
        var fastest: [Int: (driver: Int, x: Double)] = [:]
        for trace in history.traces {
            for point in trace.points {
                guard let lap = point.lap, lap > 0, byDriverAndLap[trace.id]?[lap] != nil,
                      point.x < (fastest[lap]?.x ?? .infinity) else { continue }
                fastest[lap] = (trace.id, point.x)
            }
        }
        return fastest.flatMap { lap, entry in byDriverAndLap[entry.driver]?[lap] ?? [] }.sorted { $0.x < $1.x }
    }
}
