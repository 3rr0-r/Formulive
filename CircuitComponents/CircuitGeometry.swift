// CircuitGeometry.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

enum TeamNameHelper {
    static let defaultColoursHex: [String: String] = [
        "MCLAREN": "F58020", "MERCEDES": "27F4D2", "RED BULL": "3671C6",
        "FERRARI": "E8002D", "ASTON MARTIN": "229971", "WILLIAMS": "64C4FF",
        "ALPINE": "FF87BC", "RACING BULLS": "6692FF", "HAAS": "B6BABD",
        "AUDI": "52E252", "CADILLAC": "909090"
    ]

    static func normalized(_ name: String) -> String {
        let value = name
            .uppercased()
            .replacingOccurrences(of: "-", with: " ")
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if value.contains("RACING BULLS")
            || value.contains("VISA CASH APP RB")
            || value.contains("VCARB")
            || value == "RB" {
            return "RACING BULLS"
        }

        if value.contains("MCLAREN") { return "MCLAREN" }
        if value.contains("MERCEDES") { return "MERCEDES" }
        if value.contains("RED BULL") { return "RED BULL" }
        if value.contains("FERRARI") { return "FERRARI" }
        if value.contains("ASTON") && value.contains("MARTIN") { return "ASTON MARTIN" }
        if value.contains("WILLIAMS") { return "WILLIAMS" }
        if value.contains("ALPINE") { return "ALPINE" }
        if value.contains("HAAS") { return "HAAS" }
        if value.contains("AUDI") || value.contains("SAUBER") { return "AUDI" }
        if value.contains("CADILLAC") { return "CADILLAC" }

        return value
    }

    static func displayName(_ name: String) -> String {
        let normalizedName = normalized(name)

        // Do not render placeholder occupants from the extraction.
        // The physical garage remains visible (and keeps its number), but no
        // "UNKNOWN" / empty team label is drawn inside the cell.
        if normalizedName.isEmpty
            || normalizedName == "UNKNOWN"
            || normalizedName == "N/A"
            || normalizedName == "NONE"
            || normalizedName == "NULL" {
            return ""
        }

        switch normalizedName {
        case "MCLAREN": return "McLAREN"
        case "ASTON MARTIN": return "ASTON MARTIN"
        case "RACING BULLS": return "RACING BULLS"
        case "RED BULL": return "RED BULL"
        default: return normalizedName
        }
    }

    static func isF1Team(_ name: String) -> Bool {
        switch normalized(name) {
        case "MCLAREN",
             "MERCEDES",
             "RED BULL",
             "FERRARI",
             "WILLIAMS",
             "RACING BULLS",
             "ASTON MARTIN",
             "HAAS",
             "AUDI",
             "ALPINE",
             "CADILLAC":
            return true
        default:
            return false
        }
    }
}

// ============================================================
// MARK: - B-SPLINE
// ============================================================

enum BSplineEvaluator {
    static func point(
        u: Double,
        degree: Int,
        knots: [Double],
        controlPoints: [CGPoint]
    ) -> CGPoint? {
        let p = degree
        let n = controlPoints.count - 1

        guard p >= 1 else { return controlPoints.first }
        guard controlPoints.count > p else { return nil }
        guard knots.count >= controlPoints.count + p + 1 else { return nil }

        let uMin = knots[p]
        let uMax = knots[n + 1]
        let clampedU = min(max(u, uMin), uMax)

        let k: Int

        if clampedU >= uMax {
            k = n
        } else {
            var span = p
            for i in p...n {
                if clampedU >= knots[i], clampedU < knots[i + 1] {
                    span = i
                    break
                }
            }
            k = span
        }

        var d: [CGPoint] = []

        for j in 0...p {
            let index = k - p + j
            guard controlPoints.indices.contains(index) else { return nil }
            d.append(controlPoints[index])
        }

        for r in 1...p {
            for j in stride(from: p, through: r, by: -1) {
                let i = k - p + j
                let denominator = knots[i + p - r + 1] - knots[i]

                let alpha: Double
                if abs(denominator) < 1e-12 {
                    alpha = 0
                } else {
                    alpha = (clampedU - knots[i]) / denominator
                }

                let previous = d[j - 1]
                let current = d[j]

                d[j] = CGPoint(
                    x: CGFloat(1.0 - alpha) * previous.x + CGFloat(alpha) * current.x,
                    y: CGFloat(1.0 - alpha) * previous.y + CGFloat(alpha) * current.y
                )
            }
        }

        return d[p]
    }

    static func sample(
        spline: CircuitSpline,
        samples: Int = 2500
    ) -> [CGPoint] {
        guard spline.controlX.count == spline.controlY.count,
              spline.controlX.count > spline.degree else {
            return []
        }

        let controlPoints: [CGPoint] = zip(spline.controlX, spline.controlY).map {
            CGPoint(x: CGFloat($0.0), y: CGFloat($0.1))
        }

        let p = spline.degree
        let n = controlPoints.count - 1

        guard spline.knots.indices.contains(p),
              spline.knots.indices.contains(n + 1) else {
            return []
        }

        let uMin = spline.knots[p]
        let uMax = spline.knots[n + 1]

        var result: [CGPoint] = []
        result.reserveCapacity(samples + 1)

        for i in 0...samples {
            let t = Double(i) / Double(samples)
            let u = uMin + t * (uMax - uMin)

            if let point = point(
                u: u,
                degree: spline.degree,
                knots: spline.knots,
                controlPoints: controlPoints
            ) {
                result.append(point)
            }
        }

        return result
    }
}

// ============================================================
// MARK: - DISPLAY TRANSFORM
// ============================================================

struct TrackDisplayTransform {
    let minX: CGFloat
    let minY: CGFloat
    let scale: CGFloat
    let offsetX: CGFloat
    let offsetY: CGFloat

