//
//  M3DLiveRenderer+Pit.swift
//  Formulive
//
//  Garages ouverts, matériel d'arrêt au stand et portique des feux de départ dans la scène 3D.
//

import SwiftUI
import RealityKit
import UIKit
import simd

extension M3DLiveRenderer.Coordinator {
    typealias PitV2 = M3DPitComplex.V2

    /// Matériau des plafonniers : toujours allumés.
    func lampMaterial(color: UIColor) -> any RealityKit.Material {
        var material = UnlitMaterial(color: color, applyPostProcessToneMap: false)
        material.blending = .transparent(opacity: .init(floatLiteral: 1))
        material.readsDepth = true; material.writesDepth = true; material.faceCulling = .none
        return material
    }

    private func groundHeight(_ p: PitV2) -> Float {
        options.terrain ? environment.terrain.height(east: p.x, north: -p.y) : 0
    }
    private func flat(_ p: CGPoint) -> PitV2 { let w = world(p); return PitV2(w.x, w.z) }
    private func distance(_ p: PitV2, to line: [PitV2]) -> Float {
        var best = Float.greatestFiniteMagnitude
        for (a, b) in zip(line, line.dropFirst()) {
            let d = b - a, t = min(1, max(0, simd_dot(p - a, d) / max(1e-6, simd_length_squared(d))))
            best = min(best, simd_distance(p, a + d * t))
        }
        return best
    }

    /// Un maillage de couleurs nommées devient un modèle par couleur, tous sous `container`. `roof` : les toits, estompables.
    private func attach(_ mesh: M3DPitComplex.Mesh, to container: Entity, isRoof: Bool) async throws {
        for (key, bucket) in mesh.buckets where !bucket.positions.isEmpty {
            var descriptor = MeshDescriptor(name: "pit-\(key)-\(UUID().uuidString)")
            descriptor.positions = MeshBuffers.Positions(bucket.positions)
            descriptor.normals = MeshBuffers.Normals(bucket.normals)
            descriptor.primitives = .triangles(Array(0..<UInt32(bucket.positions.count)))
            let resource = try await MeshResource(from: [descriptor])
            try Task.checkCancellation()
            let colour = M3DPitComplex.colour(key)
            let lamp = M3DPitComplex.emissive.contains(key)
            let model = ModelEntity(mesh: resource, materials: [lamp ? lampMaterial(color: colour) : garageMaterial(color: colour)])
            model.name = lamp ? "fia_garage_lamp" : "fia_garage"
            model.components.set(ModelSortGroupComponent(group: sceneSort, order: 70 + M3DPitComplex.drawRank(key)))
            model.components.set(DynamicLightShadowComponent(castsShadow: false))
            facilitySurfaces.append((model, colour))
            container.addChild(model)
            if isRoof { garageRoofs.append(model) }
        }
    }

    /// Hungaroring : sol plat sous les stands, le paddock, la voie des stands et la ligne droite (le relief y penchait le bâtiment).
    func flattenPitGround(snapshot: CircuitPrototype3DCanvas) {
        guard !pitGroundFlattened else { return }
        pitGroundFlattened = true
        let name = (environment.circuitName ?? "").lowercased()
        guard name.contains("hungar") || name.contains("budapest") else { return }
        // Bâtiment, voie des stands et paddock seulement : la piste garde sa pente (descente du virage 1 au virage 2).
        let rings = pitClearance(snapshot: snapshot, behind: 90, front: 14)
        if !rings.isEmpty { environment.terrain.flatten(rings, margin: 20) }
    }

    /// Hungaroring : paddock en enrobé derrière les stands (le fond de carte n'y a rien).
    func pitPaving(snapshot: CircuitPrototype3DCanvas) -> [[SIMD2<Float>]] {
        let name = (environment.circuitName ?? "").lowercased()
        guard name.contains("hungar") || name.contains("budapest") else { return [] }
        return pitClearance(snapshot: snapshot, behind: 75, front: 4, side: 12)
    }

    /// Emprise du bâtiment des stands procédural (est, nord), une bande par garage : les bâtiments ordinaires dont le centre y tombe
    /// sont retirés (ancien bloc OSM du bâtiment des stands). `laneReach` : mètres côté voie (Hungaroring : jusqu'à la tribune en bloc).
    func pitClearance(snapshot: CircuitPrototype3DCanvas, behind: Float = 25, front: Float? = nil, side: Float = 2) -> [[SIMD2<Float>]] {
        let lane = snapshot.pitLanePoints.count > 1 ? snapshot.pitLanePoints : snapshot.trackPoints
        guard lane.count > 1 else { return [] }
        let line = stride(from: 0, to: lane.count, by: max(1, lane.count / 500)).map { flat(lane[$0]) }
        let name = (environment.circuitName ?? "").lowercased()
        let laneReach: Float = front ?? (name.contains("hungar") || name.contains("budapest") ? 130 : 12)
        return (snapshot.pitFacilities?.garageSegments ?? []).compactMap { segment in
            guard var polygon = segment.geometry?.polygon.filter({ $0.count >= 2 }), polygon.count >= 4 else { return nil }
            if polygon.count == 5, polygon[0] == polygon[4] { polygon.removeLast() }
            guard polygon.count == 4 else { return nil }
            let c = polygon.map { flat(CGPoint(x: $0[0], y: $0[1])) }
            let front = (0..<4).min { distance((c[$0] + c[($0 + 1) % 4]) / 2, to: line) < distance((c[$1] + c[($1 + 1) % 4]) / 2, to: line) } ?? 0
            guard let f = M3DPitComplex.frame(of: .init(corners: c, front: front, floor: 0, base: 0, trim: "shell")) else { return nil }
            let half = f.width / 2 + side
            return [f.point(-half, -laneReach), f.point(half, -laneReach), f.point(half, f.depth + behind), f.point(-half, f.depth + behind)]
                .map { SIMD2($0.x, -$0.y) }
        }
    }

