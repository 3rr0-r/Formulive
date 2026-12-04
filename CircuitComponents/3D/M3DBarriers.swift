//
//  M3DBarriers.swift
//  Formulive
//
//  Barrières paramétriques : un profil étiré le long d'une ligne quelconque, posé sur le terrain.
//  Un nouveau type = un nouveau `Style` ; longueur et courbure viennent de la ligne.
//

import Foundation
import simd

nonisolated enum M3DBarriers {
    /// Élément continu de section rectangulaire : décalage latéral, largeur, bas et haut (mètres), matière.
    struct Beam: Sendable {
        let offset: Float, width: Float, bottom: Float, top: Float
        let material: String
    }
    struct Style: Sendable {
        var beams: [Beam]
        /// Poteaux jusqu'à `postHeight` tous les `postSpacing` mètres ; 0 : aucun.
        var postSpacing: Float = 0, postHeight: Float = 0, postWidth: Float = 0
    }

    static let styles: [String: Style] = [
        // Muret des stands et sa clôture grillagée.
        "pitwall": Style(beams: [Beam(offset: 0, width: 0.35, bottom: 0, top: 1.1, material: "wall")]
                            + [1.6, 2.05, 2.5, 2.94].map { Beam(offset: 0, width: 0.07, bottom: $0, top: $0 + 0.06, material: "metal") },
                         postSpacing: 2.5, postHeight: 3.0, postWidth: 0.09),
        // Glissière à deux lisses.
        "guardrail": Style(beams: [Beam(offset: 0, width: 0.22, bottom: 0.25, top: 0.55, material: "metal"),
                                   Beam(offset: 0, width: 0.3, bottom: 0.68, top: 0.98, material: "metal")],
                           postSpacing: 2, postHeight: 1.0, postWidth: 0.12),
        "fence": Style(beams: [Beam(offset: 0, width: 0.2, bottom: 0, top: 0.35, material: "wall")]
                          + [0.9, 1.4, 1.9, 2.4].map { Beam(offset: 0, width: 0.06, bottom: $0, top: $0 + 0.05, material: "metal") },
                       postSpacing: 3, postHeight: 2.5, postWidth: 0.08),
        "wall": Style(beams: [Beam(offset: 0, width: 0.4, bottom: 0, top: 1.1, material: "wall")])
    ]

    struct Mesh: Sendable {
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        mutating func quad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) {
            let cross = simd_cross(b - a, c - a)
            let normal = simd_length_squared(cross) > 1e-12 ? simd_normalize(cross) : SIMD3<Float>(0, 1, 0)
            positions += [a, b, c, a, c, d]
            normals += Array(repeating: normal, count: 6)
        }
    }
    /// Maillages par matière.
    typealias Parts = [String: Mesh]

    fileprivate static func points(_ line: [Float]) -> [SIMD2<Float>] {
        stride(from: 0, to: line.count - 1, by: 2).map { SIMD2(line[$0], line[$0 + 1]) }
    }
    /// Stations tous les `step` mètres au plus : le profil suit le relief et les courbes.
    fileprivate static func stations(_ corners: [SIMD2<Float>], step: Float) -> [SIMD2<Float>] {
        var result: [SIMD2<Float>] = []
        for (a, b) in zip(corners, corners.dropFirst()) {
            let count = max(1, Int((simd_distance(a, b) / step).rounded(.up)))
            result += (0..<count).map { a + (b - a) * (Float($0) / Float(count)) }
        }
        if let last = corners.last { result.append(last) }
        return result
    }
    fileprivate static func across(_ line: [SIMD2<Float>], _ i: Int) -> SIMD2<Float> {
        let along = line[min(i + 1, line.count - 1)] - line[max(i - 1, 0)]
        let d = simd_length_squared(along) > 1e-8 ? simd_normalize(along) : SIMD2<Float>(1, 0)
        return SIMD2(-d.y, d.x)
    }

    /// `line` : [est, nord, est, nord, …]. `height` : altitude du sol sous (est, nord).
    static func build(line: [Float], style: Style, height: (Float, Float) -> Float) -> Parts {
        var parts: Parts = [:]
        let points = stations(points(line), step: 2)
        guard points.count > 1 else { return parts }
        func world(_ p: SIMD2<Float>, _ up: Float) -> SIMD3<Float> { SIMD3(p.x, height(p.x, p.y) + up, -p.y) }
        for beam in style.beams {
            var mesh = parts[beam.material] ?? Mesh()
            func corner(_ i: Int, _ side: Float) -> SIMD2<Float> {
                points[i] + across(points, i) * (beam.offset + side * beam.width / 2)
            }
            for i in 0..<(points.count - 1) {
                for side: Float in [1, -1] {
                    mesh.quad(world(corner(i, side), beam.bottom), world(corner(i + 1, side), beam.bottom),
                              world(corner(i + 1, side), beam.top), world(corner(i, side), beam.top))
                }
                // Dessus : la barrière reste visible vue d'en haut.
                mesh.quad(world(corner(i, 1), beam.top), world(corner(i + 1, 1), beam.top),
                          world(corner(i + 1, -1), beam.top), world(corner(i, -1), beam.top))
            }
            for i in [0, points.count - 1] {
                mesh.quad(world(corner(i, 1), beam.bottom), world(corner(i, -1), beam.bottom),
                          world(corner(i, -1), beam.top), world(corner(i, 1), beam.top))
            }
            parts[beam.material] = mesh
        }
        guard style.postSpacing > 0, let lowest = style.beams.first else { return parts }
        var metal = parts["metal"] ?? Mesh()
        var travelled: Float = 0
        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1], length = simd_distance(a, b)
            var at = style.postSpacing - travelled
            while at <= length {
                let p = a + (b - a) * (at / max(length, 0.001)), n = across(points, i), t = SIMD2(n.y, -n.x)
                for side in [n, t] {
                    let w = side * (style.postWidth / 2)
                    metal.quad(world(p - w, min(lowest.top, style.postHeight / 2)), world(p + w, min(lowest.top, style.postHeight / 2)),
                               world(p + w, style.postHeight), world(p - w, style.postHeight))
                }
                at += style.postSpacing
            }
            travelled = (travelled + length).truncatingRemainder(dividingBy: style.postSpacing)
        }
        parts["metal"] = metal
        return parts
    }

    /// Mur de pneus : bande transporteuse côté piste (`front`), pneus jusqu'à `back`, mur derrière,
    /// et les blocs TecPro rouges aux positions `blocks`.
    static func tyreWall(front: [Float], back: [Float], blocks: [Float], height: (Float, Float) -> Float) -> Parts {
        var parts = build(line: back, style: Style(beams: [Beam(offset: 0, width: 0.45, bottom: 0, top: 1.35, material: "wall")]),
                          height: height)
        for (name, mesh) in build(line: front, style: Style(beams: [Beam(offset: 0, width: 0.18, bottom: 0.1, top: 1.0, material: "belt")]),
                                  height: height) { parts[name] = mesh }
        let near = points(front), far = points(back)
        guard near.count > 1, far.count > 1 else { return parts }
        func world(_ p: SIMD2<Float>, _ up: Float) -> SIMD3<Float> { SIMD3(p.x, height(p.x, p.y) + up, -p.y) }
        // Les deux bords sont ramenés au même nombre de stations, en proportion de leur longueur.
        func resampled(_ line: [SIMD2<Float>], _ count: Int) -> [SIMD2<Float>] {
            var lengths: [Float] = [0]
            for (a, b) in zip(line, line.dropFirst()) { lengths.append(lengths[lengths.count - 1] + simd_distance(a, b)) }
            let total = lengths[lengths.count - 1]
            var segment = 0
            return (0...count).map { k in
                let at = total * Float(k) / Float(count)
                while segment < line.count - 2 && lengths[segment + 1] < at { segment += 1 }
                let t = (at - lengths[segment]) / max(0.001, lengths[segment + 1] - lengths[segment])
                return line[segment] + (line[segment + 1] - line[segment]) * min(1, max(0, t))
            }
        }
        let count = max(1, Int(zip(near, near.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) } / 1.5))
        let a = resampled(near, count), b = resampled(far, count)
        var tyre = Mesh()
        for i in 0..<count {
            tyre.quad(world(a[i], 0.85), world(a[i + 1], 0.85), world(b[i + 1], 0.85), world(b[i], 0.85))
        }
        for i in [0, count] { tyre.quad(world(a[i], 0), world(b[i], 0), world(b[i], 0.85), world(a[i], 0.85)) }
        parts["tyre"] = tyre
        var tecpro = Mesh()
        let line = stations(near, step: 1)
        for centre in points(blocks) {
            guard let i = line.indices.min(by: { simd_distance(line[$0], centre) < simd_distance(line[$1], centre) }) else { continue }
            let n = across(line, i), t = SIMD2(n.y, -n.x)
            let corners = [SIMD2<Float>(-0.65, -0.5), SIMD2(0.65, -0.5), SIMD2(0.65, 0.5), SIMD2(-0.65, 0.5)]
                .map { centre + t * $0.x + n * $0.y }
            for k in 0..<4 {
                let p = corners[k], q = corners[(k + 1) % 4]
                tecpro.quad(world(p, 0), world(q, 0), world(q, 1.3), world(p, 1.3))
            }
            tecpro.quad(world(corners[0], 1.3), world(corners[1], 1.3), world(corners[2], 1.3), world(corners[3], 1.3))
        }
        parts["tecpro"] = tecpro
        return parts
    }

    /// Pile de pneus d'une seule couleur : `columns` piles le long du bord avant `front` (2 points), `rows` en profondeur
    /// jusqu'au bord arrière `back` (2 points). Chaque pile : un octogone de ~1 m de haut, creux en haut comme un pneu.
    static func tyrePile(front: [Float], back: [Float], rows: Int, columns: Int, colour: String,
                         height: (Float, Float) -> Float) -> Parts {
        guard front.count == 4, back.count == 4, rows > 0, columns > 0 else { return [:] }
        let f0 = SIMD2(front[0], front[1]), f1 = SIMD2(front[2], front[3])
        let b0 = SIMD2(back[0], back[1]), b1 = SIMD2(back[2], back[3])
        let along = simd_distance(f0, f1) / Float(columns), deep = simd_distance(f0, b0) / Float(rows)
        let radius = max(0.2, min(0.32, 0.5 * min(along, deep)))
        let ring = (0..<8).map { k -> SIMD2<Float> in
            let a = Float(k) * .pi / 4 + .pi / 8
            return SIMD2(cos(a), sin(a))
        }
        var mesh = Mesh()
        for r in 0..<rows {
            for c in 0..<columns {
                let u = (Float(c) + 0.5) / Float(columns), v = (Float(r) + 0.5) / Float(rows)
                let p = f0 + (f1 - f0) * u, q = b0 + (b1 - b0) * u
                let centre = p + (q - p) * v
                let base = height(centre.x, centre.y)
                // hauteur un peu différente d'une pile à l'autre, comme des pneus de tailles voisines
                let top: Float = 1.0 + 0.06 * Float((r * 7 + c * 3) % 3)
                func world(_ d: SIMD2<Float>, _ scale: Float, _ up: Float) -> SIMD3<Float> {
                    let w = centre + d * radius * scale
                    return SIMD3(w.x, base + up, -w.y)
                }
                for k in 0..<8 {
                    let a = ring[k], b = ring[(k + 1) % 8]
                    mesh.quad(world(a, 1, 0), world(b, 1, 0), world(b, 1, top), world(a, 1, top))
                    mesh.quad(world(a, 0.55, top), world(b, 0.55, top), world(b, 1, top), world(a, 1, top))
                }
            }
        }
        let name = colour == "orange" ? "tyreOrange" : colour == "blue" ? "tyreBlue" : "tyreNavy"
        return [name: mesh]
    }

    /// TecPro dessiné à la main : le contour `outline` (est, nord, …) est extrudé de 1,3 m, le dessus est rempli avec
    /// `triangles` (6 valeurs par triangle). Couleur : celle des piles de pneus (orange, blue, navy).
    static func tecpro(outline: [Float], triangles: [Float], colour: String,
                       height: (Float, Float) -> Float) -> Parts {
        var ring = points(outline)
        guard ring.count >= 3, triangles.count >= 6, triangles.count % 6 == 0 else { return [:] }
        var area: Float = 0
        for i in ring.indices {
            let p = ring[i], q = ring[(i + 1) % ring.count]
            area += p.x * q.y - q.x * p.y
        }
        if area < 0 { ring.reverse() }          // sens trigonométrique : la normale des côtés pointe vers l'extérieur
        let top = (ring.map { height($0.x, $0.y) }.max() ?? 0) + 1.3
        func world(_ p: SIMD2<Float>, _ up: Float) -> SIMD3<Float> { SIMD3(p.x, up, -p.y) }
        var mesh = Mesh()
        for i in ring.indices {
            let p = ring[i], q = ring[(i + 1) % ring.count]
            mesh.quad(world(p, height(p.x, p.y)), world(q, height(q.x, q.y)), world(q, top), world(p, top))
        }
        for t in stride(from: 0, to: triangles.count, by: 6) {
            for k in 0..<3 {
                mesh.positions.append(SIMD3(triangles[t + 2 * k], top, -triangles[t + 2 * k + 1]))
                mesh.normals.append(SIMD3(0, 1, 0))
            }
        }
        let name = colour == "orange" ? "tyreOrange" : colour == "blue" ? "tyreBlue" : "tyreNavy"
        return [name: mesh]
    }

    /// Portique des feux de départ au-dessus de la piste. `line` : [pied gauche est, nord, pied droit est, nord].
    /// Deux poteaux, une poutre à ~6 m, et sous la poutre un panneau noir à cinq colonnes de feux rouges
    /// tourné vers les voitures qui arrivent.
    static func startLights(line: [Float], height: (Float, Float) -> Float) -> Parts {
        guard line.count == 4 else { return [:] }
        let a = SIMD2(line[0], line[1]), b = SIMD2(line[2], line[3])
        guard simd_distance(a, b) > 1 else { return [:] }
        let span = simd_normalize(b - a)
        // la gauche de la piste est du côté de `a` : le sens de course est la perpendiculaire de droite à gauche
        let toward = SIMD2(span.y, -span.x) * -1
        let base = (height(a.x, a.y) + height(b.x, b.y)) / 2
        func world(_ p: SIMD2<Float>, _ up: Float) -> SIMD3<Float> { SIMD3(p.x, base + up, -p.y) }
        /// Boîte : centre, axe long `u`, demi-longueur, demi-épaisseur, bas, haut.
        func box(_ mesh: inout Mesh, _ c: SIMD2<Float>, _ u: SIMD2<Float>, _ half: Float, _ thick: Float, _ low: Float, _ high: Float) {
            let n = SIMD2(-u.y, u.x)
            let corners = [c - u * half - n * thick, c + u * half - n * thick, c + u * half + n * thick, c - u * half + n * thick]
            for k in 0..<4 {
                let p = corners[k], q = corners[(k + 1) % 4]
                mesh.quad(world(p, low), world(q, low), world(q, high), world(p, high))
            }
            mesh.quad(world(corners[0], high), world(corners[1], high), world(corners[2], high), world(corners[3], high))
            mesh.quad(world(corners[3], low), world(corners[2], low), world(corners[1], low), world(corners[0], low))
        }
        var metal = Mesh(), panel = Mesh(), lights = Mesh()
        for foot in [a, b] { box(&metal, foot, span, 0.25, 0.25, 0, 6.6) }
        let middle = (a + b) / 2
        box(&metal, middle, span, simd_distance(a, b) / 2, 0.35, 6.0, 6.6)
        box(&panel, middle, span, 2.6, 0.18, 4.7, 6.0)
        // cinq colonnes de deux feux sur la face tournée vers les voitures (vers -toward)
        for column in 0..<5 {
            let x = (Float(column) - 2) * 1.0
            for row in 0..<2 {
                let c = middle + span * x - toward * 0.2
                let low = 5.0 + Float(row) * 0.45
                box(&lights, c, span, 0.16, 0.03, low, low + 0.32)
            }
        }
        return ["metal": metal, "tyre": panel, "tecpro": lights]
    }

    /// Pylône de projecteurs. `line` : [pied est, pied nord, point visé est, point visé nord].
    static func floodMast(line: [Float], height: (Float, Float) -> Float) -> Parts {
        guard line.count == 4 else { return [:] }
        let foot = SIMD2(line[0], line[1]), aim = SIMD2(line[2], line[3])
        let toward = simd_distance(foot, aim) > 0.1 ? simd_normalize(aim - foot) : SIMD2<Float>(1, 0)
        let side = SIMD2(-toward.y, toward.x)
        let base = height(foot.x, foot.y)
        func world(_ p: SIMD2<Float>, _ up: Float) -> SIMD3<Float> { SIMD3(p.x, base + up, -p.y) }
        var metal = Mesh(), lamp = Mesh()
        for across in [side, toward] {
            let w = across * 0.28
            metal.quad(world(foot - w, 0), world(foot + w, 0), world(foot + w, 22), world(foot - w, 22))
        }
        // Rampe de projecteurs tournée vers la piste : dessus sombre, face avant lumineuse.
        let front = foot + toward * 0.9, half = side * 1.9
        metal.quad(world(foot - half, 23), world(foot + half, 23), world(front + half, 22.6), world(front - half, 22.6))
        lamp.quad(world(front - half, 21.4), world(front + half, 21.4), world(front + half, 22.6), world(front - half, 22.6))
        lamp.quad(world(foot - half, 21.35), world(foot + half, 21.35), world(front + half, 21.4), world(front - half, 21.4))
        return ["metal": metal, "lamp": lamp]
    }

    /// Passage piéton au-dessus de la piste : tablier à ~6 m au-dessus du sol, poteaux aux extrémités, garde-corps.
    /// `line` traverse la piste ; aucun lettrage.
    static func footbridge(line: [Float], height: (Float, Float) -> Float) -> Parts {
        let path = stations(points(line), step: 1.5)
        guard path.count > 1 else { return [:] }
        func world(_ p: SIMD2<Float>, _ up: Float) -> SIMD3<Float> { SIMD3(p.x, height(p.x, p.y) + up, -p.y) }
        let half: Float = 2.2, deck: Float = 6.0
        var wall = Mesh(), metal = Mesh()
        for i in 0..<(path.count - 1) {
            let n0 = across(path, i), n1 = across(path, i + 1)
            let a = path[i] + n0 * half, b = path[i + 1] + n1 * half
            // dessus du tablier
            wall.quad(world(a, deck), world(b, deck), world(path[i + 1] - n1 * half, deck), world(path[i] - n0 * half, deck))
            for side: Float in [1, -1] {
                let c = path[i] + n0 * half * side, d = path[i + 1] + n1 * half * side
                // face latérale du tablier
                wall.quad(world(c, deck - 0.45), world(d, deck - 0.45), world(d, deck), world(c, deck))
                // garde-corps
                metal.quad(world(c, deck + 0.95), world(d, deck + 0.95), world(d, deck + 1.1), world(c, deck + 1.1))
            }
        }
        for i in [0, path.count - 1] {                 // poteaux aux extrémités
            let n = across(path, i), t = SIMD2(n.y, -n.x)
            for side: Float in [1, -1] {
                let p = path[i] + n * half * side
                for w in [t * 0.22, n * 0.22] {
                    metal.quad(world(p - w, 0), world(p + w, 0), world(p + w, deck - 0.45), world(p - w, deck - 0.45))
                }
            }
        }
        return ["wall": wall, "metal": metal]
    }

    /// Profil du tablier d'un pont routier : droite entre les terrains des deux extrémités, plus une crête douce
    /// (en cosinus, demi-largeur `crest`) qui amène la chaussée à `clearance` mètres au-dessus de la route du dessous.
    /// Jamais sous le terrain : aux extrémités la chaussée rejoint le sol.
    struct BridgeProfile {
        let path: [SIMD2<Float>], lengths: [Float], base: [Float], deck: [Float]
        /// Tronçon [début, fin] (mètres le long de la ligne) dessiné ici ; ailleurs la chaussée est celle du sol, relevée par `lift`.
        let zone: [Float]
        /// Axe de la route du dessous et sa demi-largeur.
        let under: [SIMD2<Float>], cutHalf: Float
        /// Bords de la chaussée du dessus (à gauche : positif) et accotement d'herbe, mesurés sur le sol.
        let left: Float, right: Float, shoulder: Float
        init?(line: [Float], opening: [Float]?, zone: [Float]?, under: [Float]?, cut: Float?,
              left: Float?, right: Float?, shoulder: Float?,
              clearance: Float, crest: Float, ground: (Float, Float) -> Float) {
            let path = BridgeProfile.stations(line)
            guard path.count > 2 else { return nil }
            var lengths: [Float] = [0]
            for i in 0..<(path.count - 1) { lengths.append(lengths.last! + simd_distance(path[i], path[i + 1])) }
            let total = lengths.last!, g = path.map { ground($0.x, $0.y) }
            let centre = opening.flatMap { $0.count == 2 ? ($0[0] + $0[1]) / 2 : nil } ?? total / 2
            let straight = lengths.indices.map { g[0] + (g[g.count - 1] - g[0]) * lengths[$0] / total }
            let k = lengths.indices.min(by: { abs(lengths[$0] - centre) < abs(lengths[$1] - centre) })!
            let bump = max(0, g[k] + clearance - straight[k])
            self.path = path; self.lengths = lengths; self.base = g
            self.zone = zone.flatMap { $0.count == 2 ? $0 : nil } ?? [0, total]
            self.under = under.map { M3DBarriers.stations(M3DBarriers.points($0), step: 2) } ?? []
            self.cutHalf = cut ?? 0
            self.left = left ?? 5; self.right = right ?? -5; self.shoulder = shoulder ?? 2.5
            deck = lengths.indices.map { i in
                let d = abs(lengths[i] - centre)
                let w: Float = d < crest ? 0.5 * (1 + cos(Float.pi * d / crest)) : 0
                return max(straight[i] + bump * w, g[i])
            }
        }
        fileprivate static func stations(_ line: [Float]) -> [SIMD2<Float>] {
            M3DBarriers.stations(M3DBarriers.points(line), step: 1.5)
        }
        func up(_ i: Int) -> Float { deck[i] - base[i] }
        func inZone(_ i: Int) -> Bool { lengths[i] >= zone[0] && lengths[i] <= zone[1] }
        /// Altitude du tablier sous (est, nord) : celle de la station la plus proche.
        func deckHeight(_ east: Float, _ north: Float) -> Float {
            let q = SIMD2<Float>(east, north)
            return deck[path.indices.min(by: { simd_distance_squared(path[$0], q) < simd_distance_squared(path[$1], q) })!]
        }
        /// Distance à l'axe de la route du dessous (grande si le pont n'en a pas).
        func underDistance(_ q: SIMD2<Float>) -> Float {
            under.map { simd_distance($0, q) }.min() ?? 1000
        }
        /// Hauteur ajoutée au sol en (est, nord) : la chaussée et ses abords suivent le profil du tablier, puis
        /// redescendent en talus de pente 1 pour 2 au-delà de 15 m de l'axe. `ignoringUnder` : même hauteur sans
        /// l'exception de la route du dessous (qui reste au sol, entre deux murs).
        func lift(_ east: Float, _ north: Float, ground g: Float, ignoringUnder: Bool = false) -> Float {
            let q = SIMD2<Float>(east, north)
            var best = Int.max, d2 = Float.greatestFiniteMagnitude
            for i in path.indices {
                let dx = path[i].x - q.x, dy = path[i].y - q.y
                if abs(dx) > 60 || abs(dy) > 60 { continue }
                let d = dx * dx + dy * dy
                if d < d2 { d2 = d; best = i }
            }
            guard best != Int.max else { return 0 }
            // La route du dessous et ses bas-côtés (2,5 fois sa largeur) restent au sol ; la chaussée du dessus, non.
            if !ignoringUnder, underDistance(q) < cutHalf - 0.2 {
                let s = lengths[best], span = zone[0] + 0.8 ... zone[1] - 0.8
                if span.contains(s) || d2.squareRoot() > max(left, -right) + shoulder + 1.5 { return 0 }
            }
            let h = max(up(best), 0), room = max(deck[best] - g, 0)
            let falloff = max(0, min(1, 1 - (d2.squareRoot() - 15) / max(2 * h, 1)))
            return room * falloff
        }
    }

    /// Glissière blanche et grillage de chaque rive du pont et de ses rampes, posés sur la chaussée relevée : le
    /// tablier est dans le prolongement de la route, les barrières aussi.
    static func bridgeRails(profile: BridgeProfile) -> Parts {
        var all: Parts = [:]
        let path = profile.path
        let l = profile.left, r = profile.right
        for (style, extra) in [("guardrail", Float(0.5)), ("fence", Float(1.6))] {
            for side: Float in [1, -1] {
                var line: [Float] = []
                // Après le pont, la droite donne sur l'échappatoire : ni glissière ni grillage.
                for i in path.indices where profile.up(i) > 0.05 && (side > 0 || profile.lengths[i] <= profile.zone[1]) {
                    let q = path[i] + across(path, i) * (side > 0 ? l + extra : r - extra)
                    line += [q.x, q.y]
                }
                guard line.count >= 4, let s = styles[style] else { continue }
                for (name, mesh) in build(line: line, style: s, height: { profile.deckHeight($0, $1) + 0.35 }) {
                    all[name, default: .init()].positions += mesh.positions
                    all[name, default: .init()].normals += mesh.normals
                }
            }
        }
        return all
    }

    /// Pont routier (Suzuka) : tablier sur le tronçon `zone`, juste au-dessus de la route du dessous (chaussée aux bords
    /// mesurés sur le sol, lignes de rive, accotements d'herbe, poutre en béton). Ailleurs la route du dessus est celle du
    /// sol, relevée par `BridgeProfile.lift` : le tablier la prolonge sans coupure.
    static func bridgeDeck(profile: BridgeProfile, width: Float) -> Parts {
        let path = profile.path
        func world(_ p: SIMD2<Float>, _ y: Float) -> SIMD3<Float> { SIMD3(p.x, y, -p.y) }
        // Chaque face est tournée du côté voulu : l'éclairage ne dépend pas de l'ordre des sommets.
        func face(_ mesh: inout Mesh, _ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>, toward: SIMD3<Float>) {
            if simd_dot(simd_cross(b - a, c - a), toward) < 0 { mesh.quad(d, c, b, a) } else { mesh.quad(a, b, c, d) }
        }
        let girder: Float = 0.9, lineWidth: Float = 0.3
        let l = profile.left, r = profile.right, outer = profile.shoulder
        var road = Mesh(), mark = Mesh(), concrete = Mesh(), grass = Mesh()
        let up = SIMD3<Float>(0, 1, 0)
        for i in 0..<(path.count - 1) where profile.inZone(i + 1) && (profile.inZone(i) || profile.lengths[i + 1] - profile.zone[0] < 1.6) {
            let n0 = across(path, i), n1 = across(path, i + 1)
            let y0 = profile.deck[i], y1 = profile.deck[i + 1]
            // bande entre deux distances latérales (gauche positive), à la hauteur `lift` au-dessus du tablier
            func strip(_ mesh: inout Mesh, _ a: Float, _ b: Float, _ lift: Float) {
                let p0 = world(path[i] + n0 * a, y0 + lift), p1 = world(path[i + 1] + n1 * a, y1 + lift)
                let q0 = world(path[i] + n0 * b, y0 + lift), q1 = world(path[i + 1] + n1 * b, y1 + lift)
                face(&mesh, p0, p1, q1, q0, toward: up)
            }
            strip(&road, r, l, 0.47)
            strip(&mark, l - lineWidth, l, 0.50); strip(&mark, r, r + lineWidth, 0.50)
            strip(&grass, l, l + outer, 0.40); strip(&grass, r - outer, r, 0.40)
            for (edge, side) in [(l + outer, Float(1)), (r - outer, Float(-1))] {
                let outward = SIMD3<Float>(n0.x * side, 0, -n0.y * side)
                let hi0 = world(path[i] + n0 * edge, y0 + 0.40), hi1 = world(path[i + 1] + n1 * edge, y1 + 0.40)
                let lo0 = world(path[i] + n0 * edge, y0 - girder), lo1 = world(path[i + 1] + n1 * edge, y1 - girder)
                face(&concrete, lo0, lo1, hi1, hi0, toward: outward)
            }
            // dessous du tablier
            let s0 = world(path[i] + n0 * (l + outer), y0 - girder), s1 = world(path[i + 1] + n1 * (l + outer), y1 - girder)
            let t0 = world(path[i] + n0 * (r - outer), y0 - girder), t1 = world(path[i + 1] + n1 * (r - outer), y1 - girder)
            face(&concrete, s0, s1, t1, t0, toward: -up)
        }
        return ["track": road, "line": mark, "concrete": concrete, "grass": grass]
    }

    /// Murs de soutènement de part et d'autre de la route du dessous (bandes de 2,5 fois sa largeur) : le sol relevé du
    /// dessus s'arrête net au bord, le mur descend jusqu'au sol de la route.
    static func bridgeWalls(profile: BridgeProfile, ground: (Float, Float) -> Float) -> Parts {
        let pts = profile.under
        guard pts.count > 2 else { return [:] }
        var concrete = Mesh()
        func world(_ p: SIMD2<Float>, _ y: Float) -> SIMD3<Float> { SIMD3(p.x, y, -p.y) }
        let inner = profile.cutHalf - 0.2, outer = profile.cutHalf + 0.15
        func height(_ p: SIMD2<Float>, _ q: SIMD2<Float>) -> (g: Float, top: Float) {
            let g = ground(p.x, p.y), gq = ground(q.x, q.y)
            return (g, gq + profile.lift(q.x, q.y, ground: gq, ignoringUnder: true))
        }
        for side: Float in [1, -1] {
            for i in 0..<(pts.count - 1) {
                let n0 = across(pts, i), n1 = across(pts, i + 1)
                let a = pts[i] + n0 * inner * side, b = pts[i + 1] + n1 * inner * side
                let ao = pts[i] + n0 * outer * side, bo = pts[i + 1] + n1 * outer * side
                let ha = height(a, ao), hb = height(b, bo)
                guard ha.top - ha.g > 0.15 || hb.top - hb.g > 0.15 else { continue }
                let toward = SIMD3<Float>(-n0.x * side, 0, n0.y * side)
                var q = [world(a, ha.g), world(b, hb.g), world(b, hb.top), world(a, ha.top)]
                if simd_dot(simd_cross(q[1] - q[0], q[2] - q[0]), toward) < 0 { concrete.quad(q[3], q[2], q[1], q[0]) } else { concrete.quad(q[0], q[1], q[2], q[3]) }
                q = [world(a, ha.top), world(b, hb.top), world(bo, hb.top), world(ao, ha.top)]   // dessus du mur
                if simd_cross(q[1] - q[0], q[2] - q[0]).y < 0 { concrete.quad(q[3], q[2], q[1], q[0]) } else { concrete.quad(q[0], q[1], q[2], q[3]) }
            }
        }
        return ["concrete": concrete]
    }

    /// Passage sous la piste : la rampe descend vers la bouche. `line` va de l'entrée de la rampe à la bouche ;
    /// les murs de soutènement montent, le fond s'assombrit et un linteau couvre l'ouverture.
    static func underpass(line: [Float], height: (Float, Float) -> Float) -> Parts {
        let path = stations(points(line), step: 1.5)
        guard path.count > 2 else { return [:] }
        func world(_ p: SIMD2<Float>, _ up: Float) -> SIMD3<Float> { SIMD3(p.x, height(p.x, p.y) + up, -p.y) }
        let half: Float = 2.8, last = path.count - 1
        var wall = Mesh(), tyre = Mesh()
        func rise(_ i: Int) -> Float { 2.4 * Float(i) / Float(last) }
        for side: Float in [1, -1] {
            for i in 0..<last {
                let a = path[i] + across(path, i) * half * side, b = path[i + 1] + across(path, i + 1) * half * side
                let c = path[i] + across(path, i) * (half + 0.4) * side, d = path[i + 1] + across(path, i + 1) * (half + 0.4) * side
                wall.quad(world(a, 0), world(b, 0), world(b, rise(i + 1)), world(a, rise(i)))
                wall.quad(world(c, 0), world(d, 0), world(d, rise(i + 1)), world(c, rise(i)))
                wall.quad(world(a, rise(i)), world(b, rise(i + 1)), world(d, rise(i + 1)), world(c, rise(i)))
            }
        }
        // Chaussée de plus en plus sombre : les derniers tiers passent dans l'ombre.
        for i in (last * 2 / 3)..<last {
            let n = across(path, i), m = across(path, i + 1)
            tyre.quad(world(path[i] + n * half, 0.62), world(path[i + 1] + m * half, 0.62),
                      world(path[i + 1] - m * half, 0.62), world(path[i] - n * half, 0.62))
        }
        let mouth = path[last], n = across(path, last), along = SIMD2(n.y, -n.x)
        let left = mouth + n * (half + 0.4), right = mouth - n * (half + 0.4)
        tyre.quad(world(left, 0), world(right, 0), world(right, 1.8), world(left, 1.8))
        for offset: Float in [-0.35, 0.35] {
            wall.quad(world(left + along * offset, 1.8), world(right + along * offset, 1.8),
                      world(right + along * offset, 2.7), world(left + along * offset, 2.7))
        }
        wall.quad(world(left - along * 0.35, 2.7), world(right - along * 0.35, 2.7),
                  world(right + along * 0.35, 2.7), world(left + along * 0.35, 2.7))
        return ["wall": wall, "tyre": tyre]
    }
}
