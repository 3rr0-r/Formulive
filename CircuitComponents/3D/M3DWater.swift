// M3DWater.swift — eau animée de la vue 3D, pour tous les circuits : tout vient du fond de carte (OSM).
// Une texture de distances (rive, plage, mer) accompagne la peinture du sol ; le dessin est dans M3DWater.metal.
import Foundation
import CoreGraphics
import Metal
import RealityKit
import SwiftUI
import UIKit

/// Rôle d'une forme du fond de carte dans le rendu de l'eau.
nonisolated enum M3DWaterRole: Sendable {
    case none
    /// Canal, bassin, port, réservoir : berges verticales et margelle.
    case water
    /// Étang, lac, rivière, fossé : berge naturelle, sans béton.
    case natural
    /// Mer ou baie : houle et écume.
    case sea
    /// Plage ou sable : l'eau y monte au lieu de buter contre un quai.
    case beach
    /// Pont, jetée ou bâtiment posé sur l'eau : reste solide.
    case deck

    init(category: String, subcategory: String?, bridge: Bool) {
        let built: Set<String> = ["canal", "basin", "dock", "harbour", "marina", "lock", "reservoir",
                                  "reflecting_pool", "swimming_pool", "fountain", "wastewater"]
        if category == "water" {
            self = subcategory == "sea" || subcategory == "bay" ? .sea : built.contains(subcategory ?? "") ? .water : .natural
        }
        else if subcategory == "beach" || subcategory == "sand" { self = .beach }
        else if category == "building" || subcategory == "pier" || subcategory == "breakwater"
                    || (bridge && (category == "road" || category == "raceway")) { self = .deck }
        else { self = .none }
    }
}