    init?(
        referencePoints: [CGPoint],
        size: CGSize
    ) {
        guard referencePoints.count > 1,
              size.width > 0,
              size.height > 0 else {
            return nil
        }

        var minX = referencePoints[0].x, maxX = minX
        var minY = referencePoints[0].y, maxY = minY
        for point in referencePoints.dropFirst() {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        self.init(referenceBounds: CGRect(x: minX, y: minY,
            width: maxX - minX, height: maxY - minY), size: size)
    }

    /// Bounds are immutable for one circuit; resizing only refits this rectangle.
    init?(referenceBounds: CGRect, size: CGSize) {
        guard size.width > 0, size.height > 0, !referenceBounds.isNull else { return nil }
        let minX = referenceBounds.minX, minY = referenceBounds.minY
        let maxX = referenceBounds.maxX, maxY = referenceBounds.maxY
        let sourceWidth = maxX - minX
        let sourceHeight = maxY - minY

        guard sourceWidth > 0, sourceHeight > 0 else {
            return nil
        }

        let inset = CircuitDisplaySettings.overviewInset
        let availableWidth = max(size.width - inset * 2, 1)
        let availableHeight = max(size.height - inset * 2, 1)

        let scale = min(
            availableWidth / sourceWidth,
            availableHeight / sourceHeight
        )

        let displayedWidth = sourceWidth * scale
        let displayedHeight = sourceHeight * scale

        self.minX = minX
        self.minY = minY
        self.scale = scale
        self.offsetX = (size.width - displayedWidth) / 2

        // Overview : le circuit est centré verticalement et horizontalement
        // dans la première page de la vue. Le même transform continue ensuite
        // d'être utilisé par le zoom paddock.
        self.offsetY = (size.height - displayedHeight) / 2
    }

    func convert(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: offsetX + (point.x - minX) * scale,
            y: offsetY + (point.y - minY) * scale
        )
    }
}

// ============================================================
// MARK: - PRECOMPUTED OVERLAY GEOMETRY
// ============================================================

struct SectorOverlayGeometry: Identifiable {
    let id: String
    let name: String
    let points: [CGPoint]
    let labelPoint: CGPoint
    let labelNormal: CGVector
}

enum StraightModeOverlayKind: Equatable {
    case normal
    case lowDrag
}

struct StraightModeOverlayGeometry: Identifiable {
    let id: String
    let kind: StraightModeOverlayKind
    let points: [CGPoint]
    let outsideNormals: [CGVector]
}

struct MarkerOverlayGeometry: Identifiable {
    let id: String
    let label: String
    let source: CGPoint
    let lapFraction: CGFloat
    let outwardNormal: CGVector
    let tangent: CGVector
}

// ============================================================
// MARK: - TRACK GEOMETRY SAMPLER
// ============================================================
//
// This object is intentionally created only while loading the
// circuit. None of its O(n) nearest-point work is performed by
// Canvas during an animation frame.
// ============================================================

struct TrackGeometrySampler {
    let points: [CGPoint]
    let cumulativeLengths: [CGFloat]
    let totalLength: CGFloat
    let center: CGPoint

    init(points: [CGPoint]) {
        self.points = points

        var lengths: [CGFloat] = [0]
        lengths.reserveCapacity(max(points.count, 1))

        if points.count > 1 {
            for index in 1..<points.count {
                let dx = points[index].x - points[index - 1].x
                let dy = points[index].y - points[index - 1].y
                lengths.append(lengths[index - 1] + sqrt(dx * dx + dy * dy))
            }
        }

        cumulativeLengths = lengths
        totalLength = max(lengths.last ?? 0, 0.0001)

        var minX = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude
        var maxY = -CGFloat.greatestFiniteMagnitude

        for point in points {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }

        if points.isEmpty {
            minX = 0
            maxX = 0
            minY = 0
            maxY = 0
        }

        center = CGPoint(
            x: (minX + maxX) / 2,
            y: (minY + maxY) / 2
        )
    }

    func normalize(_ vector: CGVector) -> CGVector {
        let length = max(sqrt(vector.dx * vector.dx + vector.dy * vector.dy), 0.0001)
        return CGVector(dx: vector.dx / length, dy: vector.dy / length)
    }

    private func nearestSegment(to point: CGPoint) -> (index: Int, t: CGFloat, tangent: CGVector) {
        guard points.count >= 2 else {
            return (0, 0, CGVector(dx: 1, dy: 0))
        }

        var bestIndex = 0
        var bestT: CGFloat = 0
        var bestDistance = CGFloat.greatestFiniteMagnitude
        var bestTangent = CGVector(dx: 1, dy: 0)

        for index in 0..<(points.count - 1) {
            let a = points[index]
            let b = points[index + 1]

            let abX = b.x - a.x
            let abY = b.y - a.y
            let lengthSquared = abX * abX + abY * abY
            guard lengthSquared > 0.000001 else { continue }

            let apX = point.x - a.x
            let apY = point.y - a.y
            let t = min(max((apX * abX + apY * abY) / lengthSquared, 0), 1)

            let nearestX = a.x + abX * t
            let nearestY = a.y + abY * t
            let dx = nearestX - point.x
            let dy = nearestY - point.y
            let distance = dx * dx + dy * dy

            if distance < bestDistance {
                bestDistance = distance
                bestIndex = index
                bestT = t

                let length = sqrt(lengthSquared)
                bestTangent = CGVector(dx: abX / length, dy: abY / length)
            }
        }

        return (bestIndex, bestT, bestTangent)
    }

    /// Point de la piste le plus proche : position réelle d'un repère dont les données donnent seulement l'endroit du libellé.
    func nearestPoint(to point: CGPoint) -> CGPoint {
        guard points.count >= 2 else { return point }
        let s = nearestSegment(to: point)
        let a = points[s.index], b = points[s.index + 1]
        return CGPoint(x: a.x + (b.x - a.x) * s.t, y: a.y + (b.y - a.y) * s.t)
    }

