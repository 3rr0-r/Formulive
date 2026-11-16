import Foundation
import CoreGraphics

/// Reconstruct detection-line crossings from calibrated GPS positions. The
/// gate is transverse to the local track tangent and limited to track width.
nonisolated struct CircuitOvertakeGate {
    let x: Double
    let y: Double
    let tx: Double
    let ty: Double
    let unitsPerMetre: Double

    func crossings(in samples: [CircuitLocationSample], after start: TimeInterval) -> [TimeInterval] {
        var result: [TimeInterval] = []
        var previous: CircuitLocationSample?
        var armedSide: Double?
        var approachSide: Double?
        let width = 12 * unitsPerMetre
        let armingDistance = 12 * unitsPerMetre
        func along(_ point: CircuitLocationSample) -> Double {
            (point.x - x) * tx + (point.y - y) * ty
        }
        func across(_ point: CircuitLocationSample) -> Double {
            -(point.x - x) * ty + (point.y - y) * tx
        }
        for point in samples {
            guard point.time >= start, point.time.isFinite, point.x.isFinite, point.y.isFinite else {
                previous = nil; armedSide = nil; continue
            }
            let signed = along(point)
            if let last = previous {
                let dt = point.time - last.time
                let distance = hypot(point.x - last.x, point.y - last.y)
                if dt <= 0 || dt > 2 || distance > 180 * unitsPerMetre {
                    // No inferred crossing across an outage or a GPS teleport.
                    armedSide = nil
                } else if let side = armedSide {
                    let oldSigned = along(last)
                    if oldSigned * side > 0, signed * side <= 0 {
                        let fraction = oldSigned / (oldSigned - signed)
                        let lateral = across(last) + fraction * (across(point) - across(last))
                        if abs(lateral) <= width {
                            let time = last.time + fraction * dt
                            if result.last.map({ time - $0 >= 10 }) ?? true {
                                result.append(time)
                                approachSide = side
                            }
                        }
                        armedSide = nil
                    }
                }
            }
            // Require an approach from at least 12 m away. After the first
            // crossing, accept only this driver's established travel direction.
            // This prevents repeated toggles caused by jitter on the line.
            if armedSide == nil, abs(signed) >= armingDistance,
               abs(signed) <= 200 * unitsPerMetre, abs(across(point)) <= width * 3 {
                let side: Double = signed < 0 ? -1 : 1
                if approachSide == nil || approachSide == side { armedSide = side }
            }
            previous = point
        }
        return result
    }
}

/// Mutable internal cache, deliberately not observable: it never publishes
/// frame-rate changes to CircuitView. Only raw location updates invalidate it.
@MainActor
final class CircuitOvertakeDetectionCache {
    private struct Scope: Equatable { let session: Int; let geometry: UUID; let start: TimeInterval }
    private struct Decision { let available: Bool? }
    private struct Entry {
        let count: Int
        let first: TimeInterval?
        let last: TimeInterval?
        let crossings: [TimeInterval]
    }
    private var scope: Scope?
    private var gate: CircuitOvertakeGate?
    private var entries: [Int: Entry] = [:]
    private var decisions: [Int: [TimeInterval: Decision]] = [:]

    func configure(session: Int, geometry: UUID, start: TimeInterval,
                   marker: MarkerOverlayGeometry, track: [CGPoint], lengthKm: Double?) {
        let next = Scope(session: session, geometry: geometry, start: start)
        guard scope != next else { return }
        scope = next; entries = [:]; decisions = [:]; gate = nil
        let magnitude = hypot(Double(marker.tangent.dx), Double(marker.tangent.dy))
        guard magnitude > 0, track.count > 1 else { return }
        var length = 0.0
        for index in 1..<track.count {
            length += hypot(Double(track[index].x - track[index - 1].x), Double(track[index].y - track[index - 1].y))
        }
        // Fallback only sizes the narrow gate; it never changes track geometry.
        let metres = lengthKm.flatMap { $0.isFinite && $0 > 0 ? $0 * 1000 : nil } ?? 5000
        let scale = length / metres
        guard scale.isFinite, scale > 0 else { return }
        gate = CircuitOvertakeGate(x: Double(marker.source.x), y: Double(marker.source.y),
            tx: Double(marker.tangent.dx) / magnitude, ty: Double(marker.tangent.dy) / magnitude,
            unitsPerMetre: scale)
    }

    func invalidate(driver: Int) {
        entries[driver] = nil
        // Retain latched decisions for identical crossings when more GPS
        // samples arrive; a changing live gap must not change the current lap.
    }

    func availability(driver: Int, samples: [CircuitLocationSample], at time: TimeInterval,
                      evaluate: (TimeInterval) -> Bool?) -> Bool? {
        guard let scope, let gate, time >= scope.start else { return nil }
        if entries[driver].map({ $0.count != samples.count || $0.first != samples.first?.time || $0.last != samples.last?.time }) ?? true {
            entries[driver] = Entry(count: samples.count, first: samples.first?.time, last: samples.last?.time,
                crossings: gate.crossings(in: samples, after: scope.start))
        }
        guard let crossings = entries[driver]?.crossings else { return nil }
        var lower = 0, upper = crossings.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if crossings[middle] <= time { lower = middle + 1 } else { upper = middle }
        }
        guard lower > 0 else { return nil }
        let crossing = crossings[lower - 1]
        if let saved = decisions[driver]?[crossing] { return saved.available }
        let decision = Decision(available: evaluate(crossing))
        decisions[driver, default: [:]][crossing] = decision
        return decision.available
    }
}
