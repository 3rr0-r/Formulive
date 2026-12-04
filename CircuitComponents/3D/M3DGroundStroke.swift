//
//  M3DGroundStroke.swift
//  Traits du tracé posés sur le sol : même largeur géographique partout.
//

import SwiftUI
import RealityKit
import UIKit
import QuartzCore
import simd

// Ground-space strokes: the same geographic width everywhere along a layer.
// Segment rectangles + round joins/caps match Canvas StrokeStyle(.round).
// Camera movement affects perspective, never the shape of the painted path.
@MainActor
final class M3DGroundStroke {
    private struct Vertex {
        var position: SIMD3<Float>
        var normal: SIMD3<Float> = SIMD3(0,1,0)
        var uv: SIMD2<Float> = SIMD2(0.5,0.5)
    }
    private struct Sample {
        let center: Int
        let direction: SIMD3<Float>
        let edge: Float
    }
    let entity: ModelEntity
    let layer: String
    private let mesh: LowLevelMesh
    private let centers: [SIMD3<Float>]
    private let outward: [SIMD3<Float>]
    private let samples: [Sample]
    private let prefixCounts: [Int]
    private let terrain: M3DEnvironment.Terrain
    private let relief: Bool
    private let lift: Float
    private let meshBounds: BoundingBox
    private var ordinaryMaterial: (any RealityKit.Material)?
    private var gridStudio = false
    private var strokeColor: UIColor = .white
    private var lastIndexCount = -1
    private var previousWidth: Float = -1
    private var previousFringe: Float = -1
    private var previousOffset: Float = -1
    private static var sharedCoverage: TextureResource?