nonisolated enum M3DWaterField {
    static let resolution = 2048
    /// Tuiles proches de la caméra : même texture, refaite sur la seule tuile (0,3 à 0,5 m par pixel au lieu de 3,5).
    static let detailResolution = 1024
    /// Distance maximale à la mer pour qu'un sable soit traité comme une plage ; inférieure au débord des tuiles.
    static let coastalBeachReach: Float = 60
    /// Débord autour d'une tuile : au moins la portée des rives, pour que les distances restent justes à ses bords.
    static let detailMargin: Float = 70
    /// Portées codées dans la texture, en mètres ; mêmes valeurs dans M3DWater.metal.
    static let shoreRange: Float = 64
    static let beachRange: Float = 200

    /// Rouge : distance signée à la rive (positive dans l'eau). Vert : distance à la plage.
    /// Bleu : 1 = mer, 0,5 = berge construite (à moins de 8 m d'un canal ou d'un bassin), 0 = berge naturelle.
    /// `nil` quand la carte n'a aucune eau : le sol garde alors son matériau ordinaire.
    static func image(_ paint: Paint) throws -> CGImage? {
        guard paint.shapes.contains(where: { [.water, .natural, .sea].contains($0.role) }) else { return nil }
        let size = paint.pixelSize, count = size * size
        var water = try mask(paint, roles: [.water, .natural, .sea])
        let deck = try mask(paint, roles: [.deck])
        // Bord des ponts et quais anticrénelé lui aussi.
        for i in 0..<count where deck[i] > 0 { water[i] = min(water[i], 255 - deck[i]) }
        guard water.contains(where: { $0 > 127 }) else { return nil }
        let sea = try mask(paint, roles: [.sea])
        var beach = try mask(paint, roles: [.beach])
        try Task.checkCancellation()
        let metres = paint.metresPerPixel
        // Seules les plages de mer : le sable d'une dune ou d'un bunker ne fait pas déferler l'étang voisin.
        let toSea = distances(size: size) { sea[$0] > 127 }
        for i in 0..<count where toSea[i] * metres > coastalBeachReach { beach[i] = 0 }
        try Task.checkCancellation()
        let shore = signedDistances(size: size, coverage: water)
        try Task.checkCancellation()
        let toBeach = distances(size: size) { beach[$0] > 127 }
        let built = try mask(paint, roles: [.water])
        let toBuilt = distances(size: size) { built[$0] > 127 }
        var pixels = [UInt8](repeating: 255, count: count * 4)
        func byte(_ value: Float) -> UInt8 { UInt8(max(0, min(255, (value * 255).rounded()))) }
        for i in 0..<count {
            pixels[i * 4] = encoded(shore[i] * metres, range: shoreRange)
            pixels[i * 4 + 1] = byte(min(1, toBeach[i] * metres / beachRange).squareRoot())
            pixels[i * 4 + 2] = sea[i] > 127 ? 255 : toBuilt[i] * metres < 8 ? 128 : 0
        }
        return try rawImage(pixels, size: size)
    }

    /// Distance signée en mètres, en racine carrée : quelques centimètres de précision près du bord,
    /// au lieu d'un demi-mètre partout.
    static func encoded(_ signed: Float, range: Float) -> UInt8 {
        let value = 0.5 + (signed < 0 ? -0.5 : 0.5) * min(1, abs(signed) / range).squareRoot()
        return UInt8(max(0, min(255, (value * 255).rounded())))
    }

    /// Octets RGBA tels quels, sans gestion de couleur.
    static func rawImage(_ pixels: [UInt8], size: Int) throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw URLError(.cannotDecodeContentData) }
        return image
    }

    /// Aplanit la mer des cartes qui en ont une : surface à la hauteur des côtes, au lieu de suivre les fonds.
    @concurrent static func levelledSea(_ terrain: M3DEnvironment.Terrain, mapping: M3DEnvironment.Mapping,
                                        map: CircuitPreparedMap) async -> M3DEnvironment.Terrain {
        guard map.shapes.contains(where: { $0.waterRole == .sea }) else { return terrain }
        let columns = terrain.columns, rows = terrain.rows, m = mapping.matrix, t = mapping.translation
        // Un pixel par nœud du relief.
        let toNodes = CGAffineTransform(a: m[0][0] / terrain.step, b: m[0][1] / terrain.step,
            c: m[1][0] / terrain.step, d: m[1][1] / terrain.step,
            tx: (t[0] - terrain.x0) / terrain.step + 0.5, ty: (t[1] - terrain.north0) / terrain.step + 0.5)
        func nodes(_ roles: [M3DWaterRole]) -> [Bool] {
            var pixels = [UInt8](repeating: 0, count: columns * rows)
            pixels.withUnsafeMutableBytes { buffer in
                guard let context = CGContext(data: buffer.baseAddress, width: columns, height: rows, bitsPerComponent: 8,
                    bytesPerRow: columns, space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
                context.setShouldAntialias(false)
                context.concatenate(toNodes)
                context.setFillColor(gray: 1, alpha: 1)
                for shape in map.shapes where shape.filled && roles.contains(shape.waterRole) {
                    context.addPath(shape.path.cgPath)
                    context.fillPath(using: .evenOdd)
                }
            }
            // La première ligne de l'image est le nord : on revient à l'ordre du relief.
            return (0..<(columns * rows)).map { pixels[(rows - 1 - $0 / columns) * columns + $0 % columns] > 127 }
        }
        var result = terrain
        result.values = levelled(terrain.values, columns: columns, sea: nodes([.sea]), water: nodes([.sea, .water, .natural]))
        return result
    }

    /// Niveau de la mer : le bas (20 %) des hauteurs de la terre ferme qui la borde (les nœuds mouillés
    /// suivent les fonds). La mer prend ce niveau, et les autres eaux ne descendent jamais plus bas.
    static func levelled(_ values: [Double], columns: Int, sea: [Bool], water: [Bool]) -> [Double] {
        var coast: [Double] = []
        for i in values.indices {
            let neighbours = [i % columns > 0 ? i - 1 : i, i % columns < columns - 1 ? i + 1 : i,
                              max(i % columns, i - columns), min(values.count - columns + i % columns, i + columns)]
            if !water[i], neighbours.contains(where: { sea[$0] }) { coast.append(values[i]) }
        }
        guard !coast.isEmpty else { return values }
        coast.sort()
        let level = coast[coast.count / 5]
        return values.indices.map { sea[$0] ? level : water[$0] ? max(values[$0], level) : values[$0] }
    }

    struct Shape: @unchecked Sendable {
        let path: CGPath
        let role: M3DWaterRole
        let filled: Bool
        let width: CGFloat
    }
    struct Paint: @unchecked Sendable {
        let shapes: [Shape]
        let clip: CGPath
        let sourceToPixels: CGAffineTransform
        let pixelSize: Int
        let metresPerPixel: Float
    }

    @MainActor static func snapshot(map: CircuitPreparedMap, mapping: M3DEnvironment.Mapping,
                                    boundary: M3DEnvironment.Boundary, pixelSize: Int = resolution) -> Paint {
        // Même repère que la peinture du sol, à la résolution près.
        let transform = CircuitTerrainPaint.transform(mapping: mapping, boundary: boundary, pixelSize: pixelSize)
        let region = CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize).applying(transform.inverted())
        let shapes = map.shapes.compactMap { shape -> Shape? in
            guard shape.waterRole != .none, shape.bounds.intersects(region) else { return nil }
            return Shape(path: shape.path.cgPath, role: shape.waterRole, filled: shape.filled,
                width: shape.stroke.lineWidth)
        }
        return Paint(shapes: shapes, clip: map.clip.cgPath, sourceToPixels: transform,
            pixelSize: pixelSize, metresPerPixel: 2 * boundary.radiusMeters / Float(pixelSize))
    }

    /// Couverture anticrénelée (0 à 255) de ce que `draw` peint, dans le repère du sol.
    static func coverage(size: Int, transform: CGAffineTransform, clip: CGPath,
                         draw: (CGContext) throws -> Void) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: size * size)
        try pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: size, height: size, bitsPerComponent: 8,
                bytesPerRow: size, space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw URLError(.cannotDecodeContentData) }
            context.concatenate(transform)
            context.addPath(clip); context.clip()
            context.setFillColor(gray: 1, alpha: 1)
            context.setStrokeColor(gray: 1, alpha: 1)
            context.setLineCap(.round); context.setLineJoin(.round)
            try draw(context)
        }
        return pixels
    }

    private static func mask(_ paint: Paint, roles: [M3DWaterRole]) throws -> [UInt8] {
        try coverage(size: paint.pixelSize, transform: paint.sourceToPixels, clip: paint.clip) { context in
            context.setLineCap(.butt)
            for shape in paint.shapes where roles.contains(shape.role) {
                try Task.checkCancellation()
                context.addPath(shape.path)
                // Les plages arrivent souvent en contours fermés : on les remplit comme des surfaces.
                if shape.filled || shape.role == .beach { context.fillPath(using: .evenOdd) }
                else {
                    context.setLineWidth(shape.width * 1.6)
                    context.strokePath()
                }
            }
        }
    }

    /// Distance signée au bord, en pixels (positive dans la forme). La couverture anticrénelée place le bord à
    /// l'intérieur du pixel, et cette position se propage : pas de marches d'escalier le long des rives obliques.
    static func signedDistances(size: Int, coverage: [UInt8]) -> [Float] {
        func side(inside: Bool) -> [Float] {
            var d = [Float](repeating: 1e9, count: size * size)
            for y in 0..<size {
                for x in 0..<size {
                    let i = y * size + x, c = coverage[i]
                    if c > 0, c < 255 {
                        let offset = Float(c) / 255 - 0.5
                        d[i] = inside ? offset : -offset
                    } else {
                        // Bord tombant exactement entre deux pixels pleins.
                        let other: UInt8 = 255 - c
                        if (x > 0 && coverage[i - 1] == other) || (x < size - 1 && coverage[i + 1] == other)
                            || (y > 0 && coverage[i - size] == other) || (y < size - 1 && coverage[i + size] == other) {
                            d[i] = 0.5
                        }
                    }
                }
            }
            sweep(&d, size: size)
            return d
        }
        let within = side(inside: true), without = side(inside: false)
        return coverage.indices.map { i in
            let c = coverage[i]
            if c > 0, c < 255 { return Float(c) / 255 - 0.5 }
            return c > 127 ? within[i] : -without[i]
        }
    }

    /// Deux balayages : chaque pixel prend la plus petite valeur de ses voisins augmentée du pas.
    private static func sweep(_ d: inout [Float], size: Int) {
        let diagonal: Float = 1.41421356
        d.withUnsafeMutableBufferPointer { d in
            for y in 0..<size {
                for x in 0..<size {
                    let i = y * size + x
                    var v = d[i]
                    if x > 0 { v = min(v, d[i - 1] + 1) }
                    if y > 0 {
                        v = min(v, d[i - size] + 1)
                        if x > 0 { v = min(v, d[i - size - 1] + diagonal) }
                        if x < size - 1 { v = min(v, d[i - size + 1] + diagonal) }
                    }
                    d[i] = v
                }
            }
            for y in stride(from: size - 1, through: 0, by: -1) {
                for x in stride(from: size - 1, through: 0, by: -1) {
                    let i = y * size + x
                    var v = d[i]
                    if x < size - 1 { v = min(v, d[i + 1] + 1) }
                    if y < size - 1 {
                        v = min(v, d[i + size] + 1)
                        if x < size - 1 { v = min(v, d[i + size + 1] + diagonal) }
                        if x > 0 { v = min(v, d[i + size - 1] + diagonal) }
                    }
                    d[i] = v
                }
            }
        }
    }

    /// Distance (en pixels) de chaque pixel à la cible la plus proche : deux balayages 3-4 (erreur de quelques %).
    static func distances(size: Int, isTarget: (Int) -> Bool) -> [Float] {
        let far = Int32.max / 2
        var d = [Int32](repeating: far, count: size * size)
        for i in 0..<d.count where isTarget(i) { d[i] = 0 }
        d.withUnsafeMutableBufferPointer { d in
            for y in 0..<size {
                for x in 0..<size {
                    let i = y * size + x
                    var v = d[i]
                    if x > 0 { v = min(v, d[i - 1] + 3) }
                    if y > 0 {
                        v = min(v, d[i - size] + 3)
                        if x > 0 { v = min(v, d[i - size - 1] + 4) }
                        if x < size - 1 { v = min(v, d[i - size + 1] + 4) }
                    }
                    d[i] = v
                }
            }
            for y in stride(from: size - 1, through: 0, by: -1) {
                for x in stride(from: size - 1, through: 0, by: -1) {
                    let i = y * size + x
                    var v = d[i]
                    if x < size - 1 { v = min(v, d[i + 1] + 3) }
                    if y < size - 1 {
                        v = min(v, d[i + size] + 3)
                        if x < size - 1 { v = min(v, d[i + size + 1] + 4) }
                        if x > 0 { v = min(v, d[i + size - 1] + 4) }
                    }
                    d[i] = v
                }
            }
        }
        return d.map { Float($0) / 3 }
    }
}