    func nearestTangent(to point: CGPoint) -> CGVector {
        nearestSegment(to: point).tangent
    }

    func outwardNormal(at point: CGPoint) -> CGVector {
        let tangent = nearestTangent(to: point)
        var normal = CGVector(dx: -tangent.dy, dy: tangent.dx)

        let radial = CGVector(
            dx: point.x - center.x,
            dy: point.y - center.y
        )

        if normal.dx * radial.dx + normal.dy * radial.dy < 0 {
            normal = CGVector(dx: -normal.dx, dy: -normal.dy)
        }

        return normalize(normal)
    }

    func fraction(for source: CGPoint) -> CGFloat {
        guard points.count >= 2 else { return 0 }

        let nearest = nearestSegment(to: source)
        let index = min(nearest.index, cumulativeLengths.count - 1)

        let a = points[nearest.index]
        let b = points[min(nearest.index + 1, points.count - 1)]
        let dx = b.x - a.x
        let dy = b.y - a.y
        let segmentLength = sqrt(dx * dx + dy * dy)

        let distance = cumulativeLengths[index] + nearest.t * segmentLength
        return min(max(distance / totalLength, 0), 1)
    }

    func point(at fraction: CGFloat) -> CGPoint {
        guard points.count >= 2 else {
            return points.first ?? .zero
        }

        let target = min(max(fraction, 0), 1) * totalLength

        // Binary search instead of scanning all ~2500 points.
        var low = 0
        var high = cumulativeLengths.count - 1

        while low < high {
            let mid = (low + high) / 2
            if cumulativeLengths[mid] < target {
                low = mid + 1
            } else {
                high = mid
            }
        }

        let upper = max(1, min(low, cumulativeLengths.count - 1))
        let lower = upper - 1

        let startLength = cumulativeLengths[lower]
        let endLength = cumulativeLengths[upper]
        let segmentLength = max(endLength - startLength, 0.0001)
        let t = min(max((target - startLength) / segmentLength, 0), 1)

        let a = points[lower]
        let b = points[upper]

        return CGPoint(
            x: a.x + (b.x - a.x) * t,
            y: a.y + (b.y - a.y) * t
        )
    }

    func midpointFraction(start: CGFloat, end: CGFloat) -> CGFloat {
        if end >= start {
            return (start + end) / 2
        }

        let wrappedLength = (1 - start) + end
        return (start + wrappedLength / 2).truncatingRemainder(dividingBy: 1)
    }

    /// Returns the original 2500-point track samples contained in a range,
    /// plus exact interpolated start/end points. This is both faster and more
    /// faithful than re-sampling the same spline during every Canvas frame.
    func segmentPoints(
        from startFraction: CGFloat,
        to endFraction: CGFloat
    ) -> [CGPoint] {
        guard points.count >= 2 else { return points }

        let start = min(max(startFraction, 0), 1)
        let end = min(max(endFraction, 0), 1)

        var result: [CGPoint] = []
        result.reserveCapacity(points.count / 3 + 4)
        result.append(point(at: start))

        if end >= start {
            for index in points.indices {
                let fraction = cumulativeLengths[index] / totalLength
                if fraction > start + 0.0000001,
                   fraction < end - 0.0000001 {
                    result.append(points[index])
                }
            }
        } else {
            for index in points.indices {
                let fraction = cumulativeLengths[index] / totalLength
                if fraction > start + 0.0000001 {
                    result.append(points[index])
                }
            }

            for index in points.indices {
                let fraction = cumulativeLengths[index] / totalLength
                if fraction < end - 0.0000001 {
                    result.append(points[index])
                }
            }
        }

        result.append(point(at: end))

        // Remove accidental adjacent duplicates at boundaries.
        var deduplicated: [CGPoint] = []
        deduplicated.reserveCapacity(result.count)

        for point in result {
            if let last = deduplicated.last {
                let dx = point.x - last.x
                let dy = point.y - last.y
                if dx * dx + dy * dy < 0.000001 {
                    continue
                }
            }
            deduplicated.append(point)
        }

        return deduplicated
    }

    /// Calculates the outward normal once for every point of a Straight Mode
    /// zone. The side is kept continuous through bends so it cannot flip.
    func outsideNormals(for segmentPoints: [CGPoint]) -> [CGVector] {
        guard segmentPoints.count >= 2 else {
            return segmentPoints.map { _ in CGVector(dx: 0, dy: -1) }
        }

        var normals: [CGVector] = []
        normals.reserveCapacity(segmentPoints.count)

        var previousNormal: CGVector?

        for index in segmentPoints.indices {
            let previous = segmentPoints[max(index - 1, 0)]
            let next = segmentPoints[min(index + 1, segmentPoints.count - 1)]

            let tangent = normalize(
                CGVector(
                    dx: next.x - previous.x,
                    dy: next.y - previous.y
                )
            )

            var normal = normalize(
                CGVector(dx: -tangent.dy, dy: tangent.dx)
            )

            if let previousNormal {
                let continuityDot =
                    normal.dx * previousNormal.dx
                    + normal.dy * previousNormal.dy

                if continuityDot < 0 {
                    normal = CGVector(dx: -normal.dx, dy: -normal.dy)
                }
            } else {
                let point = segmentPoints[index]
                let radial = CGVector(
                    dx: point.x - center.x,
                    dy: point.y - center.y
                )

                if normal.dx * radial.dx + normal.dy * radial.dy < 0 {
                    normal = CGVector(dx: -normal.dx, dy: -normal.dy)
                }
            }

            previousNormal = normal
            normals.append(normal)
        }

        return normals
    }
}

// ============================================================
// MARK: - FACILITY GEOMETRY
// ============================================================

enum FacilityGeometryHelper {
    struct LocalAxes {
        let center: CGPoint
        let tangent: CGVector
        let normal: CGVector
        let minTangent: CGFloat
        let maxTangent: CGFloat
        let minNormal: CGFloat
        let maxNormal: CGFloat

