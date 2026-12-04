//
//  M3DBuildingBatch.swift
//  Lots de bâtiments : un maillage GPU par lot spatial.
//

import SwiftUI
import RealityKit
import UIKit
import QuartzCore
import simd

// One GPU mesh per spatial batch. Individual buildings retain their index ranges
// and exact ray tests. Only a fading building changes material bucket; other
// buildings in the same batch keep all of their triangles and opacity.
@MainActor
final class M3DPreparedBuildingBatch {
    static let opacitySteps=40
    private struct Vertex {
        var position: SIMD3<Float>
        var normal: SIMD3<Float>
        var tint: SIMD2<Float>    // case de la palette de teintes
        var uv: SIMD2<Float>      // mètres le long et en hauteur du mur
        var wall: SIMD4<Float>    // largeur et hauteur du mur / 1024, zéro sur les toits
    }
    let entity: ModelEntity
    let onTrack: Bool
    let positions: [SIMD3<Float>]
    private let mesh: LowLevelMesh
    private let indices: [UInt32]
    private let ranges: [Range<Int>]
    private let bounds: BoundingBox
    private var buckets: [Int]
    private var dirty=true
    private init(entity: ModelEntity,onTrack: Bool,mesh: LowLevelMesh,positions: [SIMD3<Float>],
                 indices: [UInt32],ranges: [Range<Int>],bounds: BoundingBox,opacity: Float) {
        self.entity=entity;self.onTrack=onTrack;self.mesh=mesh;self.positions=positions;self.indices=indices
        self.ranges=ranges;self.bounds=bounds
        self.buckets=Array(repeating: Int((opacity*Float(Self.opacitySteps)).rounded()),count: ranges.count)
    }
    private struct MaterialSetKey: Hashable { let color: UIColor; let solar: Bool; let occluding: Bool; let colours: [String] }
    private static var materialSets: [MaterialSetKey: [any RealityKit.Material]] = [:]
    // Chaque lot et son jumeau demandent le même jeu : le recréer 200 fois bloquait le thread principal ~10 s.
    /// Surface éclairée avec fenêtres (M3DWindows.metal) ; nil si le shader manque, le bâtiment reste alors sans fenêtres.
    private static let windowShader: CustomMaterial.SurfaceShader? = MTLCreateSystemDefaultDevice()?
        .makeDefaultLibrary().map { CustomMaterial.SurfaceShader(named: "m3dBuildingSurface", in: $0) }
    /// Teintes voisines de la couleur des bâtiments : deux volumes accolés ne se confondent plus sous un même angle.
    nonisolated static let tints: [SIMD3<Float>] = [
        [0.80,0.80,0.82], [0.90,0.89,0.87], [1.00,1.00,1.00], [1.09,1.06,1.02], [1.17,1.17,1.18], [1.03,1.08,1.16]]
    /// Teinte d'un bâtiment, tirée de sa position : stable d'un chargement à l'autre.
    nonisolated static func tintIndex(east: Float,north: Float) -> Int {
        var h=UInt64(bitPattern: Int64((east/3).rounded()))&*0x9E37_79B9_7F4A_7C15
        h^=UInt64(bitPattern: Int64((north/3).rounded()))&*0xC2B2_AE3D_27D4_EB4F
        h^=h>>29; h=h&*0xBF58_476D_1CE4_E5B9; h^=h>>32
        return Int(h % UInt64(tints.count))
    }
    private static let roofTint: SIMD3<Float> = [1.15,1.15,1.15]
    /// Cases de la palette : teintes, toit, puis les couleurs fixes des monuments (sRGB hexadécimal).
    nonisolated static func paletteWidth(_ colours: [String]) -> Int { tints.count+1+colours.count }
    /// Une case par teinte, lue par tous les types de matériaux : aucun dessin supplémentaire.
    private static func palette(color: UIColor,colours: [String]) -> TextureResource? {
        var r: CGFloat=0,g: CGFloat=0,b: CGFloat=0,a: CGFloat=1
        color.getRed(&r,green: &g,blue: &b,alpha: &a)
        guard let space=CGColorSpace(name: CGColorSpace.sRGB),
              let context=CGContext(data: nil,width: paletteWidth(colours),height: 1,bitsPerComponent: 8,bytesPerRow: paletteWidth(colours)*4,
                space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let shades=(tints+[roofTint]).map { [min(1,r*CGFloat($0.x)),min(1,g*CGFloat($0.y)),min(1,b*CGFloat($0.z)),1] }
        let fixed=colours.map { hex -> [CGFloat] in
            let value=UInt32(hex,radix: 16) ?? 0
            return [CGFloat(value>>16&255)/255,CGFloat(value>>8&255)/255,CGFloat(value&255)/255,1]
        }
        for (i,components) in (shades+fixed).enumerated() {
            context.setFillColor(CGColor(colorSpace: space,components: components)!)
            context.fill(CGRect(x: i,y: 0,width: 1,height: 1))
        }
        guard let image=context.makeImage() else { return nil }
        return try? TextureResource.generate(from: image,withName: "building-tints-\(UUID().uuidString)",
            options: .init(semantic: .color,mipmapsMode: .none))
    }
    private static func tinted(_ base: any RealityKit.Material,_ texture: TextureResource) -> any RealityKit.Material {
        let sample=MaterialParameters.Texture(texture)
        if var material=base as? CustomMaterial { material.baseColor = .init(tint: .white,texture: .init(texture));return material }
        if var material=base as? UnlitMaterial { material.color = .init(tint: .white,texture: sample);return material }
        if var material=base as? PhysicallyBasedMaterial { material.baseColor = .init(tint: .white,texture: sample);return material }
        return base
    }
    private static func lit(color: UIColor,opacity: Float) -> (any RealityKit.Material)? {
        guard let shader=windowShader,
              var material=try? CustomMaterial(surfaceShader: shader,lightingModel: .lit) else { return nil }
        material.baseColor.tint=color
        if opacity<1 { material.blending = .transparent(opacity: .init(floatLiteral: opacity)) }
        return material
    }
    /// `occluding` : le bâtiment opaque passe aussi après le ruban de piste et écrit la profondeur, il le cache donc.
    /// `glow` : intensité des fenêtres allumées (matériaux éclairés seulement).
    static func materials(color: UIColor, solar: Bool = false, occluding: Bool = false,
                          glow: Float = 0, colours: [String] = []) -> [any RealityKit.Material] {
        let key=MaterialSetKey(color: color,solar: solar,occluding: occluding,colours: colours)
        var set: [any RealityKit.Material]
        if let saved=materialSets[key] { set=saved }
        else {
            let texture=palette(color: color,colours: colours)
            set=(0...opacitySteps).map { step in
                let opacity=Float(step)/Float(opacitySteps)
                var material=(solar ? lit(color: color,opacity: opacity) : nil)
                    ?? M3DSolarMaterials.surface(color: color, opacity: opacity, solar: solar)
                if let texture { material=tinted(material,texture) }
                return occluding && step==opacitySteps ? covering(material) : material
            }
            materialSets[key]=set
        }
        guard solar else { return set }
        // L'intensité est toujours écrite, zéro compris : le jour, aucun matériau ne doit garder celle de la nuit.
        return set.map { material in
            guard var lit=material as? CustomMaterial else { return material }
            lit.custom.value=SIMD4(glow,0,0,0)
            return lit
        }
    }
    private static func covering(_ base: any RealityKit.Material) -> any RealityKit.Material {
        if var material=base as? CustomMaterial {
            material.blending = .transparent(opacity: .init(floatLiteral: 1))
            material.readsDepth=true;material.writesDepth=true
            return material
        }
        if var material=base as? UnlitMaterial {
            material.blending = .transparent(opacity: .init(floatLiteral: 1))
            material.readsDepth=true;material.writesDepth=true
            return material
        }
        if var material=base as? PhysicallyBasedMaterial {
            material.blending = .transparent(opacity: .init(floatLiteral: 1))
            material.readsDepth=true;material.writesDepth=true
            return material
        }
        return base
    }
    /// Un mur est un quadrilatère à quatre sommets : bas a, bas b, haut b, haut a. Renvoie, par sommet,
    /// sa position sur ce mur puis la taille du mur (zéro ailleurs), pour placer les fenêtres avec une marge.
    nonisolated static func wallCoordinates(positions p: [Float],normals n: [Float]) -> [SIMD4<Float>] {
        let count=p.count/3
        var result=[SIMD4<Float>](repeating: .zero,count: count)
        func above(_ a: Int,_ b: Int) -> Bool { abs(p[3*a]-p[3*b])<0.05 && abs(p[3*a+2]-p[3*b+2])<0.05 }
        var i=0
        while i+3<count {
            guard abs(n[3*i+1])<0.2, abs(n[3*(i+3)+1])<0.2, above(i,i+3), above(i+1,i+2) else { i+=1;continue }
            let width=hypot(p[3*(i+1)]-p[3*i],p[3*(i+1)+2]-p[3*i+2])
            let height=abs(p[3*(i+3)+1]-p[3*i+1])
            guard width>0.1, height>0.1 else { i+=1;continue }
            result[i]=SIMD4(0,0,width,height);result[i+1]=SIMD4(width,0,width,height)
            result[i+2]=SIMD4(width,height,width,height);result[i+3]=SIMD4(0,height,width,height)
            i+=4
        }
        return result
    }
    static func make(_ batch: M3DEnvironment.PreparedBatch,environment: M3DEnvironment,
                     relief: Bool,materials: [any RealityKit.Material],seeThrough: Bool) async throws -> M3DPreparedBuildingBatch {
        let worker=Task.detached(priority: .utility) {
            (stride(from: 0,to: batch.positions.count,by: 3).map { i -> SIMD3<Float> in
                var p=SIMD3<Float>(batch.positions[i],batch.positions[i+1],batch.positions[i+2])
                if !relief { p.y-=batch.landmark?.base ?? environment.terrain.height(east: p.x,north: -p.z) }
                return p
            }, batch.landmark?.walls ?? wallCoordinates(positions: batch.positions,normals: batch.normals))
        }
        let (positions,walls)=await worker.value
        try Task.checkCancellation()
        let width=Float(paletteWidth(environment.landmarkColours ?? []))
        var tintU=[Float](repeating: 0.5/width,count: positions.count)
        if let landmark=batch.landmark {
            tintU=landmark.paint.map { (Float($0)+0.5)/width }
        } else {
            for part in batch.parts {
                let index=tintIndex(east: (part.minimum[0]+part.maximum[0])/2,north: (part.minimum[2]+part.maximum[2])/2)
                for k in part.offset..<(part.offset+part.count) { tintU[Int(batch.indices[k])]=(Float(index)+0.5)/width }
            }
        }
        var descriptor=LowLevelMesh.Descriptor()
        descriptor.vertexCapacity=positions.count;descriptor.indexCapacity=batch.indices.count;descriptor.indexType = .uint32
        descriptor.vertexAttributes=[
            .init(semantic: .position,format: .float3,offset: MemoryLayout<Vertex>.offset(of: \.position)!),
            .init(semantic: .normal,format: .float3,offset: MemoryLayout<Vertex>.offset(of: \.normal)!),
            .init(semantic: .uv0,format: .float2,offset: MemoryLayout<Vertex>.offset(of: \.tint)!),
            .init(semantic: .uv1,format: .float2,offset: MemoryLayout<Vertex>.offset(of: \.uv)!),
            .init(semantic: .color,format: .float4,offset: MemoryLayout<Vertex>.offset(of: \.wall)!) ]
        descriptor.vertexLayouts=[.init(bufferIndex: 0,bufferStride: MemoryLayout<Vertex>.stride)]
        let mesh=try LowLevelMesh(descriptor: descriptor)
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { bytes in
            let vertices=bytes.bindMemory(to: Vertex.self)
            for i in positions.indices {
                let k=i*3
                vertices[i]=Vertex(position: positions[i],normal: SIMD3(batch.normals[k],batch.normals[k+1],batch.normals[k+2]),
                    tint: SIMD2(tintU[i],0.5),uv: SIMD2(walls[i].x,walls[i].y),
                    wall: SIMD4(walls[i].z/1024,walls[i].w/1024,Float(batch.landmark?.kinds[i] ?? 0),1))
            }
        }
        let lo=positions.reduce(positions[0]) { simd_min($0,$1) },hi=positions.reduce(positions[0]) { simd_max($0,$1) }
        let bounds=BoundingBox(min: lo,max: hi)
        mesh.withUnsafeMutableIndices { raw in
            let target=raw.bindMemory(to: UInt32.self)
            for i in batch.indices.indices { target[i]=batch.indices[i] }
        }
        let initialOpacity: Float=seeThrough ? Circuit3DBuildingStyle.trackOpacity : 1
        let initialMaterial=Int((initialOpacity*Float(opacitySteps)).rounded())
        mesh.parts.replaceAll([LowLevelMesh.Part(indexCount: batch.indices.count,topology: .triangle,
            materialIndex: initialMaterial,bounds: bounds)])
        let resource=try await MeshResource(from: mesh)
        let entity=ModelEntity(mesh: resource,materials: materials);entity.name=batch.name
        let result=M3DPreparedBuildingBatch(entity: entity,onTrack: batch.onTrack,mesh: mesh,positions: positions,indices: batch.indices,
            ranges: batch.parts.map { $0.offset..<($0.offset+$0.count) },bounds: bounds,opacity: initialOpacity)
        result.commit();return result
    }
    func setOpacity(_ opacity: Float,part: Int) {
        let value=min(Self.opacitySteps,max(0,Int((opacity*Float(Self.opacitySteps)).rounded())))
        if buckets[part] != value { buckets[part]=value;dirty=true }
    }
    func commit() {
        guard dirty else { return };dirty=false
        var output: [UInt32]=[];output.reserveCapacity(indices.count)
        var parts: [LowLevelMesh.Part]=[]
        var groups: [Int:[Int]]=[:]
        for i in ranges.indices where buckets[i]>0 { groups[buckets[i],default: []].append(i) }
        for bucket in groups.keys.sorted(by: >) {
            let start=output.count
            for i in groups[bucket] ?? [] { output.append(contentsOf: indices[ranges[i]]) }
            parts.append(LowLevelMesh.Part(indexOffset: start*MemoryLayout<UInt32>.stride,
                indexCount: output.count-start,topology: .triangle,materialIndex: bucket,bounds: bounds))
        }
        mesh.withUnsafeMutableIndices { bytes in
            let target=bytes.bindMemory(to: UInt32.self)
            for i in output.indices { target[i]=output[i] }
        }
        mesh.parts.replaceAll(parts)
    }
}