    /// Garages ouverts de tous les groupes de stands + un arrêt au stand devant chaque zone d'écurie.
    /// false : pas de rectangles de garage utilisables, l'appelant garde les anciens blocs.
    func addPitComplex(snapshot: CircuitPrototype3DCanvas, generation: UUID) async throws -> Bool {
        guard let facilities = snapshot.pitFacilities else { return false }
        // Rectangles de garage : un par numéro (une cellule coupée en profondeur compte une fois).
        struct Cell { var number: Int?; var occupant: String; var corners: [PitV2] }
        var grouped: [Int: [(corners: [PitV2], occupant: String)]] = [:], order: [Int] = []
        for segment in facilities.garageSegments {
            guard var polygon = segment.geometry?.polygon.filter({ $0.count >= 2 }), polygon.count >= 4 else { continue }
            if polygon.count == 5, polygon[0] == polygon[4] { polygon.removeLast() }
            guard polygon.count == 4 else { continue }
            let key = segment.number ?? (1000 + segment.index)
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append((polygon.map { flat(CGPoint(x: $0[0], y: $0[1])) }, segment.occupant ?? ""))
        }
        var cells: [Cell] = []
        for key in order {
            guard let parts = grouped[key], let first = parts.first else { continue }
            var corners = first.corners
            if parts.count > 1 {
                // Plusieurs parts d'une même cellule : le rectangle qui les contient toutes, dans le repère de la première.
                let axis = simd_normalize(first.corners[1] - first.corners[0]), side = PitV2(-axis.y, axis.x)
                let points = parts.flatMap(\.corners)
                let a = points.map { simd_dot($0, axis) }, b = points.map { simd_dot($0, side) }
                let (a0, a1, b0, b1) = (a.min()!, a.max()!, b.min()!, b.max()!)
                corners = [axis * a0 + side * b0, axis * a1 + side * b0, axis * a1 + side * b1, axis * a0 + side * b1]
            }
            cells.append(Cell(number: key >= 1000 ? nil : key, occupant: first.occupant, corners: corners))
        }
        guard !cells.isEmpty else { return false }
        // La voie des stands (à défaut : la piste) donne le bord avant de chaque garage.
        func thinned(_ points: [CGPoint]) -> [PitV2] {
            let step = max(1, points.count / 500)
            return stride(from: 0, to: points.count, by: step).map { flat(points[$0]) }
        }
        let lane = snapshot.pitLanePoints.count > 1 ? thinned(snapshot.pitLanePoints) : thinned(snapshot.trackPoints)
        guard lane.count > 1 else { return false }
        func trim(_ occupant: String) -> String {
            let team = TeamNameHelper.normalized(occupant)
            guard let hex = snapshot.teamColoursHex[team] ?? TeamNameHelper.defaultColoursHex[team] else { return "shell" }
            return "#" + hex.replacingOccurrences(of: "#", with: "")
        }
        var garages: [(cell: Cell, garage: M3DPitComplex.Garage)] = []
        for cell in cells {
            let c = cell.corners
            let front = (0..<4).min { distance((c[$0] + c[($0 + 1) % 4]) / 2, to: lane) < distance((c[$1] + c[($1 + 1) % 4]) / 2, to: lane) } ?? 0
            var heights = c.map(groundHeight)
            heights.append(groundHeight(c.reduce(PitV2.zero, +) / 4))
            heights += (0..<4).map { groundHeight((c[$0] + c[($0 + 1) % 4]) / 2) }
            let floor = (heights.max() ?? 0) + 0.5
            garages.append((cell, M3DPitComplex.Garage(corners: c, front: front, floor: floor, base: heights.min() ?? 0,
                                                       trim: trim(cell.occupant))))
        }
        // Arrêts au stand : devant le garage le plus proche de chaque zone d'écurie, à ses numéros quand ils sont connus.
        struct Stop: Sendable { var centre: PitV2, along: PitV2, toward: PitV2, ground: Float, trim: String, facade: PitV2, facing: PitV2, facadeHeight: Float }
        var stops: [Stop] = []
        for zone in facilities.pitstopZones {
            guard let centre = zone.geometry?.center else { continue }
            let zc = flat(CGPoint(x: centre.x, y: centre.y))
            let numbered = garages.filter { g in g.cell.number.map { zone.garageNumbers?.contains($0) ?? false } ?? false }
            let pool = numbered.isEmpty ? garages : numbered
            guard let nearest = pool.min(by: { simd_distance($0.garage.corners.reduce(PitV2.zero, +) / 4, zc)
                                              < simd_distance($1.garage.corners.reduce(PitV2.zero, +) / 4, zc) }),
                  let f = M3DPitComplex.frame(of: nearest.garage) else { continue }
            let l = max(-f.width * 3, min(f.width * 3, simd_dot(zc - f.origin, f.across)))
            let box = f.origin + f.across * l + f.out * 4.3
            stops.append(Stop(centre: box, along: f.across, toward: -f.out, ground: groundHeight(box) + 0.55,
                              trim: trim(zone.team), facade: f.origin + f.across * l + f.out * 0.45, facing: f.out,
                              facadeHeight: nearest.garage.floor + 2.6))
        }
        let inputs = garages.map(\.garage)
        let style = M3DPitComplex.Style.forCircuit(environment.circuitName)
        let built = await Task.detached(priority: .utility) { () -> (M3DPitComplex.Mesh, M3DPitComplex.Mesh) in
            var body = M3DPitComplex.Mesh(), roof = M3DPitComplex.Mesh()
            for garage in inputs { if let part = M3DPitComplex.build(garage) { body.merge(part.body); roof.merge(part.roof) } }
            for group in M3DPitComplex.rows(inputs) { if let part = M3DPitComplex.row(group, style: style) { body.merge(part) } }
            for stop in stops {
                body.merge(M3DPitComplex.pitBox(centre: stop.centre, along: stop.along, toward: stop.toward, ground: stop.ground,
                                                trim: stop.trim, facade: stop.facade, facing: stop.facing, facadeHeight: stop.facadeHeight))
            }
            return (body, roof)
        }.value
        try Task.checkCancellation(); guard buildGeneration == generation else { return true }
        let container = Entity(); container.name = "pit_complex"
        try await attach(built.0, to: container, isRoof: false)
        try await attach(built.1, to: container, isRoof: true)
        try Task.checkCancellation(); guard buildGeneration == generation else { return true }
        overlays.addChild(container)
        pieces.append(Piece(entity: container, layer: "garages", from: 0, to: 1))
        return true
    }

