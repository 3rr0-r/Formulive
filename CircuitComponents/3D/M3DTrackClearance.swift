//
//  M3DTrackClearance.swift
//  Rien de modélisé ne couvre la piste ni la voie des stands, sauf les passages couverts réels (tunnel de Monaco,
//  passerelle de Shanghai). Découpe les monuments au-dessus du couloir et construit le tunnel.
//

import Foundation
import simd

/// Couloir à dégager : segments de piste vus de dessus, chacun avec sa demi-largeur et la hauteur à partir de laquelle
/// une construction est permise (`.infinity` : rien au-dessus).
nonisolated struct M3DTrackCorridor: Sendable {
    struct Segment: Sendable {
        var a: SIMD2<Float>
        var b: SIMD2<Float>
        var halfWidth: Float
        var keepAbove: Float
    }
    private(set) var segments: [Segment]
    private var cells: [SIMD2<Int32>: [Int]] = [:]
    private static let cell: Float = 16

    init(segments: [Segment]) {
        self.segments = segments
        for (n, s) in segments.enumerated() {
            let low = simd_min(s.a, s.b) - s.halfWidth, high = simd_max(s.a, s.b) + s.halfWidth
            for x in Self.index(low.x)...Self.index(high.x) {
                for y in Self.index(low.y)...Self.index(high.y) { cells[SIMD2(x, y), default: []].append(n) }
            }
        }
    }
    private static func index(_ v: Float) -> Int32 { Int32(floor(v / cell)) }

    /// Le même couloir où l'on permet en plus tout ce qui est au-dessus de `height` (passerelle réelle d'un monument).
    func allowing(above height: Float) -> M3DTrackCorridor {
        M3DTrackCorridor(segments: segments.map { var s = $0; s.keepAbove = min(s.keepAbove, height); return s })
    }

    /// Segments dont le couloir peut toucher le disque (centre, rayon).
    func near(_ centre: SIMD2<Float>, radius: Float) -> [(segment: Segment, distance: Float)] {
        var found = Set<Int>()
        for x in Self.index(centre.x - radius)...Self.index(centre.x + radius) {
            for y in Self.index(centre.y - radius)...Self.index(centre.y + radius) { found.formUnion(cells[SIMD2(x, y)] ?? []) }
        }
        return found.compactMap { n in
            let s = segments[n], v = s.b - s.a
            let t = max(0, min(1, simd_dot(centre - s.a, v) / max(0.000001, simd_length_squared(v))))
            let distance = simd_length(centre - s.a - v * t)
            return distance <= s.halfWidth + radius ? (s, distance) : nil
        }
    }
}