    private init(entity: ModelEntity,layer: String,mesh: LowLevelMesh,centers: [SIMD3<Float>],
                 outward: [SIMD3<Float>],samples: [Sample],prefixCounts: [Int],
                 terrain: M3DEnvironment.Terrain,relief: Bool,lift: Float,bounds: BoundingBox) {
        self.entity=entity;self.layer=layer;self.mesh=mesh;self.centers=centers
        self.outward=outward;self.samples=samples;self.prefixCounts=prefixCounts
        self.terrain=terrain;self.relief=relief;self.lift=lift;self.meshBounds=bounds
    }
    static func make(points: [CGPoint],environment: M3DEnvironment,relief: Bool,
                     color: UIColor,layer: String,lift: Float,normals: [CGVector]? = nil) async throws -> M3DGroundStroke {
        // Keep the original polyline, including tight corners. Fixed-stride
        // decimation used to remove detail precisely where zoom exposes it.
        var centers: [SIMD3<Float>]=[],outward: [SIMD3<Float>]=[]
        for i in points.indices {
            let point=environment.world(points[i],relief: false)
            if let previous=centers.last, simd_length_squared(point-previous)<0.00000001 { continue }
            centers.append(point)
            if let normals, normals.count==points.count {
                let n=normals[i],m=environment.mapping.matrix
                let direction=SIMD3(Float(n.dx)*Float(m[0][0])+Float(n.dy)*Float(m[1][0]),0,
                    -(Float(n.dx)*Float(m[0][1])+Float(n.dy)*Float(m[1][1])))
                outward.append(simd_length_squared(direction)>0.000001 ? simd_normalize(direction) : .zero)
            }
        }
        guard centers.count>1 else { throw URLError(.cannotDecodeContentData) }
        let closed=layer == "track" || (centers.count>2 && simd_length(centers[0]-centers[centers.count-1])<0.05)
        if closed {
            if simd_length(centers[0]-centers[centers.count-1])<0.05 {
                centers[centers.count-1]=centers[0]
                if !outward.isEmpty { outward[outward.count-1]=outward[0] }
            } else {
                centers.append(centers[0]);if !outward.isEmpty { outward.append(outward[0]) }
            }
        }
        let tangents=(0..<(centers.count-1)).map { simd_normalize(centers[$0+1]-centers[$0]) }
        let sides=tangents.map { SIMD3(-$0.z,0,$0.x) }
        var vertices: [Vertex]=[],samples: [Sample]=[],indices: [UInt32]=[]
        func vertex(_ center: Int,_ direction: SIMD3<Float>,edge: Float=0,uv: Float=0.5) -> UInt32 {
            let index=UInt32(vertices.count)
            vertices.append(Vertex(position: centers[center],uv: SIMD2(uv,0.5)))
            samples.append(Sample(center: center,direction: direction,edge: edge))
            return index
        }
        func arc(at center: Int,from direction: SIMD3<Float>,to endDirection: SIMD3<Float>,angle: Float) {
            // <= 5 degree fan steps; round joins never produce miter spikes.
            let steps=max(1,Int(ceil(abs(angle)/(Float.pi/36))))
            let origin=vertex(center,.zero)
            var inner: [UInt32]=[],outer: [UInt32]=[]
            for step in 0...steps {
                let a=angle*Float(step)/Float(steps),c=cos(a),s=sin(a)
                let d=step == 0 ? direction : step == steps ? endDirection
                    : SIMD3(direction.x*c-direction.z*s,0,direction.x*s+direction.z*c)
                inner.append(vertex(center,d,edge: -0.5))
                outer.append(vertex(center,d,edge: 0.5,uv: 0))
            }
            for i in 0..<steps {
                indices += [origin,inner[i],inner[i+1],inner[i],outer[i],inner[i+1],inner[i+1],outer[i],outer[i+1]]
            }
        }
        if !closed { arc(at: 0,from: sides[0],to: -sides[0],angle: Float.pi) }
        var prefixCounts=[0]
        for i in tangents.indices {
            let start=UInt32(vertices.count),side=sides[i]
            for center in [i,i+1] {
                _=vertex(center,side,edge: 0.5,uv: 0)
                _=vertex(center,side,edge: -0.5)
                // Shared centre splits the end edge: join fans meet matching
                // triangle edges instead of a floating-point T-junction.
                _=vertex(center,.zero)
                _=vertex(center,-side,edge: -0.5)
                _=vertex(center,-side,edge: 0.5,uv: 1)
            }
            for band in 0..<4 {
                let a=start+UInt32(band),b=a+5
                indices += [a,b,a+1,a+1,b,b+1]
            }
            let next=(i+1)%tangents.count
            if i+1<tangents.count || closed {
                let a=tangents[i],b=tangents[next]
                let turn=atan2(a.x*b.z-a.z*b.x,simd_dot(a,b))
                if abs(turn)>0.0000001 {
                    let outside: Float=turn>0 ? -1 : 1
                    arc(at: i+1,from: side*outside,to: sides[next]*outside,angle: turn)
                }
            }
            prefixCounts.append(indices.count)
            if i % 512 == 0 { try Task.checkCancellation();await Task.yield() }
        }
        if !closed { arc(at: centers.count-1,from: -sides[sides.count-1],to: sides[sides.count-1],angle: Float.pi) }
        prefixCounts[prefixCounts.count-1]=indices.count
        var descriptor=LowLevelMesh.Descriptor()
        descriptor.vertexCapacity=vertices.count;descriptor.indexCapacity=indices.count;descriptor.indexType = .uint32
        descriptor.vertexAttributes=[
            .init(semantic: .position,format: .float3,offset: MemoryLayout<Vertex>.offset(of: \.position)!),
            .init(semantic: .normal,format: .float3,offset: MemoryLayout<Vertex>.offset(of: \.normal)!),
            .init(semantic: .uv0,format: .float2,offset: MemoryLayout<Vertex>.offset(of: \.uv)!) ]
        descriptor.vertexLayouts=[.init(bufferIndex: 0,bufferStride: MemoryLayout<Vertex>.stride)]
        let mesh=try LowLevelMesh(descriptor: descriptor)
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let target=raw.bindMemory(to: Vertex.self)
            for i in vertices.indices { target[i]=vertices[i] }
        }
        mesh.withUnsafeMutableIndices { raw in
            let target=raw.bindMemory(to: UInt32.self)
            for i in indices.indices { target[i]=indices[i] }
        }
        var minimum=centers[0],maximum=centers[0]
        for center in centers { minimum=simd_min(minimum,center);maximum=simd_max(maximum,center) }
        // Cover the whole terrain altitude range, not an arbitrary 550 m box.
        minimum.y=min(0,Float(environment.terrain.values.min() ?? 0))+lift
        maximum.y=max(0,Float(environment.terrain.values.max() ?? 0))+lift
        minimum-=SIMD3(repeating: 1000);maximum+=SIMD3(repeating: 1000)
        let bounds=BoundingBox(min: minimum,max: maximum)
        mesh.parts.replaceAll([LowLevelMesh.Part(indexCount: indices.count,topology: .triangle,bounds: bounds)])
        let resource=try await MeshResource(from: mesh)
        var material=UnlitMaterial(color: color,applyPostProcessToneMap: false)
        material.faceCulling = .none
        // Preserve annotation composition: pit < track < sectors < buildings < badges.
        // Terrain depth cannot cut holes through the painted path.
        material.readsDepth=false;material.writesDepth=false
        if sharedCoverage == nil {
            sharedCoverage=try TextureResource.generate(from: coverageTexture(),withName: "circuit-stroke-coverage",
                options: .init(semantic: .color))
        }
        if let texture=sharedCoverage {
            material.color = .init(tint: color,texture: .init(texture))
            material.blending = .transparent(opacity: .init(floatLiteral: 1))
        }
        let entity=ModelEntity(mesh: resource,materials: [material])
        let result = M3DGroundStroke(entity: entity,layer: layer,mesh: mesh,centers: centers,
            outward: outward,samples: samples,prefixCounts: prefixCounts,terrain: environment.terrain,
            relief: relief,lift: lift,bounds: bounds)
        result.strokeColor = color
        return result
    }
    func setGridStudio(_ enabled: Bool) {
        guard enabled != gridStudio, var model = entity.model else { return }
        gridStudio = enabled
        if enabled {
            ordinaryMaterial = model.materials.first
            // Keep local spots on the car volumes. The cartographic ground
            // has a neutral finish instead of sharp circular spotlight pools.
            var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, alpha: CGFloat = 1
            strokeColor.getRed(&r,green: &g,blue: &b,alpha: &alpha)
            let tint = UIColor(red: r*0.55,green: g*0.55,blue: b*0.55,alpha: alpha)
            var material = UnlitMaterial(color: tint,applyPostProcessToneMap: false)
            if let coverage = Self.sharedCoverage { material.color = .init(tint: tint,texture: .init(coverage)) }
            material.faceCulling = .none
            material.blending = .transparent(opacity: .init(floatLiteral: 1))
            material.readsDepth = false; material.writesDepth = false
            model.materials = [material]
        } else if let ordinaryMaterial { model.materials = [ordinaryMaterial] }
        entity.model = model
    }
    func setProgress(_ progress: Double) {
        let p=max(0,min(1,progress)),segments=prefixCounts.count-1
        let count=prefixCounts[min(segments,Int(ceil(Double(segments)*p)))]
        guard count != lastIndexCount else { return }
        lastIndexCount=count
        if count==0 { mesh.parts.replaceAll([]) }
        else { mesh.parts.replaceAll([LowLevelMesh.Part(indexCount: count,topology: .triangle,bounds: meshBounds)]) }
    }
    func update(widthMeters: Float,fringeMeters: Float,offsetMeters: Float) {
        let width=max(0.0001,widthMeters)
        let fringe=min(width*0.25,max(0.00001,fringeMeters))
        // The body is camera-independent. Only adjust the thin coverage fringe
        // when its scale changes visibly, avoiding vertex/DEM work during orbit.
        if abs(width-previousWidth)<max(0.00001,width*0.00001),
           abs(offsetMeters-previousOffset)<max(0.00001,abs(offsetMeters)*0.00001),
           abs(fringe-previousFringe)<max(0.00001,fringe*0.05) { return }
        previousWidth=width;previousFringe=fringe;previousOffset=offsetMeters
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { raw in
            let target=raw.bindMemory(to: Vertex.self)
            for i in samples.indices {
                let sample=samples[i]
                var point=centers[sample.center]
                if !outward.isEmpty { point+=outward[sample.center]*offsetMeters }
                point+=sample.direction*max(0,width/2+sample.edge*fringe)
                point.y=(relief ? terrain.height(east: point.x,north: -point.z) : 0)+lift
                target[i].position=point
            }
        }
    }
    private static func coverageTexture() throws -> CGImage {
        guard let space=CGColorSpace(name: CGColorSpace.sRGB),
              let context=CGContext(data: nil,width: 64,height: 1,bitsPerComponent: 8,bytesPerRow: 256,
                space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw URLError(.cannotDecodeContentData)
        }
        for x in 0..<64 {
            let alpha: CGFloat = (x == 31 || x == 32) ? 1 : 1-abs(CGFloat(x)/63*2-1)
            context.setFillColor(red: 1,green: 1,blue: 1,alpha: alpha)
            context.fill(CGRect(x: x,y: 0,width: 1,height: 1))
        }
        guard let image=context.makeImage() else { throw URLError(.cannotDecodeContentData) }
        return image
    }
}
