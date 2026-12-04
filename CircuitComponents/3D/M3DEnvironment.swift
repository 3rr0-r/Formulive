import Foundation
import simd
import CoreGraphics
import SwiftUI
import UIKit

struct M3DOptions: Equatable {
    var green: Bool
    var buildings: Bool
    var estimated: Bool
    var terrain: Bool
    var realisticSunlight: Bool = false
    var buildingsHideTrack: Bool = true
}

struct M3DEnvironment: Decodable, Sendable {
    struct PreparedBatch: Decodable, Sendable {
        struct Part: Decodable, Sendable {
            let offset: Int
            let count: Int
            let minimum: [Float]
            let maximum: [Float]
        }
        let name: String
        let onTrack: Bool
        let positions: [Float]
        let normals: [Float]
        let indices: [UInt32]
        let parts: [Part]
        /// Lot de monument (M3DLandmarks) : couleur, nature et rectangle de fenêtres par sommet. Absent des cartes du serveur.
        struct Landmark: Decodable, Sendable {
            /// Hauteur du terrain sous le monument, déjà comprise dans les positions ; nil s'il suit le terrain (tunnel).
            var base: Float?
            var paint: [UInt8]
            var kinds: [UInt8]
            var walls: [SIMD4<Float>]
        }
        var landmark: Landmark? = nil
    }
    struct Mapping: Decodable, Sendable {
        let matrix: [[Double]]
        let translation: [Double]
        let sourceControlX: [Double]
        let sourceControlY: [Double]
        let rmsMeters: Double
        let p95Meters: Double
    }
    struct Terrain: Decodable, Sendable {
        let x0: Double
        let north0: Double
        let step: Double
        let columns: Int
        let rows: Int
        var values: [Double]
        nonisolated func normal(east: Float,north: Float,elevation: Float) -> SIMD3<Float> {
            let x=min(Double(columns-1)-0.0001,max(0,(Double(east)-x0)/step))
            let y=min(Double(rows-1)-0.0001,max(0,(Double(north)-north0)/step))
            let c=Int(x),r=Int(y),fx=x-Double(c),fy=y-Double(r)
            let a=values[r*columns+c],b=values[r*columns+c+1]
            let d=values[(r+1)*columns+c],e=values[(r+1)*columns+c+1]
            let dx=(fx+fy<=1 ? b-a : e-d)/step
            let dn=(fx+fy<=1 ? d-a : e-b)/step
            // World z is minus geographic north. The normal remains upwards.
            return simd_normalize(SIMD3(-Float(dx)*elevation,1,Float(dn)*elevation))
        }
        /// Relief aplani dans des anneaux (est, nord) à leur hauteur moyenne, raccord en douceur sur `margin` mètres autour.
        nonisolated mutating func flatten(_ rings: [[SIMD2<Float>]], margin: Float) {
            let points = rings.flatMap { $0 }
            guard let first = points.first, columns > 1, rows > 1 else { return }
            let lo = points.reduce(first) { simd_min($0, $1) } - margin, hi = points.reduce(first) { simd_max($0, $1) } + margin
            let c0 = max(0, Int(floor((Double(lo.x) - x0) / step))), c1 = min(columns - 1, Int(ceil((Double(hi.x) - x0) / step)))
            let r0 = max(0, Int(floor((Double(lo.y) - north0) / step))), r1 = min(rows - 1, Int(ceil((Double(hi.y) - north0) / step)))
            guard c0 <= c1, r0 <= r1 else { return }
            func gap(_ p: SIMD2<Float>) -> Float {
                if rings.contains(where: { M3DLandmarks.contains($0, p) }) { return 0 }
                var best = Float.greatestFiniteMagnitude
                for ring in rings {
                    for i in ring.indices {
                        let a = ring[i], b = ring[(i + 1) % ring.count], ab = b - a
                        let t = max(0, min(1, simd_dot(p - a, ab) / max(simd_dot(ab, ab), 0.0001)))
                        best = min(best, simd_distance(p, a + ab * t))
                    }
                }
                return best
            }
            var inside: [Double] = [], near: [(index: Int, gap: Float)] = []
            for r in r0...r1 {
                for c in c0...c1 {
                    let g = gap(SIMD2(Float(x0 + Double(c) * step), Float(north0 + Double(r) * step)))
                    if g == 0 { inside.append(values[r * columns + c]) }
                    if g < margin { near.append((r * columns + c, g)) }
                }
            }
            guard !inside.isEmpty else { return }
            let target = inside.reduce(0, +) / Double(inside.count)
            for n in near {
                let t = Double(n.gap / margin), w = 1 - t * t * (3 - 2 * t)
                values[n.index] += (target - values[n.index]) * w
            }
        }
        nonisolated func height(east: Float, north: Float) -> Float {
            let x = min(Double(columns - 1) - 0.0001, max(0, (Double(east) - x0) / step))
            let y = min(Double(rows - 1) - 0.0001, max(0, (Double(north) - north0) / step))
            let c = Int(x), r = Int(y), fx = x - Double(c), fy = y - Double(r)
            let a = values[r * columns + c], b = values[r * columns + c + 1]
            let d = values[(r + 1) * columns + c], e = values[(r + 1) * columns + c + 1]
            if fx + fy <= 1 { return Float(a + (b-a)*fx + (d-a)*fy) }
            return Float(e + (d-e)*(1-fx) + (b-e)*(1-fy))
        }
    }
    struct Boundary: Decodable, Sendable {
        let center: [Float]
        let radiusMeters: Float
    }
    let mapBoundary: Boundary
    let mapping: Mapping
    var terrain: Terrain
    let buildingCount: Int
    let estimatedCount: Int
    let greenAreaCount: Int
    let preparedSchema: Int?
    var preparedBuildings: [PreparedBatch]?
    var landmarkColours: [String]? = nil
    var landmarkCredits: [String]? = nil
    /// Renseignés par PrototypeMapServer pour le sol de piste (M3DTrackGround) ; absents du fichier serveur.
    var circuitName: String? = nil
    var originLonLat: [Double]? = nil