nonisolated enum M3DTrackClearance {
    static let trackHalfWidth: Float = 7
    static let pitHalfWidth: Float = 4
    /// Hauteur libre sous le tunnel.
    static let tunnelClearance: Float = 6
    /// Passages couverts réels, en mètres le long du tracé.
    /// shortcut: bornes mesurées sur la spline FIA 2026 ; à revoir si le tracé change.
    static let tunnels: [String: ClosedRange<Float>] = ["Monaco": 1500...1885]
    /// Monuments qui enjambent réellement la piste : permis au-dessus de cette hauteur.
    static let spans: [String: Float] = ["shanghai_section_a_grandstand": 25]

    /// Segments de la piste (vue de dessus) ; ceux du tunnel permettent ce qui passe au-dessus.
    static func corridor(track: [SIMD2<Float>], pit: [SIMD2<Float>], tunnel: ClosedRange<Float>?) -> M3DTrackCorridor {
        var segments: [M3DTrackCorridor.Segment] = [], along: Float = 0
        for i in track.indices.dropFirst() {
            let length = simd_distance(track[i - 1], track[i])
            let covered = tunnel?.contains(along + length / 2) == true
            segments.append(.init(a: track[i - 1], b: track[i], halfWidth: trackHalfWidth,
                                  keepAbove: covered ? tunnelClearance : .infinity))
            along += length
        }
        for i in pit.indices.dropFirst() {
            segments.append(.init(a: pit[i - 1], b: pit[i], halfWidth: pitHalfWidth, keepAbove: .infinity))
        }
        return M3DTrackCorridor(segments: segments)
    }

    struct Vertex: Sendable {
        var position: SIMD3<Float>
        var normal: SIMD3<Float>
        var wall: SIMD4<Float>
    }

    /// Triangles qui restent : ceux qui touchent le couloir sont subdivisés (arêtes de 2,5 m au plus), puis retirés
    /// s'ils sont dedans et trop bas. `height` : hauteur d'un point au-dessus du sol.
    static func cleared(_ a: Vertex, _ b: Vertex, _ c: Vertex, corridor: M3DTrackCorridor,
                        height: (SIMD3<Float>) -> Float, depth: Int = 0, keep: (Vertex, Vertex, Vertex) -> Void) {
        let heights = [height(a.position), height(b.position), height(c.position)]
        let edges = [simd_distance(a.position, b.position), simd_distance(b.position, c.position), simd_distance(c.position, a.position)]
        let longest = edges.max()!
        // Petit et sous la chaussée : invisible, on n'y touche pas. Une grande dalle, elle, peut dépasser en son milieu.
        if heights.max()! <= 0.3 && longest <= 2.5 { keep(a, b, c); return }
        let flat = [a, b, c].map { SIMD2($0.position.x, $0.position.z) }
        let centre = (flat[0] + flat[1] + flat[2]) / 3
        let radius = flat.map { simd_distance($0, centre) }.max()!
        let near = corridor.near(centre, radius: radius).filter { heights.min()! < $0.segment.keepAbove }
        if near.isEmpty { keep(a, b, c); return }
        if longest > 2.5, depth < 24 {
            func middle(_ p: Vertex, _ q: Vertex) -> Vertex {
                Vertex(position: (p.position + q.position) / 2, normal: simd_normalize(p.normal + q.normal + SIMD3(0, 0.000001, 0)),
                       wall: (p.wall + q.wall) / 2)
            }
            // On coupe la plus longue arête, en gardant le sens du triangle.
            let (p, q, r) = edges[0] == longest ? (a, b, c) : edges[1] == longest ? (b, c, a) : (c, a, b)
            let m = middle(p, q)
            cleared(p, m, r, corridor: corridor, height: height, depth: depth + 1, keep: keep)
            cleared(m, q, r, corridor: corridor, height: height, depth: depth + 1, keep: keep)
            return
        }
        let tall = (heights[0] + heights[1] + heights[2]) / 3
        if tall <= 0.3 || !near.contains(where: { $0.distance < $0.segment.halfWidth && tall < $0.segment.keepAbove }) { keep(a, b, c) }
    }

    /// Les murs des bâtiments ordinaires qui traversent un tunnel commencent au-dessus de lui (les quadrilatères restent entiers).
    static func raised(_ batch: M3DEnvironment.PreparedBatch, over corridor: M3DTrackCorridor,
                       terrain: M3DEnvironment.Terrain) -> M3DEnvironment.PreparedBatch {
        var positions = batch.positions, changed = false
        for k in stride(from: 0, to: batch.indices.count - 2, by: 3) {
            let ids = (0..<3).map { Int(batch.indices[k + $0]) * 3 }
            let flat = ids.map { SIMD2(batch.positions[$0], batch.positions[$0 + 2]) }
            let centre = (flat[0] + flat[1] + flat[2]) / 3
            let radius = flat.map { simd_distance($0, centre) }.max()!
            let inside = corridor.near(centre, radius: radius).contains { $0.segment.keepAbove.isFinite }
            if !inside { continue }
            for i in ids {
                let floor = terrain.height(east: batch.positions[i], north: -batch.positions[i + 2]) + tunnelClearance + 0.6
                if positions[i + 1] < floor { positions[i + 1] = floor; changed = true }
            }
        }
        guard changed else { return batch }
        return M3DEnvironment.PreparedBatch(name: batch.name, onTrack: batch.onTrack, positions: positions,
            normals: batch.normals, indices: batch.indices, parts: batch.parts)
    }

    /// Tunnel : dalle, paroi côté terre, piliers côté mer (sud-est) ; un volume tous les ~40 m pour qu'il s'efface par tronçons.
    static func tunnel(name: String, track: [SIMD2<Float>], range: ClosedRange<Float>,
                       terrain: M3DEnvironment.Terrain) -> M3DEnvironment.PreparedBatch? {
        var path: [SIMD2<Float>] = [], along: Float = 0
        for i in track.indices.dropFirst() {
            along += simd_distance(track[i - 1], track[i])
            if range.contains(along) { path.append(track[i]) }
        }
        guard path.count > 2 else { return nil }
        var positions: [Float] = [], normals: [Float] = [], indices: [UInt32] = []
        var paint: [UInt8] = [], parts: [M3DEnvironment.PreparedBatch.Part] = []
        /// Face visible du côté vers lequel pointe `outward`.
        func quad(_ p: [SIMD3<Float>], outward: SIMD3<Float>, _ colour: UInt8) {
            var corners = p
            var n = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
            if simd_dot(n, outward) < 0 { corners.reverse(); n = simd_cross(corners[1] - corners[0], corners[2] - corners[0]) }
            guard simd_length(n) > 0.0001 else { return }
            let unit = simd_normalize(n), first = UInt32(positions.count / 3)
            for v in corners { positions += [v.x, v.y, v.z]; normals += [unit.x, unit.y, unit.z]; paint.append(colour) }
            indices += [0, 1, 2, 0, 2, 3].map { first + $0 }
        }
        let inner = trackHalfWidth + 0.5, outer = inner + 1, roof = tunnelClearance, top = roof + 0.6
        // Un côté constant : celui dont la normale moyenne regarde le sud-est.
        let direction = path[path.count - 1] - path[0]
        let leftIsSea = simd_dot(SIMD2(direction.y, -direction.x), SIMD2(1, 1)) > 0
        var start = 0
        while start < path.count - 1 {
            let end = min(path.count - 1, start + 11)
            let offset = indices.count, firstVertex = positions.count / 3
            for i in start..<end {
                let a = path[i], b = path[i + 1]
                func side(_ index: Int) -> SIMD2<Float> {
                    let d = path[min(path.count - 1, index + 1)] - path[max(0, index - 1)]
                    return simd_normalize(SIMD2(d.y, -d.x))
                }
                let na = side(i), nb = side(i + 1)
                func point(_ p: SIMD2<Float>, _ n: SIMD2<Float>, _ across: Float, _ up: Float) -> SIMD3<Float> {
                    let at = p + n * across
                    // Hauteur prise sur l'axe : la dalle reste plate en travers, même sur un talus.
                    return SIMD3(at.x, terrain.height(east: p.x, north: -p.y) + up, at.y)
                }
                let up = SIMD3<Float>(0, 1, 0), across = SIMD3(na.x, 0, na.y)
                quad([point(a, na, -outer, top), point(b, nb, -outer, top), point(b, nb, outer, top), point(a, na, outer, top)],
                     outward: up, M3DLandmarks.roofPaint)
                quad([point(a, na, -outer, roof), point(b, nb, -outer, roof), point(b, nb, outer, roof), point(a, na, outer, roof)],
                     outward: -up, M3DLandmarks.plainPaint)
                for sign: Float in [-1, 1] {
                    let out = across * sign
                    quad([point(a, na, sign * outer, roof), point(b, nb, sign * outer, roof),
                          point(b, nb, sign * outer, top), point(a, na, sign * outer, top)], outward: out, M3DLandmarks.plainPaint)
                    let sea = (sign > 0) == leftIsSea
                    // Côté mer : un pilier d'un mètre tous les trois segments.
                    if sea && i % 3 != 0 { continue }
                    let to = sea ? a + (b - a) * min(1, 1 / max(1, simd_distance(a, b))) : b
                    let nt = sea ? na : nb
                    quad([point(a, na, sign * outer, -1), point(to, nt, sign * outer, -1),
                          point(to, nt, sign * outer, roof), point(a, na, sign * outer, roof)], outward: out, M3DLandmarks.plainPaint)
                    quad([point(a, na, sign * inner, -1), point(to, nt, sign * inner, -1),
                          point(to, nt, sign * inner, roof), point(a, na, sign * inner, roof)], outward: -out, M3DLandmarks.plainPaint)
                    if sea {
                        let travel = SIMD3(b.x - a.x, 0, b.y - a.y)
                        for (p, n, facing) in [(a, na, -travel), (to, nt, travel)] {
                            quad([point(p, n, sign * inner, -1), point(p, n, sign * outer, -1),
                                  point(p, n, sign * outer, roof), point(p, n, sign * inner, roof)], outward: facing, M3DLandmarks.plainPaint)
                        }
                    }
                }
                // Tranches des deux entrées.
                for (index, p, n, facing) in [(0, a, na, a - b), (path.count - 2, b, nb, b - a)] where i == index {
                    quad([point(p, n, -outer, roof), point(p, n, outer, roof), point(p, n, outer, top), point(p, n, -outer, top)],
                         outward: SIMD3(facing.x, 0, facing.y), M3DLandmarks.roofPaint)
                }
            }
            if indices.count > offset {
                var low = SIMD3<Float>(repeating: .greatestFiniteMagnitude), high = -low
                for v in firstVertex..<(positions.count / 3) {
                    let p = SIMD3(positions[3 * v], positions[3 * v + 1], positions[3 * v + 2])
                    low = simd_min(low, p); high = simd_max(high, p)
                }
                parts.append(.init(offset: offset, count: indices.count - offset,
                                   minimum: [low.x, low.y, low.z], maximum: [high.x, high.y, high.z]))
            }
            start = end
        }
        let count = positions.count / 3
        // Sans hauteur de base : le tunnel suit le terrain, et la carte sans relief le remet à plat point par point.
        let landmark = M3DEnvironment.PreparedBatch.Landmark(base: nil,
            paint: paint, kinds: [UInt8](repeating: 0, count: count), walls: [SIMD4<Float>](repeating: .zero, count: count))
        return M3DEnvironment.PreparedBatch(name: "mapped_landmark_\(name)_track", onTrack: true, positions: positions,
            normals: normals, indices: indices, parts: parts, landmark: landmark)
    }
}