        var width: CGFloat { maxTangent - minTangent }
        var depth: CGFloat { maxNormal - minNormal }
    }

    static func points(from polygon: [[Double]]) -> [CGPoint] {
        polygon.compactMap {
            guard $0.count >= 2 else { return nil }
            return CGPoint(x: CGFloat($0[0]), y: CGFloat($0[1]))
        }
    }

    static func polygon(
        _ polygon: [[Double]],
        translatedBy offset: CGSize
    ) -> [[Double]] {
        polygon.map {
            guard $0.count >= 2 else { return $0 }
            return [
                $0[0] + Double(offset.width),
                $0[1] + Double(offset.height)
            ]
        }
    }

    static func translated(_ point: CGPoint, by offset: CGSize) -> CGPoint {
        CGPoint(
            x: point.x + offset.width,
            y: point.y + offset.height
        )
    }

    static func polygonCenter(_ polygon: [[Double]]) -> CGPoint {
        let valid = points(from: polygon)
        guard !valid.isEmpty else { return .zero }

        return CGPoint(
            x: valid.map(\.x).reduce(0, +) / CGFloat(valid.count),
            y: valid.map(\.y).reduce(0, +) / CGFloat(valid.count)
        )
    }

    static func center(of geometry: FacilityGeometry) -> CGPoint {
        if let center = geometry.center {
            return CGPoint(x: CGFloat(center.x), y: CGFloat(center.y))
        }
        return polygonCenter(geometry.polygon)
    }

    static func polygonWidth(_ polygon: [[Double]]) -> CGFloat {
        let valid = points(from: polygon)
        guard valid.count >= 2 else { return 1 }

        var maximum: CGFloat = 0

        for i in 0..<valid.count {
            for j in (i + 1)..<valid.count {
                let dx = valid[i].x - valid[j].x
                let dy = valid[i].y - valid[j].y
                maximum = max(maximum, sqrt(dx * dx + dy * dy))
            }
        }

        return maximum
    }

    static func nearestPoint(
        on polyline: [CGPoint],
        to point: CGPoint
    ) -> CGPoint? {
        guard polyline.count >= 2 else { return polyline.first }

        var bestPoint: CGPoint?
        var bestDistanceSquared = CGFloat.greatestFiniteMagnitude

        for index in 0..<(polyline.count - 1) {
            let a = polyline[index]
            let b = polyline[index + 1]

            let abX = b.x - a.x
            let abY = b.y - a.y
            let lengthSquared = abX * abX + abY * abY

            let t: CGFloat
            if lengthSquared < 0.000001 {
                t = 0
            } else {
                let apX = point.x - a.x
                let apY = point.y - a.y
                t = min(max((apX * abX + apY * abY) / lengthSquared, 0), 1)
            }

            let candidate = CGPoint(
                x: a.x + abX * t,
                y: a.y + abY * t
            )

            let dx = candidate.x - point.x
            let dy = candidate.y - point.y
            let distanceSquared = dx * dx + dy * dy

            if distanceSquared < bestDistanceSquared {
                bestDistanceSquared = distanceSquared
                bestPoint = candidate
            }
        }

        return bestPoint
    }

    /// Polygon vertices are sampled along curved edges: the longest single
    /// edge can be the transverse end cap. Use the longitudinal distribution.
    private static func longitudinalAxis(of points: [CGPoint]) -> CGVector? {
        guard points.count >= 2 else { return nil }
        let cx = points.map(\.x).reduce(0, +) / CGFloat(points.count)
        let cy = points.map(\.y).reduce(0, +) / CGFloat(points.count)
        var xx: CGFloat = 0, xy: CGFloat = 0, yy: CGFloat = 0
        for p in points {
            let x = p.x - cx, y = p.y - cy
            xx += x * x; xy += x * y; yy += y * y
        }
        guard xx + yy > 0.000001 else { return nil }
        let angle = 0.5 * atan2(2 * xy, xx - yy)
        return CGVector(dx: cos(angle), dy: sin(angle))
    }

    static func ribbonTangent(_ geometry: FacilityGeometry, near point: CGPoint? = nil) -> CGVector? {
        let line = points(from: geometry.centerline ?? [])
        guard line.count >= 2 else { return nil }
        let a: CGPoint, b: CGPoint
        if let point {
            let index = line.indices.min {
                hypot(line[$0].x - point.x, line[$0].y - point.y)
                    < hypot(line[$1].x - point.x, line[$1].y - point.y)
            } ?? 0
            a = line[max(0, index - 1)]; b = line[min(line.count - 1, index + 1)]
        } else {
            a = line[0]; b = line[line.count - 1]
        }
        let length = hypot(b.x - a.x, b.y - a.y)
        guard length > 0.000001 else { return nil }
        return CGVector(dx: (b.x - a.x) / length, dy: (b.y - a.y) / length)
    }