    func world(_ point: CGPoint, relief: Bool, lift: Float = 0) -> SIMD3<Float> {
        let x = Double(point.x), y = Double(point.y)
        let east = Float(x * mapping.matrix[0][0] + y * mapping.matrix[1][0] + mapping.translation[0])
        let north = Float(x * mapping.matrix[0][1] + y * mapping.matrix[1][1] + mapping.translation[1])
        return SIMD3(east, (relief ? terrain.height(east: east, north: north) : 0) + lift, -north)
    }

    static func loadPrepared(_ bytes: Data) throws -> Self {
        let scene=try JSONDecoder().decode(Self.self,from: bytes)
        guard scene.preparedSchema == 1, let batches=scene.preparedBuildings,
              scene.mapBoundary.center.count == 2, scene.mapBoundary.center.allSatisfy(\.isFinite),
              scene.mapBoundary.radiusMeters.isFinite, scene.mapBoundary.radiusMeters>0,
              scene.mapping.matrix.count == 2,scene.mapping.matrix.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) }),
              scene.mapping.translation.count == 2,scene.mapping.translation.allSatisfy(\.isFinite),
              scene.terrain.columns>1,scene.terrain.columns<=258,scene.terrain.rows>1,scene.terrain.rows<=258,
              scene.terrain.step.isFinite,scene.terrain.step>0,
              scene.terrain.values.count == scene.terrain.rows*scene.terrain.columns,
              scene.terrain.values.allSatisfy(\.isFinite),batches.count<=10000 else { throw URLError(.cannotDecodeContentData) }
        for batch in batches {
            try Task.checkCancellation()
            guard !batch.positions.isEmpty,batch.positions.count<=3000000,batch.positions.count % 3 == 0,
                  batch.positions.allSatisfy(\.isFinite),
                  batch.normals.count == batch.positions.count,
                  batch.normals.allSatisfy(\.isFinite),
                  !batch.indices.isEmpty,batch.indices.count % 3 == 0,
                  batch.indices.allSatisfy({ Int($0)<batch.positions.count/3 }) else { throw URLError(.cannotDecodeContentData) }
            var offset=0
            for part in batch.parts {
                guard part.offset == offset,part.count>0,part.count % 3 == 0,
                      part.count<=batch.indices.count-offset,
                      part.minimum.count == 3,part.maximum.count == 3,
                      part.minimum.allSatisfy(\.isFinite),part.maximum.allSatisfy(\.isFinite) else { throw URLError(.cannotDecodeContentData) }
                offset+=part.count
            }
            guard offset == batch.indices.count else { throw URLError(.cannotDecodeContentData) }
        }
        return scene
    }

}

