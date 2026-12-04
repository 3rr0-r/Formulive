//
//  M3DLandmarks.swift
//  Monuments modélisés (dossier Landmarks, règles dans LANDMARK_MODEL_GUIDE.md) : lus dans le paquet de l'app,
//  convertis en lots de bâtiments et substitués aux bâtiments ordinaires de la carte 3D.
//

import Foundation
import RealityKit
import simd

nonisolated enum M3DLandmarks {
    /// Cases de la palette : les teintes de bâtiment, puis le toit, puis les couleurs propres aux monuments.
    static let plainPaint: UInt8 = 2
    static var roofPaint: UInt8 { UInt8(M3DPreparedBuildingBatch.tints.count) }
    static var firstColourPaint: Int { Int(roofPaint) + 1 }
    static let glassHex = "25303A"
    /// Modèles classés par le paquet mais faux à l'écran : le bâtiment ordinaire reste.
    /// shortcut: liste manuelle, à vider quand le paquet corrige le modèle (ici un anneau de stade au-dessus de la piste, pour une piscine).
    static let rejected: Set<String> = Set(["monaco_rainier_iii_nautical_stadium",
        "miami_butch_buchholz_court_stadium", // anneau générique sur 170 m de piste
        "hungaroring_main_grandstand"]) // bloc plein qui empiète sur la voie des stands, face au bâtiment des stands
        // Les portiques de départ du paquet trackside sont remplacés par M3DStartGantry (feux animés).
        .union(["baku", "barcelona", "madrid", "melbourne", "miami_gardens", "monaco", "montreal", "monza", "shanghai",
                "silverstone", "spa_francorchamps", "spielberg", "suzuka", "zandvoort"].map { "ts2_\($0)_start_gantry" })

    enum Kind: UInt8 { case matte = 0, glass = 1, glow = 2 }

    struct Slot: Equatable {
        var volume: String
        var name: String
        var hex: String?
    }
    /// Un objet du modèle, en repère du modèle : +x est, +y haut, -z nord, en mètres.
    struct Piece: Sendable {
        var object: String
        var positions: [SIMD3<Float>]
        var normals: [SIMD3<Float>]
        var indices: [UInt32]
    }
    struct Placement: Sendable {
        var id: String
        /// Mètres (est, nord) depuis l'origine de la carte.
        var offset: SIMD2<Float>
        var replaces: [[SIMD2<Float>]]
        var model: URL
        /// Auteur à citer (licence CC BY).
        var credit: String?
        /// Hauteur libre déclarée par le modèle (`overTrack`) : au-dessus, il peut enjamber la piste.
        var span: Float?
    }

    /// `<volume>__<slot>[_RRGGBB]`
    static func slot(_ object: String) -> Slot? {
        guard let split = object.range(of: "__", options: .backwards), split.lowerBound > object.startIndex else { return nil }
        let fields = object[split.upperBound...].split(separator: "_").map(String.init)
        guard let name = fields.first, ["wall", "plain", "roof", "accent", "glow", "glass"].contains(name) else { return nil }
        let hex = fields.count > 1 && fields[1].count == 6 && UInt32(fields[1], radix: 16) != nil ? fields[1].uppercased() : nil
        return Slot(volume: String(object[..<split.lowerBound]), name: name, hex: hex)
    }

    /// Projection des cartes du serveur, vérifiée sur les bâtiments de Las Vegas (écart médian 7 mm) :
    /// équirectangulaire locale, rayon 6 378 137 m.
    static func metres(longitude: Double, latitude: Double, origin: [Double]) -> SIMD2<Float> {
        let radius = 6_378_137.0, radians = Double.pi / 180
        return SIMD2(Float((longitude - origin[0]) * radians * radius * cos(origin[1] * radians)),
                     Float((latitude - origin[1]) * radians * radius))
    }

    private struct Description: Decodable {
        let origin: [Double]?
        let replaces: [[[Double]]]?
        let license: String?
        let author: String?
        let overTrack: OverTrack?
    }
    private struct OverTrack: Decodable {
        let clearHeightMetres: Float
    }
    private struct CatalogueEntry: Decodable {
        let id: String
        let candidate_origin_lon_lat: [Double]?
    }

    /// Modèles classés FULL ou BASIC par `coverage.csv`.
    static func shownIDs(coverage: String) -> [String] {
        coverage.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: ",", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count > 1, fields[1] == "FULL" || fields[1] == "BASIC" else { return nil }
            return String(fields[0])
        }
    }

    /// Monuments dont l'origine tombe sur la carte (pas de correspondance par nom de circuit).
    static func placements(origin: [Double], radius: Float, bundle: Bundle = .main) -> [Placement] {
        guard origin.count == 2,
              let url = bundle.url(forResource: "coverage", withExtension: "csv"),
              let coverage = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        // Position non vérifiée du catalogue, quand le modèle n'a pas d'origine.
        let candidates: [String: [Double]] = bundle.url(forResource: "catalogue", withExtension: "json")
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([CatalogueEntry].self, from: $0) }
            .map { entries in entries.reduce(into: [:]) { $0[$1.id] = $1.candidate_origin_lon_lat } } ?? [:]
        return shownIDs(coverage: coverage).filter { !rejected.contains($0) }.compactMap { id in
            guard let file = bundle.url(forResource: id, withExtension: "json"),
                  let model = bundle.url(forResource: id, withExtension: "usdz"),
                  let bytes = try? Data(contentsOf: file),
                  let description = try? JSONDecoder().decode(Description.self, from: bytes) else { return nil }
            let own = description.origin.flatMap { $0.count == 2 ? $0 : nil }
            guard let point = own ?? candidates[id], point.count == 2 else { return nil }
            let offset = metres(longitude: point[0], latitude: point[1], origin: origin)
            guard simd_length(offset) <= radius else { return nil }
            let replaces = (description.replaces ?? []).map { ring in
                ring.filter { $0.count == 2 }.map { metres(longitude: $0[0], latitude: $0[1], origin: origin) }
            }.filter { $0.count > 2 }
            return Placement(id: id, offset: offset, replaces: replaces, model: model,
                             credit: description.license == "CC BY 4.0" ? description.author?.components(separatedBy: ", adapted").first : nil,
                             span: M3DTrackClearance.spans[id] ?? description.overTrack?.clearHeightMetres)
        }
    }

    @MainActor static func pieces(of url: URL) async throws -> [Piece] {
        let root = try await Entity(contentsOf: url)
        var result: [Piece] = []
        func walk(_ entity: Entity, inherited: String) {
            let name = entity.name.contains("__") ? entity.name : inherited
            if let mesh = entity.components[ModelComponent.self]?.mesh {
                let contents = mesh.contents
                let world = entity.transformMatrix(relativeTo: nil)
                for instance in contents.instances {
                    guard let model = contents.models.first(where: { $0.id == instance.model }) else { continue }
                    let matrix = world * instance.transform
                    let linear = simd_float3x3(SIMD3(matrix.columns.0.x, matrix.columns.0.y, matrix.columns.0.z),
                                               SIMD3(matrix.columns.1.x, matrix.columns.1.y, matrix.columns.1.z),
                                               SIMD3(matrix.columns.2.x, matrix.columns.2.y, matrix.columns.2.z))
                    let turn = linear.inverse.transpose
                    for part in model.parts {
                        guard var indices = part.triangleIndices?.elements, !indices.isEmpty else { continue }
                        let positions = part.positions.elements.map { p -> SIMD3<Float> in
                            let moved = matrix * SIMD4(p.x, p.y, p.z, 1)
                            return SIMD3(moved.x, moved.y, moved.z)
                        }
                        if linear.determinant < 0 {
                            for k in stride(from: 0, to: indices.count - 2, by: 3) { indices.swapAt(k + 1, k + 2) }
                        }
                        let normals = part.normals.map { $0.elements.map { simd_normalize(turn * $0) } }
                            ?? M3DSolarMaterials.normals(positions: positions, indices: indices)
                        guard normals.count == positions.count else { continue }
                        result.append(Piece(object: name, positions: positions, normals: normals, indices: indices))
                    }
                }
            }
            for child in entity.children { walk(child, inherited: name) }
        }
        walk(root, inherited: "")
        return result
    }

    /// Par sommet de triangle : position sur son rectangle (le long, en hauteur) puis taille du rectangle.
    /// Zéro si le morceau plan n'est pas un rectangle (ou, pour un mur, n'est pas vertical) : pas de fenêtres.
    static func rectangles(corners: [SIMD3<Float>], verticalOnly: Bool) -> [SIMD4<Float>] {
        var result = [SIMD4<Float>](repeating: .zero, count: corners.count)
        var parent: [SIMD8<Int32>: SIMD8<Int32>] = [:]
        func find(_ key: SIMD8<Int32>) -> SIMD8<Int32> {
            var k = key
            while let next = parent[k], next != k { parent[k] = parent[next] ?? next; k = parent[k]! }
            return k
        }
        var keys: [SIMD8<Int32>] = []
        for i in stride(from: 0, to: corners.count - 2, by: 3) {
            let cross = simd_cross(corners[i + 1] - corners[i], corners[i + 2] - corners[i])
            let n = simd_length(cross) > 0.000001 ? simd_normalize(cross) : SIMD3(0, 1, 0)
            let triangle = (0..<3).map { j -> SIMD8<Int32> in
                let p = corners[i + j]
                return SIMD8(Int32((p.x * 100).rounded()), Int32((p.y * 100).rounded()), Int32((p.z * 100).rounded()),
                             Int32((n.x * 50).rounded()), Int32((n.y * 50).rounded()), Int32((n.z * 50).rounded()), 0, 0)
            }
            for key in triangle where parent[key] == nil { parent[key] = key }
            for key in triangle.dropFirst() { parent[find(key)] = find(triangle[0]) }
            keys.append(triangle[0])
        }
        var groups: [SIMD8<Int32>: [Int]] = [:]
        for (t, key) in keys.enumerated() { groups[find(key), default: []].append(t * 3) }
        for starts in groups.values {
            let i = starts[0]
            let cross = simd_cross(corners[i + 1] - corners[i], corners[i + 2] - corners[i])
            guard simd_length(cross) > 0.000001 else { continue }
            let n = simd_normalize(cross)
            if verticalOnly && abs(n.y) >= 0.2 { continue }
            let right = abs(n.y) < 0.99 ? simd_normalize(simd_cross(SIMD3(0, 1, 0), n)) : SIMD3(1, 0, 0)
            let up = simd_cross(n, right)
            var low = SIMD2<Float>(repeating: .greatestFiniteMagnitude), high = -low, area: Float = 0
            for s in starts {
                for j in 0..<3 {
                    let at = SIMD2(simd_dot(corners[s + j], right), simd_dot(corners[s + j], up))
                    low = simd_min(low, at); high = simd_max(high, at)
                }
                area += simd_length(simd_cross(corners[s + 1] - corners[s], corners[s + 2] - corners[s])) / 2
            }
            let size = high - low
            guard size.x > 0.1, size.y > 0.1, abs(area - size.x * size.y) <= 0.05 * size.x * size.y else { continue }
            for s in starts {
                for j in 0..<3 {
                    let p = corners[s + j]
                    result[s + j] = SIMD4(simd_dot(p, right) - low.x, simd_dot(p, up) - low.y, size.x, size.y)
                }
            }
        }
        return result
    }

    /// Un lot par monument (deux si certains volumes sont sur la piste) ; un `Part` par volume, qui s'efface d'un bloc.
    /// `ground` : hauteur du terrain sous l'origine. `colours` s'allonge des couleurs rencontrées.
    /// `corridor` : ce qui le traverse trop bas est découpé ; `terrain` donne alors les hauteurs.
    static func batches(id: String, pieces: [Piece], offset: SIMD2<Float>, ground: Float, colours: inout [String],
                        track: M3DBuildingGeometry.TrackIndex?, corridor: M3DTrackCorridor? = nil,
                        terrain: M3DEnvironment.Terrain? = nil) -> [M3DEnvironment.PreparedBatch] {
        struct Volume {
            var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
            var paint: [UInt8] = [], kinds: [UInt8] = [], walls: [SIMD4<Float>] = []
        }
        var volumes: [String: Volume] = [:]
        let shift = SIMD3(offset.x, ground, -offset.y)
        for piece in pieces {
            let parsed = slot(piece.object) ?? Slot(volume: piece.object, name: "plain", hex: nil)
            let paint: UInt8
            switch parsed.name {
            case "roof": paint = roofPaint
            case "accent", "glow", "glass":
                guard let hex = parsed.hex ?? (parsed.name == "glass" ? glassHex : nil) else { paint = plainPaint; break }
                if let known = colours.firstIndex(of: hex) { paint = UInt8(firstColourPaint + known) }
                else if firstColourPaint + colours.count <= Int(UInt8.max) {
                    paint = UInt8(firstColourPaint + colours.count); colours.append(hex)
                } else { paint = plainPaint }
            default: paint = plainPaint
            }
            let kind: Kind = parsed.name == "glass" ? .glass : parsed.name == "glow" ? .glow : .matte
            var volume = volumes[parsed.volume] ?? Volume()
            let first = UInt32(volume.positions.count)
            if parsed.name == "glass" || parsed.name == "wall" {
                // Un sommet par coin : deux rectangles voisins ne partagent pas leurs coordonnées.
                let corners = piece.indices.map { piece.positions[Int($0)] }
                volume.positions += corners.map { $0 + shift }
                volume.normals += piece.indices.map { piece.normals[Int($0)] }
                volume.walls += rectangles(corners: corners, verticalOnly: parsed.name == "wall")
                volume.indices += (0..<UInt32(corners.count)).map { first + $0 }
            } else {
                volume.positions += piece.positions.map { $0 + shift }
                volume.normals += piece.normals
                volume.walls += [SIMD4<Float>](repeating: .zero, count: piece.positions.count)
                volume.indices += piece.indices.map { first + $0 }
            }
            let added = volume.positions.count - Int(first)
            volume.paint += [UInt8](repeating: paint, count: added)
            volume.kinds += [UInt8](repeating: kind.rawValue, count: added)
            volumes[parsed.volume] = volume
        }
        var groups: [Bool: [Volume]] = [:]
        for name in volumes.keys.sorted() {
            var volume = volumes[name]!
            if let corridor, let terrain {
                var kept: [UInt32] = []
                for k in stride(from: 0, to: volume.indices.count - 2, by: 3) {
                    let ids = (0..<3).map { Int(volume.indices[k + $0]) }
                    func vertex(_ i: Int) -> M3DTrackClearance.Vertex {
                        .init(position: volume.positions[i], normal: volume.normals[i], wall: volume.walls[i])
                    }
                    let flat = ids.map { SIMD2(volume.positions[$0].x, volume.positions[$0].z) }
                    let centre = (flat[0] + flat[1] + flat[2]) / 3
                    // Loin du couloir : le triangle garde ses sommets.
                    if corridor.near(centre, radius: flat.map { simd_distance($0, centre) }.max()!).isEmpty {
                        kept += ids.map(UInt32.init); continue
                    }
                    var pieces: [M3DTrackClearance.Vertex] = []
                    M3DTrackClearance.cleared(vertex(ids[0]), vertex(ids[1]), vertex(ids[2]), corridor: corridor,
                        height: { $0.y - terrain.height(east: $0.x, north: -$0.z) }) { pieces += [$0, $1, $2] }
                    for made in pieces {
                        kept.append(UInt32(volume.positions.count))
                        volume.positions.append(made.position); volume.normals.append(made.normal); volume.walls.append(made.wall)
                        volume.paint.append(volume.paint[ids[0]]); volume.kinds.append(volume.kinds[ids[0]])
                    }
                }
                volume.indices = kept
            }
            guard !volume.indices.isEmpty, let start = volume.positions.first else { continue }
            let surface = M3DBuildingGeometry.Surface(positions: volume.positions, normals: [], indices: volume.indices,
                minimum: volume.positions.reduce(start) { simd_min($0, $1) },
                maximum: volume.positions.reduce(start) { simd_max($0, $1) })
            groups[track?.overlaps(surface) ?? false, default: []].append(volume)
        }
        return groups.keys.sorted { !$0 && $1 }.map { onTrack in
            var positions: [Float] = [], normals: [Float] = [], indices: [UInt32] = []
            var parts: [M3DEnvironment.PreparedBatch.Part] = []
            var landmark = M3DEnvironment.PreparedBatch.Landmark(base: ground, paint: [], kinds: [], walls: [])
            for volume in groups[onTrack]! {
                let first = UInt32(positions.count / 3), offset = indices.count
                for p in volume.positions { positions += [p.x, p.y, p.z] }
                for n in volume.normals { normals += [n.x, n.y, n.z] }
                indices += volume.indices.map { first + $0 }
                landmark.paint += volume.paint; landmark.kinds += volume.kinds; landmark.walls += volume.walls
                let low = volume.positions.reduce(volume.positions[0]) { simd_min($0, $1) }
                let high = volume.positions.reduce(volume.positions[0]) { simd_max($0, $1) }
                parts.append(.init(offset: offset, count: volume.indices.count,
                                   minimum: [low.x, low.y, low.z], maximum: [high.x, high.y, high.z]))
            }
            // « mapped_ » : le monument suit le réglage « Bâtiments ».
            return M3DEnvironment.PreparedBatch(name: "mapped_landmark_\(id)" + (onTrack ? "_track" : ""), onTrack: onTrack,
                positions: positions, normals: normals, indices: indices, parts: parts, landmark: landmark)
        }
    }

    /// Triangles au-dessus du sol, vus de dessus (est, nord) : emprise d'un modèle sans `replaces`.
    static func footprint(pieces: [Piece], offset: SIMD2<Float>) -> [[SIMD2<Float>]] {
        pieces.flatMap { piece in
            stride(from: 0, to: piece.indices.count - 2, by: 3).compactMap { i -> [SIMD2<Float>]? in
                let corners = (0..<3).map { piece.positions[Int(piece.indices[i + $0])] }
                guard corners.contains(where: { $0.y > 0.05 }) else { return nil }
                return corners.map { SIMD2($0.x, -$0.z) + offset }
            }
        }
    }

    static func contains(_ ring: [SIMD2<Float>], _ p: SIMD2<Float>) -> Bool {
        var inside = false, previous = ring[ring.count - 1]
        for current in ring {
            if (current.y > p.y) != (previous.y > p.y),
               p.x < (previous.x - current.x) * (p.y - current.y) / (previous.y - current.y) + current.x { inside.toggle() }
            previous = current
        }
        return inside
    }

    /// Retire les bâtiments ordinaires dont le centre tombe dans l'une des emprises (une liste de contours par monument).
    static func removing(_ areas: [[[SIMD2<Float>]]],
                         from batches: [M3DEnvironment.PreparedBatch]) -> [M3DEnvironment.PreparedBatch] {
        let bounded = areas.compactMap { rings -> (low: SIMD2<Float>, high: SIMD2<Float>, rings: [[SIMD2<Float>]])? in
            let points = rings.flatMap { $0 }
            guard let first = points.first else { return nil }
            return (points.reduce(first) { simd_min($0, $1) }, points.reduce(first) { simd_max($0, $1) }, rings)
        }
        return batches.compactMap { batch in
            if batch.name.hasPrefix("garage_") { return batch }
            var indices: [UInt32] = [], parts: [M3DEnvironment.PreparedBatch.Part] = []
            for part in batch.parts {
                let centre = SIMD2((part.minimum[0] + part.maximum[0]) / 2, -(part.minimum[2] + part.maximum[2]) / 2)
                let replaced = bounded.contains { area in
                    centre.x >= area.low.x && centre.y >= area.low.y && centre.x <= area.high.x && centre.y <= area.high.y
                        && area.rings.contains { contains($0, centre) }
                }
                if replaced { continue }
                parts.append(.init(offset: indices.count, count: part.count, minimum: part.minimum, maximum: part.maximum))
                indices += batch.indices[part.offset..<(part.offset + part.count)]
            }
            if parts.count == batch.parts.count { return batch }
            if parts.isEmpty { return nil }
            return M3DEnvironment.PreparedBatch(name: batch.name, onTrack: batch.onTrack, positions: batch.positions,
                normals: batch.normals, indices: indices, parts: parts)
        }
    }

    /// La carte avec ses monuments. Un modèle illisible est ignoré : son bâtiment ordinaire reste.
    static func adding(to environment: M3DEnvironment, originLonLat: [Double], trackSource: [CGPoint],
                       pitSource: [CGPoint] = [], circuit: String = "", bundle: Bundle = .main) async -> M3DEnvironment {
        guard let ordinary = environment.preparedBuildings else { return environment }
        let started = Date()
        let places = await Task.detached(priority: .userInitiated) {
            placements(origin: originLonLat, radius: environment.mapBoundary.radiusMeters, bundle: bundle)
        }.value
        // shortcut: demi-largeur de piste fixe (8 m) ; reprendre la largeur FIA si un volume voisin reste translucide à tort.
        let track = await Task.detached(priority: .userInitiated) {
            M3DBuildingGeometry.TrackIndex(points: trackSource.map { environment.world($0, relief: false) }, halfWidth: 8)
        }.value
        func flat(_ source: [CGPoint]) -> [SIMD2<Float>] {
            source.map { let p = environment.world($0, relief: false); return SIMD2(p.x, p.z) }
        }
        let line = flat(trackSource), tunnel = M3DTrackClearance.tunnels[circuit]
        let corridor = M3DTrackClearance.corridor(track: line, pit: flat(pitSource), tunnel: tunnel)
        var colours: [String] = [], added: [M3DEnvironment.PreparedBatch] = []
        var areas: [[[SIMD2<Float>]]] = [], credits: [String] = []
        for place in places {
            if Task.isCancelled { return environment }
            do {
                let model = try await pieces(of: place.model)
                guard !model.isEmpty else { continue }
                let known = colours
                let clearance = place.span.map { corridor.allowing(above: $0) } ?? corridor
                let made = await Task.detached(priority: .userInitiated) {
                    var palette = known
                    let ground = environment.terrain.height(east: place.offset.x, north: place.offset.y)
                    let batches = batches(id: place.id, pieces: model, offset: place.offset, ground: ground,
                                          colours: &palette, track: track, corridor: clearance, terrain: environment.terrain)
                    let area = place.replaces.isEmpty ? footprint(pieces: model, offset: place.offset) : place.replaces
                    return (batches, area, palette)
                }.value
                added += made.0; areas.append(made.1); colours = made.2
                if let credit = place.credit, !credits.contains(credit) { credits.append(credit) }
            } catch { NSLog("[Circuit3D] Monument %@: %@", place.id, error.localizedDescription) }
        }
        let removed = areas
        let kept = await Task.detached(priority: .userInitiated) { removing(removed, from: ordinary) }.value
        var ordinaryKept = kept
        if let tunnel {
            let covered = M3DTrackCorridor(segments: corridor.segments.filter { $0.keepAbove.isFinite })
            ordinaryKept = kept.map { $0.name.hasPrefix("garage_") ? $0 : M3DTrackClearance.raised($0, over: covered, terrain: environment.terrain) }
            if let shell = M3DTrackClearance.tunnel(name: "tunnel", track: line, range: tunnel, terrain: environment.terrain) {
                added.append(shell)
            }
        }
        var result = environment
        result.preparedBuildings = ordinaryKept + added
        result.landmarkColours = colours
        result.landmarkCredits = credits.sorted()
        NSLog("[Circuit3D] Monuments: %d placés, %d bâtiments remplacés, %.2f s", areas.count,
              ordinary.reduce(0) { $0 + $1.parts.count } - kept.reduce(0) { $0 + $1.parts.count },
              Date().timeIntervalSince(started))
        return result
    }
}
