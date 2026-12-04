//
//  M3DTrackGround.swift
//  Formulive
//
//  Essai (Réglages > Debug) : le sol réel autour de la piste remplace le ruban blanc en 3D.
//  Données de TRACK_GROUND/ (OpenStreetMap ODbL ; PDOK et basemap.at CC BY 4.0), exclues des builds Release.
//

import Foundation
import RealityKit
import Metal
import simd

nonisolated enum M3DTrackGround {
    struct File: Decodable, Sendable {
        struct Layer: Decodable, Sendable { let name: String; let triangles: [Float] }
        /// `line` : [est, nord, …]. Seuls les types connus de M3DBarriers.styles sont construits en volume.
        struct Barrier: Decodable, Sendable {
            let kind: String; let line: [Float]
            /// Murs de pneus seulement : bord arrière et centres des blocs TecPro.
            var back: [Float]? = nil, blocks: [Float]? = nil
            /// Piles de pneus seulement : couleur (orange, blue, navy), rangées en profondeur, colonnes le long.
            var colour: String? = nil, rows: Int? = nil, columns: Int? = nil
            /// TecPro dessinés à la main seulement : contour (est, nord, …) et triangles du dessus (6 valeurs chacun).
            var outline: [Float]? = nil, triangles: [Float]? = nil
        }
        /// Pont routier au-dessus de la piste (Suzuka) : la route `line` est levée de `height`, avec des rampes.
        struct Bridge: Decodable, Sendable {
            let line: [Float], width: Float, height: Float, ramp: Float
            /// Mètres le long de `line` où passe la route du dessous : [début, fin].
            var opening: [Float]? = nil
            /// Tronçon dessiné par l'app (autour de l'ouverture) : [début, fin] le long de `line`.
            var zone: [Float]? = nil
            /// Axe et largeur de la route du dessous : elle reste au sol, entre deux murs.
            var under: [Float]? = nil
            var cut: Float? = nil
            var roadLeft: Float? = nil, roadRight: Float? = nil, shoulder: Float? = nil
        }
        let originLonLat: [Double]
        let layers: [Layer]
        var barriers: [Barrier]? = nil
        var bridges: [Bridge]? = nil
        /// Grille réelle : [mètres au-delà de la distance 0, mètres à gauche de la ligne] par place, P1 d'abord.
        var grid: [[Float]]? = nil
        /// Circuit éclairé par des projecteurs pour ses séances de nuit.
        var floodlit: Bool? = nil

        /// Carré englobant le sol, pour un champ des routes net.
        var region: M3DEnvironment.Boundary? {
            var low = SIMD2<Float>(repeating: .greatestFiniteMagnitude), high = -low
            for layer in layers {
                for i in stride(from: 0, to: layer.triangles.count - 1, by: 2) {
                    let p = SIMD2(layer.triangles[i], layer.triangles[i + 1])
                    low = simd_min(low, p); high = simd_max(high, p)
                }
            }
            guard low.x < high.x, low.y < high.y else { return nil }
            let centre = (low + high) / 2
            return .init(center: [centre.x, centre.y], radiusMeters: max(high.x - low.x, high.y - low.y) / 2 + 30)
        }
    }

    /// Natures connues du shader (même ordre que `trackPalette` dans M3DWater.metal) et hauteur au-dessus du terrain (m).
    /// Les secteurs (0,6 m) restent au-dessus.
    static let kinds: [(name: String, lift: Float)] = [
        ("rough", 0.31), ("grass", 0.34), ("dirt", 0.36), ("tarmac", 0.37), ("paved", 0.37), ("concrete", 0.38),
        ("gravel", 0.40), ("painted", 0.43), ("track", 0.46), ("line", 0.50), ("kerbRed", 0.53), ("kerbWhite", 0.53),
        ("kerbDark", 0.53), ("paintRed", 0.43), ("paintWhite", 0.435), ("paintBlue", 0.425), ("pit", 0.47),
        // Matières des volumes (M3DBarriers).
        ("wall", 0.3), ("metal", 0.3), ("tyre", 0.3), ("tecpro", 0.3), ("belt", 0.3), ("lamp", 0.3),
        ("paintGreen", 0.426), ("paintYellow", 0.4275), ("paintCyan", 0.4265), ("kerbOrange", 0.53), ("paintBlack", 0.43),
        // Piles de pneus (M3DBarriers.tyrePile).
        ("tyreOrange", 0.3), ("tyreBlue", 0.3), ("tyreNavy", 0.3)]

    static func fileName(circuit: String) -> String {
        circuit.folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
            .lowercased().replacingOccurrences(of: " ", with: "_") + "_ground"
    }
    static func resource(circuit: String) -> URL? {
        Bundle.main.url(forResource: fileName(circuit: circuit), withExtension: "json")
    }
    /// Le sol réel sera dessiné pour ce circuit (sous réserve que son origine concorde).
    static func isAvailable(circuit: String?) -> Bool {
        guard AppDebug.isOn(AppDebug.Key.trackGround), let circuit else { return false }
        return resource(circuit: circuit) != nil
    }

    /// nil : interrupteur coupé, circuit sans fichier, ou fichier calé sur une autre origine (le ruban blanc reste).
    static func load(circuit: String, origin: [Double]) -> File? {
        guard AppDebug.isOn(AppDebug.Key.trackGround), origin.count == 2 else { return nil }
        guard let url = resource(circuit: circuit),
              let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(File.self, from: data),
              file.originLonLat.count == 2,
              // 0,00001° ≈ 1 m
              zip(file.originLonLat, origin).allSatisfy({ abs($0 - $1) < 0.00001 }),
              file.layers.allSatisfy({ $0.triangles.count % 6 == 0 && $0.triangles.allSatisfy(\.isFinite) }),
              (file.barriers ?? []).allSatisfy({ barrier in
                  [barrier.line, barrier.back ?? [], barrier.blocks ?? [], barrier.outline ?? [], barrier.triangles ?? []].allSatisfy { $0.count % 2 == 0 && $0.allSatisfy(\.isFinite) }
                      && (barrier.triangles ?? []).count % 6 == 0
                      && (1...12).contains(barrier.rows ?? 1) && (1...40).contains(barrier.columns ?? 1)
              }),
              (file.bridges ?? []).allSatisfy({ bridge in
                  bridge.line.count % 2 == 0 && bridge.line.count >= 4 && bridge.line.allSatisfy(\.isFinite)
                      && bridge.width > 0 && bridge.height > 0 && bridge.ramp > 0
              }),
              (file.grid ?? []).allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) })
        else { return nil }
        return file
    }

    @MainActor private static let library = MTLCreateSystemDefaultDevice()?.makeDefaultLibrary()

    /// Même éclairage que le sol des circuits : `state` et `area` viennent de M3DWaterMaterial.
    @MainActor static func material(kind: Int, area: M3DGroundArea, lit: Bool, state: Int, floodlit: Bool) -> (any RealityKit.Material)? {
        guard let library else { return nil }
        let shader = CustomMaterial.SurfaceShader(named: lit ? "m3dTrackGroundLit" : "m3dTrackGroundFlat", in: library)
        guard var material = try? CustomMaterial(surfaceShader: shader, lightingModel: lit ? .lit : .unlit) else { return nil }
        // Présente pour que M3DWaterMaterial.setting mette aussi ce matériau à jour.
        material.custom.texture = .init(area.water)
        material.faceCulling = .none
        material.roughness.texture = .init(area.roads)
        material.metallic.scale = Float(kind + (floodlit ? 32 : 0)) / 64
        material.custom.value = SIMD4(area.boundary.center[0], area.boundary.center[1],
            0.5 / area.boundary.radiusMeters, Float(state))
        return material
    }

    /// Un maillage par nature de surface, sans matériau : l'appelant les pose selon l'éclairage.
    @MainActor static func meshes(_ file: File, terrain: M3DEnvironment.Terrain, relief: Bool) async throws -> [(kind: Int, mesh: MeshResource)] {
        var result: [(kind: Int, mesh: MeshResource)] = []
        let bridges = file.bridges ?? []
        let flatGround: (Float, Float) -> Float = { relief ? terrain.height(east: $0, north: $1) : 0 }
        let profiles = bridges.compactMap { b in
            M3DBarriers.BridgeProfile(line: b.line, opening: b.opening, zone: b.zone, under: b.under, cut: b.cut,
                                        left: b.roadLeft, right: b.roadRight, shoulder: b.shoulder, clearance: b.height, crest: b.ramp, ground: flatGround)
        }
        for layer in file.layers {
            guard let kind = kinds.firstIndex(where: { $0.name == layer.name }), !layer.triangles.isEmpty else { continue }
            let lift = kinds[kind].lift
            let positions = await Task.detached(priority: .utility) {
                stride(from: 0, to: layer.triangles.count, by: 2).map { i -> SIMD3<Float> in
                    let east = layer.triangles[i], north = layer.triangles[i + 1]
                    let ground = relief ? terrain.height(east: east, north: north) : 0
                    let extra = profiles.reduce(Float(0)) { max($0, $1.lift(east, north, ground: ground)) }
                    return SIMD3(east, ground + lift + extra, -north)
                }
            }.value
            let mesh = try await resource(layer.name, positions: positions,
                                          normals: Array(repeating: SIMD3<Float>(0, 1, 0), count: positions.count))
            result.append((kind, mesh))
        }
        // Un maillage par matière pour tout le circuit.
        let barriers = file.barriers ?? []
        let built = await Task.detached(priority: .utility) {
            let flat: (Float, Float) -> Float = { relief ? terrain.height(east: $0, north: $1) : 0 }
            // Les barrières posées sur une chaussée relevée par un pont suivent le relèvement.
            let ground: (Float, Float) -> Float = { e, n in
                let g = flat(e, n)
                return g + profiles.reduce(Float(0)) { max($0, $1.lift(e, n, ground: g)) }
            }
            var all: M3DBarriers.Parts = [:]
            for barrier in barriers {
                let parts: M3DBarriers.Parts
                if barrier.kind == "floodmast" {
                    parts = M3DBarriers.floodMast(line: barrier.line, height: ground)
                } else if barrier.kind == "underpass" {
                    parts = M3DBarriers.underpass(line: barrier.line, height: ground)
                } else if barrier.kind == "tyrewall", let back = barrier.back {
                    parts = M3DBarriers.tyreWall(front: barrier.line, back: back, blocks: barrier.blocks ?? [], height: ground)
                } else if barrier.kind == "tyrepile", let back = barrier.back {
                    parts = M3DBarriers.tyrePile(front: barrier.line, back: back, rows: barrier.rows ?? 1,
                                                 columns: barrier.columns ?? 1, colour: barrier.colour ?? "navy", height: ground)
                } else if barrier.kind == "tecpro", let outline = barrier.outline, let triangles = barrier.triangles {
                    parts = M3DBarriers.tecpro(outline: outline, triangles: triangles, colour: barrier.colour ?? "blue", height: ground)
                } else if barrier.kind == "startlights" {
                    continue                                // portique animé : M3DStartGantry
                } else if barrier.kind == "footbridge" {
                    parts = M3DBarriers.footbridge(line: barrier.line, height: ground)
                } else if let style = M3DBarriers.styles[barrier.kind] {
                    parts = M3DBarriers.build(line: barrier.line, style: style, height: ground)
                } else { continue }
                for (name, mesh) in parts {
                    all[name, default: .init()].positions += mesh.positions
                    all[name, default: .init()].normals += mesh.normals
                }
            }
            for profile in profiles {                    // tablier, murs et rives des ponts routiers
                let width = bridges.first?.width ?? 12
                let parts = [M3DBarriers.bridgeDeck(profile: profile, width: width),
                             M3DBarriers.bridgeWalls(profile: profile, ground: flat),
                             M3DBarriers.bridgeRails(profile: profile)]
                for part in parts {
                    for (name, mesh) in part {
                        all[name, default: .init()].positions += mesh.positions
                        all[name, default: .init()].normals += mesh.normals
                    }
                }
            }
            return all
        }.value
        for (name, part) in built where !part.positions.isEmpty {
            guard let kind = kinds.firstIndex(where: { $0.name == name }) else { continue }
            result.append((kind, try await resource(name, positions: part.positions, normals: part.normals)))
        }
        return result
    }

    @MainActor private static func resource(_ name: String, positions: [SIMD3<Float>], normals: [SIMD3<Float>]) async throws -> MeshResource {
        var descriptor = MeshDescriptor(name: "track_ground-\(name)-\(UUID().uuidString)")
        descriptor.positions = MeshBuffers.Positions(positions)
        descriptor.normals = MeshBuffers.Normals(normals)
        descriptor.primitives = .triangles(Array(0..<UInt32(positions.count)))
        let mesh = try await MeshResource(from: [descriptor])
        try Task.checkCancellation()
        return mesh
    }
}