    static func localAxes(
        buildingPolygon: [[Double]],
        pitLane: [CGPoint],
        preferredTangent: CGVector? = nil
    ) -> LocalAxes? {
        let buildingPoints = points(from: buildingPolygon)

        guard buildingPoints.count >= 3,
              let tangent = preferredTangent ?? longitudinalAxis(of: buildingPoints) else {
            return nil
        }

        let center = CGPoint(
            x: buildingPoints.map(\.x).reduce(0, +) / CGFloat(buildingPoints.count),
            y: buildingPoints.map(\.y).reduce(0, +) / CGFloat(buildingPoints.count)
        )

        var normal = CGVector(dx: -tangent.dy, dy: tangent.dx)

        if let nearestLane = nearestPoint(on: pitLane, to: center) {
            let dx = nearestLane.x - center.x
            let dy = nearestLane.y - center.y
            let dot = dx * normal.dx + dy * normal.dy

            if dot < 0 {
                normal = CGVector(dx: -normal.dx, dy: -normal.dy)
            }
        }

        func projectTangent(_ point: CGPoint) -> CGFloat {
            let dx = point.x - center.x
            let dy = point.y - center.y
            return dx * tangent.dx + dy * tangent.dy
        }

        func projectNormal(_ point: CGPoint) -> CGFloat {
            let dx = point.x - center.x
            let dy = point.y - center.y
            return dx * normal.dx + dy * normal.dy
        }

        let tangentValues = buildingPoints.map(projectTangent)
        let normalValues = buildingPoints.map(projectNormal)

        guard let minTangent = tangentValues.min(),
              let maxTangent = tangentValues.max(),
              let minNormal = normalValues.min(),
              let maxNormal = normalValues.max() else {
            return nil
        }

        return LocalAxes(
            center: center,
            tangent: tangent,
            normal: normal,
            minTangent: minTangent,
            maxTangent: maxTangent,
            minNormal: minNormal,
            maxNormal: maxNormal
        )
    }

    static func tangentProjection(_ point: CGPoint, axes: LocalAxes) -> CGFloat {
        let dx = point.x - axes.center.x
        let dy = point.y - axes.center.y
        return dx * axes.tangent.dx + dy * axes.tangent.dy
    }

    static func normalProjection(_ point: CGPoint, axes: LocalAxes) -> CGFloat {
        let dx = point.x - axes.center.x
        let dy = point.y - axes.center.y
        return dx * axes.normal.dx + dy * axes.normal.dy
    }

    static func nearestPitLaneNormal(
        pitLane: [CGPoint],
        axes: LocalAxes,
        tangentMin: CGFloat,
        tangentMax: CGFloat,
        minimumNormal: CGFloat
    ) -> CGFloat? {
        guard pitLane.count >= 2 else { return nil }

        var bestNormal = CGFloat.greatestFiniteMagnitude

        for index in 0..<(pitLane.count - 1) {
            let a = pitLane[index]
            let b = pitLane[index + 1]

            let tangentA = tangentProjection(a, axes: axes)
            let tangentB = tangentProjection(b, axes: axes)
            let normalA = normalProjection(a, axes: axes)
            let normalB = normalProjection(b, axes: axes)

            let segmentMinTangent = min(tangentA, tangentB)
            let segmentMaxTangent = max(tangentA, tangentB)

            guard segmentMaxTangent >= tangentMin,
                  segmentMinTangent <= tangentMax else {
                continue
            }

            let deltaTangent = tangentB - tangentA

            if abs(deltaTangent) < 0.000001 {
                if tangentA >= tangentMin, tangentA <= tangentMax {
                    if normalA > minimumNormal { bestNormal = min(bestNormal, normalA) }
                    if normalB > minimumNormal { bestNormal = min(bestNormal, normalB) }
                }
                continue
            }

            let sAtMin = (tangentMin - tangentA) / deltaTangent
            let sAtMax = (tangentMax - tangentA) / deltaTangent

            let intervalStart = max(0, min(sAtMin, sAtMax))
            let intervalEnd = min(1, max(sAtMin, sAtMax))

            guard intervalStart <= intervalEnd else { continue }

            let normalAtStart = normalA + (normalB - normalA) * intervalStart
            let normalAtEnd = normalA + (normalB - normalA) * intervalEnd

            if normalAtStart > minimumNormal { bestNormal = min(bestNormal, normalAtStart) }
            if normalAtEnd > minimumNormal { bestNormal = min(bestNormal, normalAtEnd) }
        }

        guard bestNormal < CGFloat.greatestFiniteMagnitude else { return nil }
        return bestNormal
    }

    static func paddockDisplayOffset(
        facilities: PitFacilities,
        pitLane: [CGPoint]
    ) -> CGSize {
        // Toutes les installations sont déjà recalées ensemble par Python.
        // Un déplacement du seul bâtiment détruit l'alignement validé dans le PDF.
        return .zero
    }

    static func pitstopDisplayPolygon(
        zone: PitstopZone,
        facilities: PitFacilities,
        pitLane: [CGPoint],
        buildingDisplayOffset: CGSize,
        pitLaneHalfWidthSource: CGFloat,
        pitstopHalfStrokeSource: CGFloat,
        safetySource: CGFloat,
        sideInsetSource: CGFloat
    ) -> [[Double]]? {
        // Conserver les limites et les courbes du JSON, y compris les garages
        // partagés et les numéros alphanumériques. Ne pas reconstruire un box
        // depuis garageNumbers : un numéro partagé peut appartenir à deux équipes.
        guard let polygon = zone.geometry?.polygon,
              points(from: polygon).count >= 3 else { return nil }
        return polygon
    }
}

// ============================================================
// MARK: - GARAGE GROUP
// ============================================================

struct GarageGroup {
    let id: String
    let occupant: String
    let garages: [GarageSegment]

    /// Bounding rectangle in the garage local axes. It is used only for
    /// label sizing/placement. Rendering itself uses each exact garage polygon
    /// so L-shaped groups and depth-split garages never overwrite each other.
    let polygon: [[Double]]
}