// Vector files remain the source of truth. This transient GPU paint is generated
// once from exactly the paths used by the ordinary 2D Canvas, not from its UI.
nonisolated enum CircuitTerrainPaint {
    // 4096² RGBA = 64 MiB before mipmaps; shared by all terrain chunks.
    static let resolution = 4096
    struct Shape: @unchecked Sendable {
        let path: CGPath
        let rgba: [CGFloat]
        let filled: Bool
        let width: CGFloat
        let cap: CGLineCap
        let join: CGLineJoin
        let miter: CGFloat
        let dash: [CGFloat]
        let dashPhase: CGFloat
    }
    struct Paint: @unchecked Sendable {
        let shapes: [Shape]
        let clip: CGPath
        let sourceToPixels: CGAffineTransform
        let pixelSize: Int
    }
    /// CGContext raster coordinates and mesh UVs use the SAME north/east map.
    static func transform(mapping: M3DEnvironment.Mapping,boundary: M3DEnvironment.Boundary,pixelSize: Int) -> CGAffineTransform {
        let radius = CGFloat(boundary.radiusMeters), scale = CGFloat(pixelSize)/(2*radius)
        let m = mapping.matrix,t = mapping.translation
        return CGAffineTransform(a: m[0][0]*scale,b: m[0][1]*scale,
            c: m[1][0]*scale,d: m[1][1]*scale,
            tx: (t[0]-Double(boundary.center[0])+Double(radius))*Double(scale),
            ty: (t[1]-Double(boundary.center[1])+Double(radius))*Double(scale))
    }
    @MainActor static func snapshot(map: CircuitPreparedMap,mapping: M3DEnvironment.Mapping,
                                   boundary: M3DEnvironment.Boundary,showsGreen: Bool,pixelSize: Int = CircuitTerrainPaint.resolution,
                                   hidden: [[SIMD2<Float>]] = [],paved: [[SIMD2<Float>]] = []) -> Paint {
        let m = mapping.matrix,t = mapping.translation
        let transform = transform(mapping: mapping,boundary: boundary,pixelSize: pixelSize)
        let sourceBounds = CGRect(x: 0,y: 0,width: pixelSize,height: pixelSize).applying(transform.inverted())
        let indices = map.surfaces.visible(in: sourceBounds,shapes: map.shapes)
            + map.lines.visible(in: sourceBounds,shapes: map.shapes)
        let order = indices.map { map.shapes[$0] }
        let onTop: Set<String> = ["building","road","raceway"]
        let shapes = order.compactMap { shape -> (top: Bool, shape: Shape)? in
            if !showsGreen && ["green","forest","agriculture"].contains(shape.category) { return nil }
            // Sentiers et pistes piétonnes : absents de la 3D. Les places (surfaces) restent.
            if shape.roadKind == .path && !shape.filled { return nil }
            // Emprises au sol (tribune, ancien bloc des stands) remplacées par le bâtiment des stands procédural.
            if !hidden.isEmpty, shape.filled, shape.category == "building" || shape.category == "road" {
                let x = Double(shape.bounds.midX), y = Double(shape.bounds.midY)
                let centre = SIMD2(Float(m[0][0]*x + m[1][0]*y + t[0]), Float(m[0][1]*x + m[1][1]*y + t[1]))
                if hidden.contains(where: { M3DLandmarks.contains($0, centre) }) { return nil }
            }
            var red: CGFloat = 0,green: CGFloat = 0,blue: CGFloat = 0,alpha: CGFloat = 1
            UIColor(shape.color).getRed(&red,green: &green,blue: &blue,alpha: &alpha)
            return (onTop.contains(shape.category), Shape(path: shape.path.cgPath,rgba: [red,green,blue,alpha*CGFloat(CIRCUIT_MAP_OPACITY)],
                filled: shape.filled,width: shape.stroke.lineWidth,cap: shape.stroke.lineCap,
                join: shape.stroke.lineJoin,miter: shape.stroke.miterLimit,dash: shape.stroke.dash,
                dashPhase: shape.stroke.dashPhase))
        }
        // Enrobé du paddock (est, nord vers la carte source), sous les routes et bâtiments, sur les espaces verts.
        let toSource = CGAffineTransform(a: m[0][0],b: m[0][1],c: m[1][0],d: m[1][1],tx: t[0],ty: t[1]).inverted()
        let asphalt = paved.map { ring -> Shape in
            let path = CGMutablePath()
            path.addLines(between: ring.map { CGPoint(x: CGFloat($0.x),y: CGFloat($0.y)).applying(toSource) })
            path.closeSubpath()
            return Shape(path: path,rgba: [0.20,0.21,0.23,1],filled: true,width: 0,cap: .butt,join: .miter,miter: 10,dash: [],dashPhase: 0)
        }
        return Paint(shapes: shapes.filter { !$0.top }.map(\.shape) + asphalt + shapes.filter(\.top).map(\.shape),
            clip: map.clip.cgPath,sourceToPixels: transform,pixelSize: pixelSize)
    }
    static func uv(east: Float,north: Float,boundary: M3DEnvironment.Boundary) -> SIMD2<Float> {
        let diameter = 2*boundary.radiusMeters
        return SIMD2((east-boundary.center[0])/diameter+0.5,
                     (north-boundary.center[1])/diameter+0.5)
    }
    static func draw(_ paint: Paint) throws -> CGImage {
        try Task.checkCancellation()
        let resolution = paint.pixelSize
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,width: resolution,height: resolution,bitsPerComponent: 8,
                bytesPerRow: resolution*4,space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw URLError(.cannotDecodeContentData) }
        context.setFillColor(CGColor(gray: 0,alpha: 1))
        context.fill(CGRect(x: 0,y: 0,width: resolution,height: resolution))
        context.setAllowsAntialiasing(true)
        context.concatenate(paint.sourceToPixels)
        context.addPath(paint.clip); context.clip()
        for shape in paint.shapes {
            try Task.checkCancellation()
            context.addPath(shape.path)
            let c = shape.rgba
            if shape.filled {
                context.setFillColor(red: c[0],green: c[1],blue: c[2],alpha: c[3])
                context.drawPath(using: .eoFill)
            } else {
                context.setStrokeColor(red: c[0],green: c[1],blue: c[2],alpha: c[3])
                context.setLineWidth(shape.width); context.setLineCap(shape.cap)
                context.setLineJoin(shape.join); context.setMiterLimit(shape.miter)
                context.setLineDash(phase: shape.dashPhase,lengths: shape.dash)
                context.strokePath()
            }
        }
        guard let image = context.makeImage() else { throw URLError(.cannotDecodeContentData) }
        return image
    }
}

