//
//  M3DStartGantry.swift
//  Formulive
//
//  Portique des feux de départ : deux pieds, une poutre en treillis, cinq blocs de quatre feux tournés vers les voitures
//  qui arrivent. Les feux s'allument un bloc par seconde, restent allumés, puis s'éteignent d'un coup : le départ.
//

import Foundation
import RealityKit
import UIKit
import simd

@MainActor
final class M3DStartGantry {
    typealias V2 = SIMD2<Float>
    let root = Entity()
    private let centre: V2, across: V2, travel: V2, half: Float
    private let ground: (V2) -> Float
    private var pods: [(lamps: ModelEntity, halo: ModelEntity)] = []
    private var off: (any RealityKit.Material)?, on: (any RealityKit.Material)?
    private var lit = -1
    private var clock: Float = 0

    /// `centre` : milieu du portique au sol ; `across` : en travers de la piste ; `travel` : sens de la course ; `half` : demi-portée.
    init(centre: V2, across: V2, travel: V2, half: Float, ground: @escaping (V2) -> Float) {
        self.centre = centre; self.across = across; self.travel = travel; self.half = half; self.ground = ground
        root.name = "start_gantry"
    }

    private func unlit(_ hex: UInt32, opacity: Float = 1) -> any RealityKit.Material {
        var material = UnlitMaterial(color: UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                                                    blue: CGFloat(hex & 255) / 255, alpha: 1), applyPostProcessToneMap: false)
        material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        material.readsDepth = true; material.writesDepth = opacity >= 1; material.faceCulling = .none
        return material
    }

    private func entity(_ mesh: M3DPitComplex.Mesh, key: String, material: any RealityKit.Material, order: Int) async throws -> ModelEntity? {
        guard let bucket = mesh.buckets[key], !bucket.positions.isEmpty else { return nil }
        var descriptor = MeshDescriptor(name: "gantry-\(key)-\(UUID().uuidString)")
        descriptor.positions = MeshBuffers.Positions(bucket.positions)
        descriptor.normals = MeshBuffers.Normals(bucket.normals)
        descriptor.primitives = .triangles(Array(0..<UInt32(bucket.positions.count)))
        return ModelEntity(mesh: try await MeshResource(from: [descriptor]), materials: [material])
    }

    func build(material: (String) -> any RealityKit.Material, register: (ModelEntity, String) -> Void, sceneSort: ModelSortGroup) async throws {
        let a = centre - across * half, b = centre + across * half
        let low = min(ground(a), ground(b)), base = (ground(a) + ground(b)) / 2
        func at(_ s: Float, _ t: Float = 0) -> V2 { centre + across * s + travel * t }
        var body = M3DPitComplex.Mesh()
        // Pieds : colonne carrée sur platine.
        for side: Float in [-1, 1] {
            let foot = at(side * half)
            body.box("dark", centre: foot, y: low - 0.3, u: across, length: 1.1, width: 1.1, height: base + 0.15 - (low - 0.3))
            body.box("metal", centre: foot, y: base + 0.15, u: across, length: 0.5, width: 0.5, height: 7.0)
        }
        // Poutre en treillis : deux membrures et des diagonales alternées tous les mètres.
        let span = half * 2 + 1.0, chordLow = base + 6.15, chordHigh = base + 6.95
        for y in [chordLow, chordHigh] { body.box("metal", centre: centre, y: y, u: across, length: span, width: 0.16, height: 0.13) }
        let steps = Int(span.rounded(.down))
        for i in 0..<steps {
            let s0 = -span / 2 + span * Float(i) / Float(steps), s1 = -span / 2 + span * Float(i + 1) / Float(steps)
            let rising = i % 2 == 0
            let (y0, y1) = rising ? (chordLow + 0.13, chordHigh) : (chordHigh, chordLow + 0.13)
            func p(_ s: Float, _ y: Float) -> SIMD3<Float> { let q = at(s); return SIMD3(q.x, y, q.y) }
            body.quad("metal", p(s0, y0), p(s0 + 0.07, y0), p(s1 + 0.07, y1), p(s1, y1))
        }
        // Blocs de feux sous la poutre : boîtier noir, visière.
        let podLength: Float = 0.95, podDepth: Float = 0.46
        for k in 0..<5 {
            let s = (Float(k) - 2) * 1.45
            body.box("dark", centre: at(s), y: base + 4.65, u: across, length: podLength, width: podDepth, height: 1.5)
            body.box("beam", centre: at(s, -0.3), y: base + 6.0, u: across, length: podLength + 0.1, width: 0.2, height: 0.08)
        }
        for key in body.buckets.keys.sorted() {
            guard let model = try await entity(body, key: key, material: material(key), order: 110) else { continue }
            model.components.set(ModelSortGroupComponent(group: sceneSort, order: 110))
            model.components.set(DynamicLightShadowComponent(castsShadow: false))
            register(model, key)
            root.addChild(model)
        }
        // Feux : quatre disques par bloc, éteints (rouge sombre) ou allumés (rouge vif et halo).
        off = unlit(0x3A0808); on = unlit(0xFF2410)
        let facing = -travel
        for k in 0..<5 {
            let s = (Float(k) - 2) * 1.45
            var lamps = M3DPitComplex.Mesh(), halo = M3DPitComplex.Mesh()
            for column: Float in [-0.23, 0.23] {
                for row: Float in [5.7, 5.2] {
                    let c = at(s + column, -podDepth / 2 - 0.012)
                    lamps.disc("lamp", centre: SIMD3(c.x, base + row, c.y), facing: facing, radius: 0.17)
                    let h = at(s + column, -podDepth / 2 - 0.03)
                    halo.disc("halo", centre: SIMD3(h.x, base + row, h.y), facing: facing, radius: 0.36)
                }
            }
            guard let lampEntity = try await entity(lamps, key: "lamp", material: off!, order: 111),
                  let haloEntity = try await entity(halo, key: "halo", material: unlit(0xFF2410, opacity: 0.32), order: 112) else { continue }
            lampEntity.components.set(ModelSortGroupComponent(group: sceneSort, order: 111))
            haloEntity.components.set(ModelSortGroupComponent(group: sceneSort, order: 112))
            haloEntity.isEnabled = false
            root.addChild(lampEntity); root.addChild(haloEntity)
            pods.append((lampEntity, haloEntity))
        }
        apply(0)
    }

    private func apply(_ count: Int) {
        guard count != lit, let on, let off else { return }
        lit = count
        for (i, pod) in pods.enumerated() {
            let isOn = i < count
            pod.lamps.model?.materials = [isOn ? on : off]
            pod.halo.isEnabled = isOn
        }
    }

    /// `running` : les feux jouent leur séquence (13 s : un bloc par seconde, cinq blocs, pause, extinction, repos).
    func update(dt: Float, running: Bool) {
        guard !pods.isEmpty else { return }
        clock = running ? clock + dt : 0
        var count = 0
        if running {
            let c = clock.truncatingRemainder(dividingBy: 13)
            if c >= 1 && c < 7.2 { count = min(5, Int(c - 1) + 1) }
        }
        apply(count)
    }
}