enum GarageGroupBuilder {
    static func makeGroups(
        garages: [GarageSegment],
        building: F1Garages,
        pitLane: [CGPoint]
    ) -> [GarageGroup] {
        guard let axes = FacilityGeometryHelper.localAxes(
            buildingPolygon: building.geometry.polygon,
            pitLane: pitLane
        ) else {
            return []
        }

        func projectTangent(_ point: CGPoint) -> CGFloat {
            FacilityGeometryHelper.tangentProjection(point, axes: axes)
        }

        func projectNormal(_ point: CGPoint) -> CGFloat {
            FacilityGeometryHelper.normalProjection(point, axes: axes)
        }

        func garagePoints(_ garage: GarageSegment) -> [CGPoint] {
            guard let geometry = garage.geometry else { return [] }
            return FacilityGeometryHelper.points(from: geometry.polygon)
        }

        func tangentBounds(_ garage: GarageSegment) -> (min: CGFloat, max: CGFloat)? {
            let values = garagePoints(garage).map(projectTangent)
            guard let minValue = values.min(),
                  let maxValue = values.max() else {
                return nil
            }
            return (minValue, maxValue)
        }

        func tangentCenter(_ garage: GarageSegment) -> CGFloat {
            guard let geometry = garage.geometry else { return 0 }
            return projectTangent(FacilityGeometryHelper.center(of: geometry))
        }

        let validGarages = garages.filter { $0.geometry != nil }

        // Group by occupant first. This is important for depth-split slots:
        // garage 9 can contain Mercedes on one half and McLaren on the other.
        // Sorting the whole table only by longitudinal position would interleave
        // those two segments and incorrectly break both team groups.
        let byOccupant = Dictionary(grouping: validGarages) {
            TeamNameHelper.normalized($0.occupant ?? "UNKNOWN")
        }

        var rawRuns: [(occupant: String, garages: [GarageSegment], minTangent: CGFloat)] = []

        for occupantKey in byOccupant.keys.sorted() {
            guard let occupantGarages = byOccupant[occupantKey],
                  !occupantGarages.isEmpty else {
                continue
            }

            let sorted = occupantGarages.sorted { lhs, rhs in
                lhs.index == rhs.index ? tangentCenter(lhs) < tangentCenter(rhs) : lhs.index < rhs.index
            }

            var runs: [[GarageSegment]] = []

            for garage in sorted {
                guard let previous = runs.last?.last else {
                    runs.append([garage])
                    continue
                }

                let isContiguous: Bool

                // Two occupants may share a numeric number, and a team can
                // appear on both sides of another occupant. Physical adjacency
                // must not merge those separate blocks (Monaco FIA/FOM).
                let lower = min(previous.index, garage.index), upper = max(previous.index, garage.index)
                // Un index manquant peut être une cellule sans numéro. Elle ne
                // divise pas l'écurie en deux labels ; une autre attribution oui.
                isContiguous = !validGarages.contains { other in
                    other.index > lower && other.index < upper
                        && TeamNameHelper.normalized(other.occupant ?? "UNKNOWN") != occupantKey
                        && !TeamNameHelper.displayName(other.occupant ?? "").isEmpty
                }

                if isContiguous {
                    runs[runs.count - 1].append(garage)
                } else {
                    runs.append([garage])
                }
            }

            for run in runs where !run.isEmpty {
                let minTangent = run
                    .compactMap(tangentBounds)
                    .map(\.min)
                    .min() ?? 0

                rawRuns.append((
                    occupant: run.first?.occupant ?? occupantKey,
                    garages: run,
                    minTangent: minTangent
                ))
            }
        }

        // Keep labels/rendering in physical paddock order.
        rawRuns.sort { $0.minTangent < $1.minTangent }

        return rawRuns.enumerated().compactMap { groupIndex, item in
            let allPoints = item.garages.flatMap(garagePoints)
            guard !allPoints.isEmpty else { return nil }

            let tangentValues = allPoints.map(projectTangent)
            let normalValues = allPoints.map(projectNormal)

            guard let minTangent = tangentValues.min(),
                  let maxTangent = tangentValues.max(),
                  let minNormal = normalValues.min(),
                  let maxNormal = normalValues.max() else {
                return nil
            }

            func worldPoint(tangent: CGFloat, normal: CGFloat) -> [Double] {
                let point = CGPoint(
                    x: axes.center.x
                        + axes.tangent.dx * tangent
                        + axes.normal.dx * normal,
                    y: axes.center.y
                        + axes.tangent.dy * tangent
                        + axes.normal.dy * normal
                )

                return [Double(point.x), Double(point.y)]
            }

            let labelBoundsPolygon = [
                worldPoint(tangent: minTangent, normal: minNormal),
                worldPoint(tangent: maxTangent, normal: minNormal),
                worldPoint(tangent: maxTangent, normal: maxNormal),
                worldPoint(tangent: minTangent, normal: maxNormal)
            ]

            return GarageGroup(
                id: "\(TeamNameHelper.normalized(item.occupant))-\(groupIndex)",
                occupant: item.occupant,
                garages: item.garages,
                polygon: labelBoundsPolygon
            )
        }
    }
}

// ============================================================
// MARK: - PADDOCK ZOOM
// ============================================================

/// Circuit-space measurements, prepared once and shared by all viewport sizes.
struct PaddockZoomSource {
    let displayCenter: CGPoint
    let sourceWidth: CGFloat
    let garageCount: Int
    let targetRotation: CGFloat

