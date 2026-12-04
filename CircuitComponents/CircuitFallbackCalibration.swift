// Calage de repli : tant que la séance n'a pas le sien, celui de l'année précédente, reporté sur le dessin FIA actuel.
import Foundation
import simd

@MainActor
enum CircuitFallbackCalibration {
    /// Tolérance du serveur (`register_outline`) : au-delà, le tracé a changé et le calage serait faux.
    static let maximumFitP95Meters = 3.0

    static func transform(session: CircuitSessionOption, circuit: FIACircuit, target: [SIMD2<Double>],
        trackLengthMeters: Double) async throws -> CircuitCalibrationRecord.Transform {
        let year = circuit.metadata.year
        // Une séance précédente du même week-end partage le même dessin : son calage s'applique tel quel.
        if let own = try? CircuitCalibrationLibrary.nearest(circuit: circuit, year: year, circuitKey: session.circuit_key),
           own.year == year, let transform = own.transform { return transform }
        let base = AppServerConfig.dataServerBaseURL
        _ = await CircuitFIASync.shared.synchronize(year: year - 1, base: base, includeMaps: false)
        CircuitCalibrationLibrary.invalidate()
        guard let record = try CircuitCalibrationLibrary.previous(year: year - 1, circuitKey: session.circuit_key),
              let old = record.transform else {
            throw CircuitLocationError.message("No \(year - 1) calibration for \(circuit.metadata.circuit).")
        }
        let data = try await CircuitFIASync.shared.circuitsData(year: year - 1, base: base)
        let drawings = try CircuitPerformanceDiagnostics.decode(FIACircuitCollection.self, from: data).circuits
        let name = CircuitIdentityResolver.normalized(record.metadata.circuit)
        guard let drawing = drawings.first(where: { CircuitIdentityResolver.normalized($0.metadata.circuit) == name })
                ?? drawings.first(where: { $0.metadata.event == record.metadata.event }) else {
            throw CircuitLocationError.message("No \(year - 1) drawing for \(circuit.metadata.circuit).")
        }
        let source = BSplineEvaluator.sample(spline: drawing.track.spline, samples: 1200)
            .map { SIMD2<Double>(Double($0.x), Double($0.y)) }
        let fit = await Task.detached(priority: .userInitiated) {
            CircuitOutlineFit.fit(source, onto: target)
        }.value
        let perimeter = CircuitOutlineFit.perimeter(target)
        guard let fit, perimeter > 0 else { throw CircuitLocationError.message("Outline fit impossible.") }
        let p95 = fit.p95 * trackLengthMeters / perimeter
        #if DEBUG
        print("[CircuitCalibration] \(year - 1) fallback session=\(session.id) fit p95=\(p95) m")
        #endif
        guard p95 <= maximumFitP95Meters else {
            throw CircuitLocationError.message("The \(year - 1) outline differs from this year's (p95 \(Int(p95)) m).")
        }
        return fit.chained(after: old)
    }
}