// Immutable building surfaces prepared once, away from the UI actor.
nonisolated enum M3DBuildingGeometry {
    struct Surface: Sendable {
        let positions: [SIMD3<Float>]
        let normals: [SIMD3<Float>]
        let indices: [UInt32]
        let minimum: SIMD3<Float>
        let maximum: SIMD3<Float>
        var onTrack = false

        // Double-sided Möller–Trumbore test on the camera -> driver segment.
        // A bounding box is only a broad phase; an empty courtyard never counts.
        func intersects(from eye: SIMD3<Float>,to target: SIMD3<Float>) -> Bool {
            let d=target-eye
            for i in stride(from: 0,to: indices.count,by: 3) {
                let a=positions[Int(indices[i])],b=positions[Int(indices[i+1])],c=positions[Int(indices[i+2])]
                let e1=b-a,e2=c-a,h=simd_cross(d,e2),det=simd_dot(e1,h)
                if abs(det)<0.000001 { continue }
                let inv=1/det,s=eye-a,u=simd_dot(s,h)*inv
                if u < 0 || u > 1 { continue }
                let q=simd_cross(s,e1),v=simd_dot(d,q)*inv
                if v < 0 || u+v > 1 { continue }
                let t=simd_dot(e2,q)*inv
                if t > 0.00001 && t < 0.99999 { return true }
            }
            return false
        }
    }
    struct TrackIndex: Sendable {
        private struct Cell: Hashable,Sendable { let x: Int;let y: Int }
        private struct Segment: Sendable { let a: SIMD2<Float>;let b: SIMD2<Float> }
        private let segments: [Segment]
        private let cells: [Cell:[Int]]
        let halfWidth: Float
        private static let cellSize: Float = 64
        init(points: [SIMD3<Float>],halfWidth: Float) {
            let width=max(0.1,halfWidth)
            self.halfWidth=width
            var list: [Segment]=[],grid: [Cell:[Int]]=[:]
            if points.count>1 {
                for i in 1..<points.count {
                    let a=SIMD2(points[i-1].x,points[i-1].z),b=SIMD2(points[i].x,points[i].z)
                    let n=list.count;list.append(Segment(a: a,b: b))
                    let lo=simd_min(a,b)-SIMD2(repeating: width),hi=simd_max(a,b)+SIMD2(repeating: width)
                    for x in Int(floor(lo.x/Self.cellSize))...Int(floor(hi.x/Self.cellSize)) {
                        for y in Int(floor(lo.y/Self.cellSize))...Int(floor(hi.y/Self.cellSize)) { grid[Cell(x: x,y: y),default: []].append(n) }
                    }
                }
            }
            segments=list;cells=grid
        }
        func overlaps(_ surface: Surface) -> Bool {
            var candidates=Set<Int>()
            for x in Int(floor(surface.minimum.x/Self.cellSize))...Int(floor(surface.maximum.x/Self.cellSize)) {
                for y in Int(floor(surface.minimum.z/Self.cellSize))...Int(floor(surface.maximum.z/Self.cellSize)) {
                    candidates.formUnion(cells[Cell(x: x,y: y)] ?? [])
                }
            }
            if candidates.isEmpty { return false }
            for i in stride(from: 0,to: surface.indices.count,by: 3) {
                let p=surface.indices[i...i+2].map { surface.positions[Int($0)] }.map { SIMD2($0.x,$0.z) }
                if abs(Self.cross(p[1]-p[0],p[2]-p[0]))<0.000001 { continue }
                for j in candidates {
                    let s=segments[j]
                    if Self.inside(s.a,p) || Self.inside(s.b,p) { return true }
                    for k in 0..<3 {
                        let a=p[k],b=p[(k+1)%3]
                        if Self.intersects(s.a,s.b,a,b) { return true }
                        let distance=min(min(Self.distance(s.a,a,b),Self.distance(s.b,a,b)),min(Self.distance(a,s.a,s.b),Self.distance(b,s.a,s.b)))
                        if distance<=halfWidth { return true }
                    }
                }
            }
            return false
        }
        private static func cross(_ a: SIMD2<Float>,_ b: SIMD2<Float>) -> Float { a.x*b.y-a.y*b.x }
        private static func inside(_ q: SIMD2<Float>,_ p: [SIMD2<Float>]) -> Bool {
            let a=cross(p[1]-p[0],q-p[0]),b=cross(p[2]-p[1],q-p[1]),c=cross(p[0]-p[2],q-p[2])
            return (a>=0 && b>=0 && c>=0) || (a<=0 && b<=0 && c<=0)
        }
        private static func intersects(_ a: SIMD2<Float>,_ b: SIMD2<Float>,_ c: SIMD2<Float>,_ d: SIMD2<Float>) -> Bool {
            let denominator=cross(b-a,d-c)
            guard abs(denominator)>0.000001 else { return false }
            let t=cross(c-a,d-c)/denominator,u=cross(c-a,b-a)/denominator
            return t>=0 && t<=1 && u>=0 && u<=1
        }
        private static func distance(_ p: SIMD2<Float>,_ a: SIMD2<Float>,_ b: SIMD2<Float>) -> Float {
            let v=b-a,t=max(0,min(1,simd_dot(p-a,v)/max(0.000001,simd_length_squared(v))))
            return simd_length(p-a-v*t)
        }
    }
}