    init?(trackPoints: [CGPoint], pitLanePoints: [CGPoint], building: F1Garages,
          garageCount: Int, buildingDisplayOffset: CGSize) {
        let originalCenter = FacilityGeometryHelper.center(of: building.geometry)

        let displayCenter = CGPoint(
            x: originalCenter.x + buildingDisplayOffset.width,
            y: originalCenter.y + buildingDisplayOffset.height
        )

        // Les anciens JSON peuvent inverser widthPixels/depthPixels selon
        // l'ordre des sommets. Mesurer la longueur réelle, pas le premier bord.
        guard let rowAxes = FacilityGeometryHelper.localAxes(
            buildingPolygon: building.geometry.polygon, pitLane: pitLanePoints,
            preferredTangent: FacilityGeometryHelper.ribbonTangent(building.geometry)
        ) else { return nil }
        let sourceWidth = rowAxes.maxTangent - rowAxes.minTangent

        // ------------------------------------------------------------
        // FINAL ORIENTATION
        // ------------------------------------------------------------
        // Making the garage axis horizontal has TWO valid solutions, 180°
        // apart. We must therefore also decide which side is "down".
        //
        // localAxes() orients its normal toward the pit lane. We rotate the
        // garage tangent onto the horizontal axis, then choose between the two
        // possible horizontal orientations so that this pit-lane normal points
        // toward +Y on screen (i.e. below the garages). No circuit-specific
        // name or hard-coded 180° correction is used.
        //
        // If a pit lane is unavailable, the main track is used as the
        // reference side instead.

        let sideReference =
            pitLanePoints.count >= 2
            ? pitLanePoints
            : trackPoints

        let shiftedBuildingPolygon =
            FacilityGeometryHelper.polygon(
                building.geometry.polygon,
                translatedBy: buildingDisplayOffset
            )

        func normalizedAngle(_ angle: CGFloat) -> CGFloat {
            let twoPi = CGFloat.pi * 2
            var result = angle.truncatingRemainder(dividingBy: twoPi)

            if result > .pi {
                result -= twoPi
            } else if result < -.pi {
                result += twoPi
            }

            return result
        }

        let targetRotation: CGFloat

        if let axes = FacilityGeometryHelper.localAxes(
            buildingPolygon: shiftedBuildingPolygon,
            pitLane: sideReference,
            preferredTangent: FacilityGeometryHelper.ribbonTangent(building.geometry)
        ) {
            // First solution: longitudinal garage axis -> horizontal.
            let garageAxisAngle = atan2(
                axes.tangent.dy,
                axes.tangent.dx
            )

            var rotation = -garageAxisAngle

            // Determine where the normal pointing TOWARD the pit lane ends up
            // after that rotation. In UIKit/SwiftUI screen coordinates +Y is
            // downward, so a positive Y component is exactly what we want.
            let cosine = cos(rotation)
            let sine = sin(rotation)

            let rotatedPitLaneNormalY =
                axes.normal.dx * sine
                + axes.normal.dy * cosine

            // Wrong side? Use the other valid horizontal orientation.
            if rotatedPitLaneNormalY < 0 {
                rotation += .pi
            }

            targetRotation = normalizedAngle(rotation)

        } else {
            // Defensive fallback if the FIA facility geometry is incomplete.
            // This still makes the garage horizontal, but cannot resolve the
            // 180° side ambiguity without a usable track/pit-lane reference.
            let rawBuildingAngle = CGFloat(
                building.geometry.rotationRadians ?? 0
            )

            targetRotation = normalizedAngle(-rawBuildingAngle)
        }


        self.displayCenter = displayCenter
        self.sourceWidth = sourceWidth
        self.garageCount = max(garageCount, 1)
        self.targetRotation = targetRotation
    }

    func metrics(base: TrackDisplayTransform, size: CGSize) -> PaddockZoomMetrics {
        let baseCenter = base.convert(displayCenter)
        let averageGarageScreenWidth = sourceWidth / CGFloat(garageCount) * base.scale
        let desiredGarageWidth = min(max(size.width / 7, 46), 64)
        let targetScale = min(max(desiredGarageWidth / max(averageGarageScreenWidth, 0.1), 5), 24)
        let desiredCenter = CGPoint(x: size.width / 2, y: size.height * 0.27)
        let targetOffset = CGSize(width: desiredCenter.x - baseCenter.x * targetScale,
            height: desiredCenter.y - baseCenter.y * targetScale)
        let finalBuildingWidth = sourceWidth * base.scale * targetScale
        return PaddockZoomMetrics(targetScale: targetScale, targetOffset: targetOffset,
            targetRotation: targetRotation,
            maxPanX: max(0, (finalBuildingWidth - size.width * 0.80) / 2 + 36))
    }
}

struct PaddockZoomMetrics {
    let targetScale: CGFloat
    let targetOffset: CGSize
    let targetRotation: CGFloat
    let maxPanX: CGFloat

    static func make(trackPoints: [CGPoint], pitLanePoints: [CGPoint], building: F1Garages,
                     garageCount: Int, size: CGSize, buildingDisplayOffset: CGSize) -> PaddockZoomMetrics? {
        guard let base = TrackDisplayTransform(referencePoints: trackPoints, size: size),
              let source = PaddockZoomSource(trackPoints: trackPoints, pitLanePoints: pitLanePoints,
                building: building, garageCount: garageCount, buildingDisplayOffset: buildingDisplayOffset)
        else { return nil }
        return source.metrics(base: base, size: size)
    }
}

// ============================================================
// MARK: - ANIMATION VALUES
// ============================================================

struct CircuitSceneAnimationValues: VectorArithmetic {
    var track: Double
    var pitLane: Double
    var paddock: Double
    var zoom: Double
    var panX: Double
    var garages: Double
    var pitstops: Double

    var sectors: Double
    var straightMode: Double
    var controlLine: Double
    var corners: Double
    var speedTrap: Double
    var overtake: Double

    static var zero: CircuitSceneAnimationValues {
        CircuitSceneAnimationValues(
            track: 0,
            pitLane: 0,
            paddock: 0,
            zoom: 0,
            panX: 0,
            garages: 0,
            pitstops: 0,
            sectors: 0,
            straightMode: 0,
            controlLine: 0,
            corners: 0,
            speedTrap: 0,
            overtake: 0
        )
    }

    static func + (lhs: Self, rhs: Self) -> Self {
        Self(
            track: lhs.track + rhs.track,
            pitLane: lhs.pitLane + rhs.pitLane,
            paddock: lhs.paddock + rhs.paddock,
            zoom: lhs.zoom + rhs.zoom,
            panX: lhs.panX + rhs.panX,
            garages: lhs.garages + rhs.garages,
            pitstops: lhs.pitstops + rhs.pitstops,
            sectors: lhs.sectors + rhs.sectors,
            straightMode: lhs.straightMode + rhs.straightMode,
            controlLine: lhs.controlLine + rhs.controlLine,
            corners: lhs.corners + rhs.corners,
            speedTrap: lhs.speedTrap + rhs.speedTrap,
            overtake: lhs.overtake + rhs.overtake
        )
    }