/// Similitude plane (rotation, échelle uniforme, translation) qui pose un tracé fermé sur un autre : ICP.
/// En nombres complexes : q = c·p + d.
nonisolated struct CircuitOutlineFit: Sendable {
    let c: SIMD2<Double>
    let d: SIMD2<Double>
    /// En unités du dessin cible.
    let p95: Double

    func apply(_ p: SIMD2<Double>) -> SIMD2<Double> { Self.multiply(c, p) + d }

    /// F1 → ancien dessin (`old`), puis ancien dessin → nouveau (cette similitude).
    func chained(after old: CircuitCalibrationRecord.Transform) -> CircuitCalibrationRecord.Transform {
        let m = old.matrix
        let first = Self.multiply(c, SIMD2(m[0][0], m[1][0]))
        let second = Self.multiply(c, SIMD2(m[0][1], m[1][1]))
        let shift = apply(SIMD2(old.translation[0], old.translation[1]))
        return .init(matrix: [[first.x, second.x], [first.y, second.y]], translation: [shift.x, shift.y])
    }

    static func perimeter(_ points: [SIMD2<Double>]) -> Double {
        points.indices.reduce(0) { $0 + simd_distance(points[$1], points[($1 + 1) % points.count]) }
    }

    static func fit(_ source: [SIMD2<Double>], onto target: [SIMD2<Double>]) -> CircuitOutlineFit? {
        guard source.count > 8, target.count > 8 else { return nil }
        func thin(_ points: [SIMD2<Double>], _ count: Int) -> [SIMD2<Double>] {
            let step = max(1, points.count / count)
            return stride(from: 0, to: points.count, by: step).map { points[$0] }
        }
        func centre(_ points: [SIMD2<Double>]) -> SIMD2<Double> { points.reduce(.zero, +) / Double(points.count) }
        let sourceCentre = centre(source), targetCentre = centre(target)
        func radius(_ points: [SIMD2<Double>], _ middle: SIMD2<Double>) -> Double {
            (points.reduce(0) { $0 + simd_distance_squared($1, middle) } / Double(points.count)).squareRoot()
        }
        let sourceRadius = radius(source, sourceCentre)
        guard sourceRadius > 0 else { return nil }
        let scale = radius(target, targetCentre) / sourceRadius

        // L'orientation entre deux dessins est inconnue : un départ tous les 5°.
        let coarseSource = thin(source, 150), coarseTarget = thin(target, 150)
        let starts = (0..<72).map { index -> CircuitOutlineFit in
            let angle = Double(index) * .pi / 36
            let c = scale * SIMD2(cos(angle), sin(angle))
            return refine(.init(c: c, d: targetCentre - multiply(c, sourceCentre), p95: .infinity),
                          coarseSource, coarseTarget, iterations: 8)
        }
        guard let best = starts.min(by: { $0.p95 < $1.p95 }) else { return nil }
        let result = refine(best, thin(source, 600), thin(target, 600), iterations: 30)
        return result.p95.isFinite ? result : nil
    }

    private static func multiply(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double> {
        SIMD2(a.x * b.x - a.y * b.y, a.x * b.y + a.y * b.x)
    }

    /// Point le plus proche sur un tracé fermé : segment, position sur le segment, distance au carré.
    private static func nearest(_ p: SIMD2<Double>, _ line: [SIMD2<Double>]) -> (index: Int, u: Double, d2: Double) {
        var best = (index: 0, u: 0.0, d2: Double.infinity)
        for index in line.indices {
            let a = line[index], edge = line[(index + 1) % line.count] - a
            let length = simd_length_squared(edge)
            let u = length > 0 ? min(1, max(0, simd_dot(p - a, edge) / length)) : 0
            let d2 = simd_distance_squared(p, a + edge * u)
            if d2 < best.d2 { best = (index, u, d2) }
        }
        return best
    }

    private static func refine(_ start: CircuitOutlineFit, _ source: [SIMD2<Double>], _ target: [SIMD2<Double>],
        iterations: Int) -> CircuitOutlineFit {
        var fit = start
        func point(_ line: [SIMD2<Double>], _ hit: (index: Int, u: Double, d2: Double)) -> SIMD2<Double> {
            let a = line[hit.index]
            return a + (line[(hit.index + 1) % line.count] - a) * hit.u
        }
        for _ in 0..<iterations {
            let moved = source.map { fit.apply($0) }
            var pairs: [(SIMD2<Double>, SIMD2<Double>)] = []
            var distances: [Double] = []
            // Dans les deux sens, sinon l'échelle peut s'effondrer sur une portion du tracé.
            for (index, p) in moved.enumerated() {
                let hit = nearest(p, target)
                pairs.append((source[index], point(target, hit))); distances.append(hit.d2)
            }
            for q in target {
                let hit = nearest(q, moved)
                pairs.append((point(source, hit), q)); distances.append(hit.d2)
            }
            let count = Double(pairs.count)
            let pc = pairs.reduce(SIMD2<Double>.zero) { $0 + $1.0 } / count
            let qc = pairs.reduce(SIMD2<Double>.zero) { $0 + $1.1 } / count
            var sum = SIMD2<Double>.zero
            var norm = 0.0
            for (p, q) in pairs {
                let dp = p - pc
                sum += multiply(SIMD2(dp.x, -dp.y), q - qc)
                norm += simd_length_squared(dp)
            }
            guard norm > 0 else { break }
            distances.sort()
            let c = sum / norm
            // p95 de la pose précédente : à une itération près, une fois convergé.
            fit = .init(c: c, d: qc - multiply(c, pc), p95: distances[Int(count * 0.95)].squareRoot())
        }
        return fit
    }
}
