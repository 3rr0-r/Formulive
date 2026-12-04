import SwiftUI
import Foundation
import UIKit
import CryptoKit

nonisolated enum CircuitComparisonGPS {
    private static let maximumGap: TimeInterval = 0.8

    struct Track: Sendable {
        private let points: [CGPoint]
        private let distances: [Double]
        let length: Double
        private var controlDistance: Double

        init?(points source: [CGPoint], controlLine: CGPoint) {
            guard let first = source.first, source.count > 2 else { return nil }
            var points = [first]
            var distances = [0.0]
            for point in Array(source.dropFirst()) + [first] {
                guard let previous = points.last else { continue }
                let step = hypot(Double(point.x - previous.x), Double(point.y - previous.y))
                guard step.isFinite, step > 0.000001 else { continue }
                points.append(point)
                distances.append(distances[distances.count - 1] + step)
            }
            guard points.count > 3, let length = distances.last, length > 0 else { return nil }
            self.points = points
            self.distances = distances
            self.length = length
            self.controlDistance = 0
            self.controlDistance = project(controlLine, in: 0...length)
        }

        func point(at offset: Double) -> CGPoint {
            let wrapped = (offset + controlDistance).truncatingRemainder(dividingBy: length)
            let distance = wrapped < 0 ? wrapped + length : wrapped
            let i = segment(at: distance)
            let fraction = CGFloat((distance - distances[i]) / (distances[i + 1] - distances[i]))
            let a = points[i], b = points[i + 1]
            return CGPoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction)
        }

        func project(_ point: CGPoint, in range: ClosedRange<Double>) -> Double {
            let lower = range.lowerBound + controlDistance
            let upper = range.upperBound + controlDistance
            let firstLap = Int(floor(lower / length))
            let lastLap = Int(floor(upper / length))
            var bestDistance = range.lowerBound
            var bestError = Double.infinity
            for lap in firstLap...lastLap {
                let shift = Double(lap) * length
                let start = max(0, lower - shift)
                let end = min(length, upper - shift)
                guard start <= end else { continue }
                for i in segment(at: start)...segment(at: end) {
                    let a = points[i], b = points[i + 1]
                    let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
                    let x = Double(point.x - a.x), y = Double(point.y - a.y)
                    let step = distances[i + 1] - distances[i]
                    let raw = (x * dx + y * dy) / (step * step)
                    let fraction = min(min(1, (end - distances[i]) / step),
                                       max(max(0, (start - distances[i]) / step), raw))
                    let error = hypot(x - fraction * dx, y - fraction * dy)
                    if error < bestError {
                        bestError = error
                        bestDistance = distances[i] + fraction * step + shift - controlDistance
                    }
                }
            }
            return min(range.upperBound, max(range.lowerBound, bestDistance))
        }

        private func segment(at distance: Double) -> Int {
            var low = 0
            var high = distances.count - 1
            while high - low > 1 {
                let mid = (low + high) / 2
                if distances[mid] <= distance { low = mid } else { high = mid }
            }
            return low
        }
    }

    private struct Progress {
        let time: TimeInterval
        let distance: Double
    }

    @concurrent static func align(_ samples: [CircuitLocationSample], track: Track, duration: TimeInterval,
                                  speed: [CircuitComparisonSpeedSample], sectorTimes: [TimeInterval?],
                                  sectorEnds: [CGPoint]) async -> (samples: [CircuitLocationSample], clock: CircuitComparisonClock)? {
        let valid = samples.filter { $0.time.isFinite && $0.x.isFinite && $0.y.isFinite }
        guard valid.count > 2, duration > 0 else { return nil }
        let radius = track.length * 0.04
        let vicinity = -radius...radius
        let nearStart = valid.filter { abs($0.time) <= 1.8 }
        guard let first = nearStart.first, let last = nearStart.last, first.time < last.time else { return nil }
        let direction = track.project(point(last), in: vicinity) >= track.project(point(first), in: vicinity) ? 1.0 : -1.0
        let gpsStart = crossing(valid, near: 0, track: track, direction: direction) ?? 0
        let gpsFinish = crossing(valid, near: duration, track: track, direction: direction) ?? (gpsStart + duration)
        let gpsDuration = gpsFinish - gpsStart
        let rate = abs(gpsDuration - duration) <= 2 && gpsDuration > 0 ? duration / gpsDuration : 1

        let clock = CircuitComparisonClock(gpsStart: gpsStart, rate: rate)
        var timed: [CircuitLocationSample] = []
        for sample in valid {
            let time = clock.replayTime(forGPS: sample.time)
            guard time > -circuitComparisonLeadIn - 2, time < duration, time != 0,
                  (timed.last?.time ?? -.infinity) < time else { continue }
            timed.append(CircuitLocationSample(time: time, x: sample.x, y: sample.y))
        }

        let start = Progress(time: 0, distance: 0)
        let finish = Progress(time: duration, distance: track.length)
        var before: [Progress] = []
        var previous = start
        for sample in timed.reversed() where sample.time < 0 {
            let reach = track.length * max(0.012, (previous.time - sample.time) * 4 / duration)
            let distance = project(point(sample), on: track, direction: direction,
                                   in: (previous.distance - reach)...previous.distance)
            previous = Progress(time: sample.time, distance: distance)
            before.append(previous)
        }
        var lap = [start]
        previous = start
        for sample in timed where sample.time > 0 {
            if Task.isCancelled { return nil }
            let reach = track.length * max(0.012, (sample.time - previous.time) * 4 / duration)
            let upper = min(track.length, previous.distance + reach)
            let distance = project(point(sample), on: track, direction: direction, in: previous.distance...upper)
            previous = Progress(time: sample.time, distance: distance)
            lap.append(previous)
        }
        // A trace that cannot follow the FIA route should not teleport to the finish.
        guard lap.count > 2, previous.distance >= track.length * 0.95,
              duration - previous.time <= 2 else { return nil }
        lap.append(finish)
        let preroll = Array(before.reversed())
        if let driven = speedTrajectory(speed, clock: clock, track: track, direction: direction,
                                        duration: duration, sectorTimes: sectorTimes, sectorEnds: sectorEnds) {
            let prefix = driven.first.map { $0.time >= 0 } == true && !preroll.isEmpty
                ? Array(render(preroll + [start], on: track, direction: direction, finishTime: duration).dropLast())
                : []
            return (prefix + driven, clock)
        }
        return (render(preroll + lap, on: track, direction: direction, finishTime: duration), clock)
    }

    private struct SpeedIntegral {
        let times: [TimeInterval]
        let speeds: [Double]
        let distances: [Double]

        init?(_ source: [CircuitComparisonSpeedSample], clock: CircuitComparisonClock) {
            var times: [TimeInterval] = []
            var speeds: [Double] = []
            for sample in source {
                let time = clock.replayTime(forGPS: sample.time)
                let speed = sample.kilometresPerHour
                guard time.isFinite, speed.isFinite, (0...430).contains(speed),
                      time > (times.last ?? -.infinity) else { continue }
                times.append(time)
                speeds.append(speed / 3.6)
            }
            guard times.count >= 3 else { return nil }

            var filtered = speeds
            for i in 1..<(speeds.count - 1) {
                let span = times[i + 1] - times[i - 1]
                guard span <= 1 else { continue }
                let fraction = (times[i] - times[i - 1]) / span
                let adjacent = speeds[i - 1] + (speeds[i + 1] - speeds[i - 1]) * fraction
                filtered[i] = (speeds[i] + adjacent) / 2
            }
            var distances = [0.0]
            for i in 1..<times.count {
                distances.append(distances[i - 1] + (times[i] - times[i - 1]) * (filtered[i - 1] + filtered[i]) / 2)
            }
            self.times = times
            self.speeds = filtered
            self.distances = distances
        }

        func covers(from start: TimeInterval, to end: TimeInterval) -> Bool {
            guard start >= times[0], end <= times[times.count - 1] else { return false }
            let first = index(at: start)
            let last = index(at: end)
            return (first..<last).allSatisfy { times[$0 + 1] - times[$0] <= 0.9 }
                && (last == times.count - 1 || times[last] == end || times[last + 1] - times[last] <= 0.9)
        }

        func distance(at time: TimeInterval) -> Double {
            let i = index(at: time)
            guard i + 1 < times.count else { return distances[i] }
            let elapsed = time - times[i]
            let acceleration = (speeds[i + 1] - speeds[i]) / (times[i + 1] - times[i])
            return distances[i] + elapsed * (speeds[i] + acceleration * elapsed / 2)
        }

        private func index(at time: TimeInterval) -> Int {
            var low = 0
            var high = times.count
            while low + 1 < high {
                let middle = (low + high) / 2
                if times[middle] <= time { low = middle } else { high = middle }
            }
            return low
        }
    }

    private static func speedTrajectory(_ speed: [CircuitComparisonSpeedSample], clock: CircuitComparisonClock,
                                        track: Track, direction: Double, duration: TimeInterval,
                                        sectorTimes: [TimeInterval?], sectorEnds: [CGPoint])
        -> [CircuitLocationSample]? {
        guard let integral = SpeedIntegral(speed, clock: clock),
              integral.covers(from: 0, to: duration) else { return nil }
        let startDistance = integral.distance(at: 0)
        let travelled = integral.distance(at: duration) - startDistance
        guard travelled > 0 else { return nil }
        let unitsPerMetre = track.length / travelled
        let start = Progress(time: 0, distance: 0)
        let finish = Progress(time: duration, distance: track.length)
        var anchors = [start, finish]

        let times = sectorTimes.compactMap { $0 }
        if times.count == 3, times.allSatisfy({ $0.isFinite && $0 > 0 }),
           abs(times.reduce(0, +) - duration) < 0.5, sectorEnds.count == 2 {
            let distances = sectorEnds.map { project($0, on: track, direction: direction, in: 0...track.length) }
            let secondTime = times[0] + times[1]
            if distances[0] > 0, distances[1] > distances[0], distances[1] < track.length, secondTime < duration {
                let candidate = [start, Progress(time: times[0], distance: distances[0]),
                                 Progress(time: secondTime, distance: distances[1]), finish]
                // Reject inconsistent sector markers rather than introducing a jump.
                if zip(candidate, candidate.dropFirst()).allSatisfy({ a, b in
                    let integrated = (integral.distance(at: b.time) - integral.distance(at: a.time)) * unitsPerMetre
                    return integrated > 0 && abs((b.distance - a.distance) / integrated - 1) <= 0.25
                }) {
                    anchors = candidate
                }
            }
        }

        func location(time: TimeInterval, distance: Double) -> CircuitLocationSample {
            let point = track.point(at: direction * distance)
            return CircuitLocationSample(time: time, x: Double(point.x), y: Double(point.y))
        }

        var result: [CircuitLocationSample] = []
        if integral.covers(from: -circuitComparisonLeadIn, to: 0) {
            let count = Int(circuitComparisonLeadIn * 60)
            for i in 0..<count {
                let time = -circuitComparisonLeadIn + Double(i) / 60
                result.append(location(time: time, distance: (integral.distance(at: time) - startDistance) * unitsPerMetre))
            }
        }
        for (a, b) in zip(anchors, anchors.dropFirst()) {
            if Task.isCancelled { return nil }
            let base = integral.distance(at: a.time)
            let span = integral.distance(at: b.time) - base
            let correction = b.distance - a.distance - span * unitsPerMetre
            let count = max(1, Int(ceil((b.time - a.time) * 60)))
            for i in 0..<count {
                let time = a.time + Double(i) / Double(count) * (b.time - a.time)
                let distance = integral.distance(at: time) - base
                let fraction = min(1, max(0, distance / span))
                // Match the timing marks while preserving a continuous speed at them.
                let weight = fraction * fraction * (3 - 2 * fraction)
                result.append(location(time: time, distance: a.distance + distance * unitsPerMetre + correction * weight))
            }
        }
        result.append(location(time: duration, distance: track.length))
        return result
    }

    private static func point(_ sample: CircuitLocationSample) -> CGPoint {
        CGPoint(x: sample.x, y: sample.y)
    }

    private static func project(_ point: CGPoint, on track: Track, direction: Double,
                                in range: ClosedRange<Double>) -> Double {
        if direction > 0 { return track.project(point, in: range) }
        return -track.project(point, in: (-range.upperBound)...(-range.lowerBound))
    }

    private static func crossing(_ samples: [CircuitLocationSample], near target: TimeInterval,
                                 track: Track, direction: Double) -> TimeInterval? {
        let radius = track.length * 0.035
        let around = samples.filter { abs($0.time - target) <= 1.8 }.map {
            Progress(time: $0.time, distance: project(point($0), on: track, direction: direction, in: -radius...radius))
        }
        var best: TimeInterval?
        for (a, b) in zip(around, around.dropFirst()) {
            guard a.distance <= 0, b.distance >= 0, b.distance > a.distance,
                  b.time > a.time, b.time - a.time <= maximumGap else { continue }
            let time = a.time + (b.time - a.time) * (-a.distance / (b.distance - a.distance))
            if abs(time - target) < (best.map { abs($0 - target) } ?? .infinity) { best = time }
        }
        return best
    }

    private static func render(_ source: [Progress], on track: Track, direction: Double,
                               finishTime: TimeInterval) -> [CircuitLocationSample] {
        // Smooth distance along the track, then keep it nondecreasing.
        var filtered: [Progress] = []
        for i in source.indices {
            let sample = source[i]
            var radius = 0
            while radius < 5, i - radius > 0, i + radius + 1 < source.count,
                  source[i - radius].time - source[i - radius - 1].time <= maximumGap,
                  source[i + radius + 1].time - source[i + radius].time <= maximumGap {
                radius += 1
            }
            let window = source[(i - radius)...(i + radius)]
            let mean = window.reduce(0.0) { $0 + $1.distance } / Double(window.count)
            let weight = min(1, min(abs(sample.time), abs(sample.time - finishTime)) / 0.65)
            let limit = sample.time < 0 ? 0 : track.length
            let distance = min(limit, max(filtered.last?.distance ?? -.infinity,
                                          sample.distance + (mean - sample.distance) * weight))
            filtered.append(Progress(time: sample.time, distance: distance))
        }

        func location(time: TimeInterval, distance: Double) -> CircuitLocationSample {
            let point = track.point(at: direction * distance)
            return CircuitLocationSample(time: time, x: Double(point.x), y: Double(point.y))
        }
        var result: [CircuitLocationSample] = []
        for i in 0..<(filtered.count - 1) {
            let a = filtered[i], b = filtered[i + 1]
            result.append(location(time: a.time, distance: a.distance))
            let gap = b.time - a.time
            // The renderer must not bridge a gap using a long chord across the track.
            guard gap > 0, gap <= 2 else { continue }
            let slope = (b.distance - a.distance) / gap
            let before = i > 0 ? filtered[i - 1] : nil
            let after = i + 2 < filtered.count ? filtered[i + 2] : nil
            let firstSlope = tangent(before, a, b, fallback: slope)
            let lastSlope = tangent(a, b, after, fallback: slope)
            let steps = Int(ceil(gap * 60))
            for index in 1..<steps {
                let t = Double(index) / Double(steps)
                let squared = t * t, cubed = squared * t
                let distance = (2 * cubed - 3 * squared + 1) * a.distance
                    + (cubed - 2 * squared + t) * gap * firstSlope
                    + (-2 * cubed + 3 * squared) * b.distance
                    + (cubed - squared) * gap * lastSlope
                result.append(location(time: a.time + t * gap,
                                       distance: min(b.distance, max(a.distance, distance))))
            }
        }
        if let last = filtered.last { result.append(location(time: last.time, distance: last.distance)) }
        return result
    }

    private static func tangent(_ before: Progress?, _ point: Progress, _ after: Progress?,
                                fallback: Double) -> Double {
        guard let before, let after else { return fallback }
        let previousGap = point.time - before.time, nextGap = after.time - point.time
        guard previousGap > 0, nextGap > 0, previousGap <= maximumGap, nextGap <= maximumGap else {
            return fallback
        }
        let left = (point.distance - before.distance) / previousGap
        let right = (after.distance - point.distance) / nextGap
        guard left > 0, right > 0 else { return 0 }
        let firstWeight = 2 * nextGap + previousGap
        let secondWeight = nextGap + 2 * previousGap
        return (firstWeight + secondWeight) / (firstWeight / left + secondWeight / right)
    }
}