    static func - (lhs: Self, rhs: Self) -> Self {
        Self(
            track: lhs.track - rhs.track,
            pitLane: lhs.pitLane - rhs.pitLane,
            paddock: lhs.paddock - rhs.paddock,
            zoom: lhs.zoom - rhs.zoom,
            panX: lhs.panX - rhs.panX,
            garages: lhs.garages - rhs.garages,
            pitstops: lhs.pitstops - rhs.pitstops,
            sectors: lhs.sectors - rhs.sectors,
            straightMode: lhs.straightMode - rhs.straightMode,
            controlLine: lhs.controlLine - rhs.controlLine,
            corners: lhs.corners - rhs.corners,
            speedTrap: lhs.speedTrap - rhs.speedTrap,
            overtake: lhs.overtake - rhs.overtake
        )
    }

    static func += (lhs: inout Self, rhs: Self) {
        lhs = lhs + rhs
    }

    static func -= (lhs: inout Self, rhs: Self) {
        lhs = lhs - rhs
    }

    mutating func scale(by rhs: Double) {
        track *= rhs
        pitLane *= rhs
        paddock *= rhs
        zoom *= rhs
        panX *= rhs
        garages *= rhs
        pitstops *= rhs
        sectors *= rhs
        straightMode *= rhs
        controlLine *= rhs
        corners *= rhs
        speedTrap *= rhs
        overtake *= rhs
    }

    var magnitudeSquared: Double {
        track * track
        + pitLane * pitLane
        + paddock * paddock
        + zoom * zoom
        + panX * panX
        + garages * garages
        + pitstops * pitstops
        + sectors * sectors
        + straightMode * straightMode
        + controlLine * controlLine
        + corners * corners
        + speedTrap * speedTrap
        + overtake * overtake
    }
}

// ============================================================
// MARK: - LABEL PLACER
// ============================================================

struct OverlayLabelPlacer {
    var occupied: [CGRect] = []
    let screenBounds: CGRect
    let margin: CGFloat = 10

    mutating func reserve(_ rect: CGRect) {
        occupied.append(rect.insetBy(dx: -4, dy: -4))
    }

    mutating func place(
        anchor: CGPoint,
        primaryDirection: CGVector,
        labelSize: CGSize,
        preferredDistance: CGFloat
    ) -> CGPoint {
        let normal = normalize(primaryDirection)
        let side = CGVector(dx: -normal.dy, dy: normal.dx)

        let directions: [CGVector] = [
            normal,
            combine(normal, side, 0.30),
            combine(normal, side, -0.30),
            combine(normal, side, 0.60),
            combine(normal, side, -0.60),
            side,
            CGVector(dx: -side.dx, dy: -side.dy),
            CGVector(dx: -normal.dx, dy: -normal.dy)
        ]

        let distances: [CGFloat] = [
            preferredDistance,
            preferredDistance + 12,
            preferredDistance + 24,
            preferredDistance + 36
        ]

        for direction in directions {
            let d = normalize(direction)

            for distance in distances {
                var center = CGPoint(
                    x: anchor.x + d.dx * distance,
                    y: anchor.y + d.dy * distance
                )

                center.x = min(
                    max(center.x, screenBounds.minX + margin + labelSize.width / 2),
                    screenBounds.maxX - margin - labelSize.width / 2
                )

                center.y = min(
                    max(center.y, screenBounds.minY + margin + labelSize.height / 2),
                    screenBounds.maxY - margin - labelSize.height / 2
                )

                let rect = CGRect(
                    x: center.x - labelSize.width / 2,
                    y: center.y - labelSize.height / 2,
                    width: labelSize.width,
                    height: labelSize.height
                )

                if occupied.allSatisfy({ !$0.intersects(rect) }) {
                    reserve(rect)
                    return center
                }
            }
        }

        let fallback = CGPoint(
            x: min(
                max(anchor.x + normal.dx * preferredDistance, screenBounds.minX + margin + labelSize.width / 2),
                screenBounds.maxX - margin - labelSize.width / 2
            ),
            y: min(
                max(anchor.y + normal.dy * preferredDistance, screenBounds.minY + margin + labelSize.height / 2),
                screenBounds.maxY - margin - labelSize.height / 2
            )
        )

        reserve(
            CGRect(
                x: fallback.x - labelSize.width / 2,
                y: fallback.y - labelSize.height / 2,
                width: labelSize.width,
                height: labelSize.height
            )
        )

        return fallback
    }

    private func normalize(_ v: CGVector) -> CGVector {
        let length = max(sqrt(v.dx * v.dx + v.dy * v.dy), 0.0001)
        return CGVector(dx: v.dx / length, dy: v.dy / length)
    }

    private func combine(_ a: CGVector, _ b: CGVector, _ factor: CGFloat) -> CGVector {
        CGVector(
            dx: a.dx + b.dx * factor,
            dy: a.dy + b.dy * factor
        )
    }
}

// ============================================================
// MARK: - PADDOCK HIT SHAPE
// ============================================================

struct TrackPolygonShape: Shape {
    let polygon: [[Double]]
    let trackReference: [CGPoint]

    func path(in rect: CGRect) -> Path {
        guard let transform = TrackDisplayTransform(
            referencePoints: trackReference,
            size: rect.size
        ) else {
            return Path()
        }

        let points = FacilityGeometryHelper.points(from: polygon)
        guard let first = points.first else { return Path() }

        var path = Path()
        path.move(to: transform.convert(first))

        for point in points.dropFirst() {
            path.addLine(to: transform.convert(point))
        }

        path.closeSubpath()
        return path
    }
}

// ============================================================
// MARK: - ZOOMABLE CIRCUIT CANVAS
// ============================================================

// One clock and one coordinate mapping for the track, cars and focus camera.