    /// Toits des garages : opaques de loin, presque transparents de près pour montrer l'intérieur.
    func updateGarageRoofs() {
        guard !garageRoofs.isEmpty else { return }
        func smooth(_ x: Float, _ a: Float, _ b: Float) -> Float { let t = min(1, max(0, (x - a) / (b - a))); return t * t * (3 - 2 * t) }
        _ = smooth
        let opacity: Float = 1 // bâtiment plein : on voit l'intérieur par les portes ouvertes, pas à travers le toit
        guard abs(opacity - lastRoofOpacity) > 0.004 else { return }
        lastRoofOpacity = opacity
        for roof in garageRoofs { roof.components.set(OpacityComponent(opacity: opacity)) }
    }

    /// Portique des feux de départ au passage de la ligne de contrôle (ou aux pieds relevés sur la photo : `feet`).
    func addStartGantry(snapshot: CircuitPrototype3DCanvas, feet: [Float]?, generation: UUID) async throws {
        guard let loop = M3DGridLoop(snapshot.trackPoints.map { environment.world($0, relief: false) }) else { return }
        let line = snapshot.circuit.controlLine.position
        let start = loop.nearestDistance(to: environment.world(CGPoint(x: line.x, y: line.y), relief: false))
        let corners = (snapshot.circuit.corners ?? []).sorted { $0.number < $1.number }.map {
            loop.nearestDistance(to: environment.world(CGPoint(x: $0.position.x, y: $0.position.y), relief: false))
        }
        let direction = loop.raceDirection(start: start, corners: corners)
        var at = start
        var centre = PitV2(loop.point(at: at).x, loop.point(at: at).z), half: Float = 8.4
        var across: PitV2?
        if let feet, feet.count == 4 {
            let a = PitV2(feet[0], -feet[1]), b = PitV2(feet[2], -feet[3])
            centre = (a + b) / 2; half = max(5, simd_distance(a, b) / 2); across = simd_normalize(b - a)
            at = loop.nearestDistance(to: SIMD3(centre.x, 0, centre.y))
        }
        let tangent3 = loop.tangent(at: at) * direction
        let travel = simd_normalize(PitV2(tangent3.x, tangent3.z))
        let crossing = across ?? PitV2(-travel.y, travel.x)
        let gantry = M3DStartGantry(centre: centre, across: crossing, travel: travel, half: half,
                                    ground: { [unowned self] in self.groundHeight($0) })
        try await gantry.build(material: { [unowned self] key in
            self.garageMaterial(color: M3DPitComplex.colour(key))
        }, register: { [unowned self] model, key in
            self.facilitySurfaces.append((model, M3DPitComplex.colour(key))); model.name = "fia_garage"
        }, sceneSort: sceneSort)
        try Task.checkCancellation(); guard buildGeneration == generation else { return }
        decor.addChild(gantry.root)
        startGantry = gantry
    }
}