/// Matériau du sol sur les circuits qui ont de l'eau : la peinture habituelle, plus l'eau animée.
/// Textures de distances (eau, routes) et la zone qu'elles couvrent.
struct M3DGroundArea {
    let water: TextureResource
    let roads: TextureResource
    let boundary: M3DEnvironment.Boundary
}

/// Matériau du sol en 3D : la peinture habituelle, plus les routes, la lumière des lampadaires et l'eau animée.
@MainActor
enum M3DWaterMaterial {
    private static let library = MTLCreateSystemDefaultDevice()?.makeDefaultLibrary()
    private static var dry: TextureResource?

    /// Zone sans eau : un pixel « très loin de toute rive et de toute plage ».
    static func dryTexture() throws -> TextureResource {
        if let dry { return dry }
        let image = try M3DWaterField.rawImage([0, 255, 0, 255], size: 1)
        let texture = try TextureResource.generate(from: image, withName: "ground-dry",
            options: .init(semantic: .raw, compression: .none, mipmapsMode: .none))
        dry = texture
        return texture
    }

    /// `state` : voir `state(strength:glow:)`.
    static func make(ground: TextureResource, area: M3DGroundArea, lit: Bool, state: Int) -> (any RealityKit.Material)? {
        guard let library else { return nil }
        let shader = CustomMaterial.SurfaceShader(named: lit ? "m3dGroundWaterLit" : "m3dGroundWaterFlat", in: library)
        guard var material = try? CustomMaterial(surfaceShader: shader, lightingModel: lit ? .lit : .unlit) else { return nil }
        material.baseColor = .init(tint: .white, texture: .init(ground))
        material.custom.texture = .init(area.water)
        // Emplacement de la rugosité : le shader fixe lui-même la rugosité, la place est libre.
        material.roughness.texture = .init(area.roads)
        material.custom.value = SIMD4(area.boundary.center[0], area.boundary.center[1],
            0.5 / area.boundary.radiusMeters, Float(state))
        return material
    }

    /// Un seul nombre pour le shader : relief 0 à 12 (0 = vue à plat, identique à la 2D), lampadaires 0 à 32.
    static func state(strength: Float, glow: Float) -> Int {
        Int((max(0, min(1, strength)) * 12).rounded()) + 16 * Int((max(0, min(1, glow)) * 32).rounded())
    }

    static func setting(_ state: Int, on material: any RealityKit.Material) -> any RealityKit.Material {
        guard var ground = material as? CustomMaterial, ground.custom.texture != nil else { return material }
        ground.custom.value.w = Float(state)
        return ground
    }
}