// A single non-overlapping heightfield. Coarse and fine tiles contain exactly
// the same native DEM cells; refinement changes batching and paint, never heights.
nonisolated enum M3DTerrainSurface {
    static let coarseCells = 32
    static let detailCells = 8
    struct Key: Hashable,Sendable {
        let x: Int
        let y: Int
        let span: Int
        var parent: Key {
            Key(x: Int(floor(Double(x)/32))*32,y: Int(floor(Double(y)/32))*32,span: 32)
        }
    }
    struct Tile: Sendable {
        let key: Key
        let positions: [SIMD3<Float>]
        let uv: [SIMD2<Float>]
        let indices: [UInt32]
        let minimum: SIMD3<Float>
        let maximum: SIMD3<Float>
    }
    private struct VertexKey: Hashable {
        let x: UInt32
        let y: UInt32
    }
    static func bounds(_ key: Key,terrain: M3DEnvironment.Terrain) -> CGRect {
        CGRect(x: terrain.x0+Double(key.x)*terrain.step,y: terrain.north0+Double(key.y)*terrain.step,
            width: Double(key.span)*terrain.step,height: Double(key.span)*terrain.step)
    }
    static func keys(boundary: M3DEnvironment.Boundary,terrain: M3DEnvironment.Terrain) -> [Key] {
        let r=Double(boundary.radiusMeters),cx=Double(boundary.center[0]),cy=Double(boundary.center[1])
        let x0=Int(floor(((cx-r-terrain.x0)/terrain.step)/32))*32
        let x1=Int(floor(((cx+r-terrain.x0)/terrain.step)/32))*32
        let y0=Int(floor(((cy-r-terrain.north0)/terrain.step)/32))*32
        let y1=Int(floor(((cy+r-terrain.north0)/terrain.step)/32))*32
        var result: [Key]=[]
        for y in stride(from: y0,through: y1,by: coarseCells) {
            for x in stride(from: x0,through: x1,by: coarseCells) {
                let key=Key(x: x,y: y,span: coarseCells),b=bounds(key,terrain: terrain)
                let dx=max(max(b.minX-cx,0),cx-b.maxX),dy=max(max(b.minY-cy,0),cy-b.maxY)
                if dx*dx+dy*dy<=r*r { result.append(key) }
            }
        }
        return result
    }
    static func children(_ key: Key) -> [Key] {
        var result: [Key]=[]
        for y in stride(from: key.y,to: key.y+key.span,by: detailCells) {
            for x in stride(from: key.x,to: key.x+key.span,by: detailCells) { result.append(Key(x: x,y: y,span: detailCells)) }
        }
        return result
    }
    static func build(_ key: Key,boundary: M3DEnvironment.Boundary,terrain: M3DEnvironment.Terrain,relief: Bool) throws -> Tile? {
        let center=SIMD2<Double>(Double(boundary.center[0]),Double(boundary.center[1])),radius=Double(boundary.radiusMeters)
        let ring=(0..<256).map { i -> SIMD2<Double> in
            let angle=Double(i)*2*Double.pi/256
            return center+SIMD2(cos(angle),sin(angle))*radius
        }
        func cross(_ a: SIMD2<Double>,_ b: SIMD2<Double>) -> Double { a.x*b.y-a.y*b.x }
        func clip(_ triangle: [SIMD2<Double>]) -> [SIMD2<Double>] {
            if triangle.allSatisfy({ simd_length_squared($0-center)<=pow(radius*cos(Double.pi/256),2) }) { return triangle }
            var polygon=triangle
            for i in ring.indices {
                if polygon.isEmpty { break }
                let a=ring[i],edge=ring[(i+1)%ring.count]-a
                var output: [SIMD2<Double>]=[]
                var previous=polygon[polygon.count-1],dp=cross(edge,previous-a)
                for current in polygon {
                    let dc=cross(edge,current-a)
                    if (dp>=0) != (dc>=0) {
                        output.append(previous+(current-previous)*(dp/(dp-dc)))
                    }
                    if dc>=0 { output.append(current) }
                    previous=current;dp=dc
                }
                polygon=output
            }
            return polygon
        }
        var points: [SIMD3<Float>]=[],uv: [SIMD2<Float>]=[],indices: [UInt32]=[],lookup: [VertexKey:UInt32]=[:]
        var minimum=SIMD3<Float>(repeating: .greatestFiniteMagnitude),maximum = -SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        func vertex(_ p: SIMD2<Double>) -> UInt32 {
            let east=Float(p.x),north=Float(p.y),id=VertexKey(x: east.bitPattern,y: north.bitPattern)
            if let index=lookup[id] { return index }
            let position=SIMD3(east,relief ? terrain.height(east: east,north: north) : 0,-north)
            let index=UInt32(points.count);lookup[id]=index
            points.append(position);uv.append(CircuitTerrainPaint.uv(east: east,north: north,boundary: boundary))
            minimum=simd_min(minimum,position);maximum=simd_max(maximum,position)
            return index
        }
        for y in key.y..<(key.y+key.span) {
            try Task.checkCancellation()
            for x in key.x..<(key.x+key.span) {
                let west=terrain.x0+Double(x)*terrain.step,east=terrain.x0+Double(x+1)*terrain.step
                let south=terrain.north0+Double(y)*terrain.step,north=terrain.north0+Double(y+1)*terrain.step
                let dx=max(max(west-center.x,0),center.x-east),dy=max(max(south-center.y,0),center.y-north)
                if dx*dx+dy*dy>radius*radius { continue }
                let a=SIMD2(west,south),b=SIMD2(east,south),c=SIMD2(west,north),d=SIMD2(east,north)
                for triangle in [[a,b,c],[b,d,c]] {
                    let polygon=clip(triangle)
                    if polygon.count<3 { continue }
                    let start=vertex(polygon[0])
                    for i in 1..<(polygon.count-1) {
                        if abs(cross(polygon[i]-polygon[0],polygon[i+1]-polygon[0]))<0.00000001 { continue }
                        indices += [start,vertex(polygon[i]),vertex(polygon[i+1])]
                    }
                }
            }
        }
        guard !indices.isEmpty else { return nil }
        return Tile(key: key,positions: points,uv: uv,indices: indices,minimum: minimum,maximum: maximum)
    }
}
