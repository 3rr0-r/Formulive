// M3DRoads.swift — routes de la vue 3D : une texture de distances (chaussée, chemins, marquage) lue par le shader
// du sol (M3DWater.metal), qui en tire bords nets, bordures, marquage et lumière des lampadaires.
import Foundation
import CoreGraphics
import SwiftUI

/// Nature d'une voie du fond de carte. `width` : largeur dessinée en mètres, jamais sous le trait de 5 m du fond.
nonisolated enum M3DRoadKind: Equatable, Sendable {
    case none
    /// Axe principal : chaussée large avec marquage central.
    case main(width: Float)
    case street(width: Float)
    case path

    init(category: String, subcategory: String?, tunnel: Bool) {
        guard !tunnel, category == "road" || category == "raceway" else { self = .none; return }
        if category == "raceway" { self = .street(width: 11); return }
        let kind = subcategory ?? ""
        if kind.hasSuffix("_link") { self = .street(width: 6); return }
        switch kind {
        case "motorway": self = .main(width: 12)
        case "trunk": self = .main(width: 11)
        case "primary": self = .main(width: 10)
        case "secondary": self = .main(width: 9)
        case "tertiary": self = .main(width: 8)
        case "residential", "unclassified", "living_street", "road": self = .street(width: 6.5)
        case "footway", "path", "cycleway", "steps", "track", "pedestrian", "bridleway", "corridor", "platform": self = .path
        default: self = .street(width: 5)
        }
    }
}

nonisolated enum M3DRoadField {
    /// Portées codées dans la texture, en mètres ; mêmes valeurs dans M3DWater.metal.
    static let edgeRange: Float = 32
    static let markingRange: Float = 8

    struct Shape: @unchecked Sendable {
        let path: CGPath
        let kind: M3DRoadKind
        let filled: Bool
        /// Largeur d'un mètre dans l'unité de la carte.
        let metre: CGFloat
    }
    struct Paint: @unchecked Sendable {
        let shapes: [Shape]
        let clip: CGPath
        let sourceToPixels: CGAffineTransform
        let pixelSize: Int
        let metresPerPixel: Float
        /// Sol de piste réel affiché : les autres routes restent d'un gris sombre, sans accotement ni bordure.
        var plain = false
        /// Tracé du circuit dans le fond de carte : quand le sol réel est affiché, aucune route n'est dessinée
        /// à moins de `trackClearanceMetres` de son axe (parkings et voies de service trop proches de la piste).
        var track: [CGPath] = []
    }

    /// Distance à l'axe du circuit sous laquelle une route du fond n'est plus dessinée quand le sol réel est affiché.
    static let trackClearanceMetres: Float = 30

    /// `raceway` faux : le sol de piste réel dessine lui-même le circuit ; son ancien tracé ne donne plus ni chaussée ni lueur.
    @MainActor static func snapshot(map: CircuitPreparedMap, mapping: M3DEnvironment.Mapping,
                                    boundary: M3DEnvironment.Boundary, pixelSize: Int, raceway: Bool = true) -> Paint {
        let transform = CircuitTerrainPaint.transform(mapping: mapping, boundary: boundary, pixelSize: pixelSize)
        let region = CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize).applying(transform.inverted())
        let shapes = map.shapes.compactMap { shape -> Shape? in
            guard shape.roadKind != .none, raceway || shape.category != "raceway", shape.bounds.intersects(region) else { return nil }
            // Trait du fond : 10 m pour un circuit, 5 m pour une route.
            let painted: CGFloat = shape.category == "raceway" ? 10 : 5
            return Shape(path: shape.path.cgPath, kind: shape.roadKind, filled: shape.filled,
                metre: shape.stroke.lineWidth / painted)
        }
        let track = map.shapes.compactMap { shape -> CGPath? in
            shape.category == "raceway" && shape.roadKind != .none && shape.bounds.intersects(region) ? shape.path.cgPath : nil
        }
        return Paint(shapes: shapes, clip: map.clip.cgPath, sourceToPixels: transform,
            pixelSize: pixelSize, metresPerPixel: 2 * boundary.radiusMeters / Float(pixelSize), plain: !raceway, track: track)
    }

    /// Rouge : distance signée au bord d'une chaussée (positive dessus). Vert : plein quand les routes doivent rester discrètes.
    /// Bleu : de même pour le pointillé central, calculé seulement quand un pixel fait moins d'un mètre.
    static func image(_ paint: Paint) throws -> CGImage {
        let size = paint.pixelSize, count = size * size
        var pixels = [UInt8](repeating: 0, count: count * 4)
        func layer(_ channel: Int, range: Float, draw: (CGContext, Shape) -> Void) throws {
            let coverage = try M3DWaterField.coverage(size: size, transform: paint.sourceToPixels, clip: paint.clip) { context in
                for shape in paint.shapes {
                    try Task.checkCancellation()
                    draw(context, shape)
                }
            }
            // Rien à dessiner : le canal reste à « très loin » (0).
            guard coverage.contains(where: { $0 > 0 }) else { return }
            let distance = M3DWaterField.signedDistances(size: size, coverage: coverage)
            for i in 0..<count { pixels[i * 4 + channel] = M3DWaterField.encoded(distance[i] * paint.metresPerPixel, range: range) }
        }
        func stroke(_ context: CGContext, _ shape: Shape, width: Float) {
            context.addPath(shape.path)
            if shape.filled { context.fillPath(using: .evenOdd) }
            else { context.setLineWidth(CGFloat(width) * shape.metre); context.strokePath() }
        }
        try layer(0, range: edgeRange) { context, shape in
            switch shape.kind {
            case .main(let width), .street(let width): stroke(context, shape, width: width)
            default: break
            }
        }
        // Sol de piste réel affiché : les routes du fond trop proches de l'axe du circuit ne sont plus dessinées.
        if paint.plain && !paint.track.isEmpty {
            let scale = sqrt(abs(paint.sourceToPixels.a * paint.sourceToPixels.d - paint.sourceToPixels.b * paint.sourceToPixels.c))
            let near = try M3DWaterField.coverage(size: size, transform: paint.sourceToPixels, clip: paint.clip) { context in
                context.setLineWidth(CGFloat(2 * trackClearanceMetres / max(paint.metresPerPixel * Float(scale), 1e-6)))
                for path in paint.track {
                    context.addPath(path)
                    context.strokePath()
                }
            }
            for i in 0..<count where near[i] > 0 { pixels[i * 4 + 0] = 0 }   // « très loin » : aucune chaussée
        }
        // Chemins piétons : ni dessinés ni éclairés en 3D.
        if paint.plain { for i in 0..<count { pixels[i * 4 + 1] = 255 } }
        if paint.metresPerPixel < 1 {
            try layer(2, range: markingRange) { context, shape in
                guard case .main = shape.kind, !shape.filled else { return }
                context.setLineDash(phase: 0, lengths: [3 * shape.metre, 5 * shape.metre])
                context.setLineCap(.butt)
                stroke(context, shape, width: 0.3)
                context.setLineDash(phase: 0, lengths: [])
                context.setLineCap(.round)
            }
        }
        for i in 0..<count { pixels[i * 4 + 3] = 255 }
        return try M3DWaterField.rawImage(pixels, size: size)
    }
}
