//
//  M3DDriverBadge.swift
//  Pastilles des pilotes : maillages et matériaux partagés.
//

import SwiftUI
import RealityKit
import UIKit
import QuartzCore
import simd

// All drivers share these four meshes and the two glass materials. No texture
// snapshot, topology rebuild or per-frame material allocation is needed.
@MainActor
struct M3DDriverAssets {
    let ring: MeshResource
    let core: MeshResource
    let rim: MeshResource
    let halo: MeshResource
    let firstGlass: PhysicallyBasedMaterial
    let secondGlass: PhysicallyBasedMaterial
    static func make() async throws -> Self {
        let ring=try await torus(major: 0.79,tube: 0.21,height: 0.30,vertical: 1.30)
        let rim=try await torus(major: 0.91,tube: 0.012,height: 0.524,vertical: 1)
        let halo=try await torus(major: 1.17,tube: 0.025,height: 0.17,vertical: 1)
        let core=MeshResource.generateSphere(radius: 0.58)
        return Self(ring: ring,core: core,rim: rim,halo: halo,
            firstGlass: glass(first: true),secondGlass: glass(first: false))
    }
    private static func glass(first: Bool) -> PhysicallyBasedMaterial {
        var material=PhysicallyBasedMaterial()
        material.baseColor = .init(tint: UIColor(white: first ? 0.90 : 0.35,alpha: 1))
        material.metallic=0.0;material.roughness=0.09;material.specular=0.85
        material.clearcoat=1.0;material.clearcoatRoughness=0.05
        material.blending = .transparent(opacity: .init(floatLiteral: first ? 0.46 : 0.55))
        // Map badges stay readable like the previous UIKit annotations. Their
        // true 3D shape, perspective, lighting and ground-normal transform remain.
        material.readsDepth=false;material.writesDepth=false
        return material
    }
    private static func torus(major: Float,tube: Float,height: Float,vertical: Float) async throws -> MeshResource {
        let longitude=48,latitude=12
        var positions: [SIMD3<Float>]=[],normals: [SIMD3<Float>]=[],indices: [UInt32]=[]
        for i in 0...longitude {
            let u=Float(i)*2*Float.pi/Float(longitude)
            for j in 0...latitude {
                let v=Float(j)*2*Float.pi/Float(latitude)
                let radial=major+tube*cos(v)
                positions.append(SIMD3(cos(u)*radial,height+tube*vertical*sin(v),sin(u)*radial))
                normals.append(simd_normalize(SIMD3(cos(u)*cos(v),sin(v)/vertical,sin(u)*cos(v))))
            }
        }
        for i in 0..<longitude {
            for j in 0..<latitude {
                let a=UInt32(i*(latitude+1)+j),b=a+UInt32(latitude+1)
                indices += [a,a+1,b,a+1,b+1,b]
            }
        }
        var descriptor=MeshDescriptor(name: "driver-ring-\(UUID().uuidString)")
        descriptor.positions=MeshBuffers.Positions(positions);descriptor.normals=MeshBuffers.Normals(normals)
        descriptor.primitives = .triangles(indices)
        return try await MeshResource(from: [descriptor])
    }
}

@MainActor
final class M3DDriverBadge {
    let entity=Entity()
    private let ring: ModelEntity
    private let core: ModelEntity
    private let rim: ModelEntity
    private let halo: ModelEntity
    private let assets: M3DDriverAssets
    private let sortGroup: ModelSortGroup
    private var previousHex: String?
    private var previousFirst: Bool?
    private var previousOrder: Int32?
    private var previousSelected: Bool?
    private var previousOpacity: Float = -1
    private static var teamMaterials: [String:PhysicallyBasedMaterial]=[:]
    init(assets: M3DDriverAssets,sortGroup: ModelSortGroup) {
        self.assets=assets;self.sortGroup=sortGroup
        ring=ModelEntity(mesh: assets.ring,materials: [assets.firstGlass])
        core=ModelEntity(mesh: assets.core,materials: [Self.teamMaterial(color: .white)])
        // A raised dome and a full-height glass tube, rather than a thin disk.
        // Its bottom stays above the local ground plane before the lift.
        core.scale=SIMD3(1,0.68,1);core.position.y=0.40
        var rimMaterial=UnlitMaterial(color: UIColor.white,applyPostProcessToneMap: false)
        rimMaterial.blending = .transparent(opacity: .init(floatLiteral: 0.28))
        rimMaterial.readsDepth=false;rimMaterial.writesDepth=false
        rim=ModelEntity(mesh: assets.rim,materials: [rimMaterial])
        var haloMaterial=UnlitMaterial(color: UIColor.white,applyPostProcessToneMap: false)
        haloMaterial.readsDepth=false;haloMaterial.writesDepth=false
        halo=ModelEntity(mesh: assets.halo,materials: [haloMaterial]);halo.isEnabled=false
        for annotation in [core, ring, rim, halo] {
            annotation.components.set(DynamicLightShadowComponent(castsShadow: false))
        }
        entity.addChild(core);entity.addChild(ring);entity.addChild(rim);entity.addChild(halo)
    }
    private static func teamMaterial(color: UIColor) -> PhysicallyBasedMaterial {
        var material=PhysicallyBasedMaterial()
        material.baseColor = .init(tint: color)
        material.metallic=0.0;material.roughness=0.24;material.specular=0.70
        material.clearcoat=1.0;material.clearcoatRoughness=0.12
        // Lighting now shades the curved centre; keep the annotation ordering
        // so the map/terrain cannot cut holes in the driver marker.
        material.readsDepth=false;material.writesDepth=false
        return material
    }
    func update(marker: CircuitCarAppearanceStore.Marker,selected: Bool,position: SIMD3<Float>,
                normal: SIMD3<Float>,radius: Float,exitOpacity: Float) {
        if previousHex != marker.hex {
            let material: PhysicallyBasedMaterial
            if let cached=Self.teamMaterials[marker.hex] { material=cached }
            else {
                let color=Self.teamMaterial(color: UIColor(hex: marker.hex))
                if Self.teamMaterials.count>=128 { Self.teamMaterials.removeAll(keepingCapacity: true) }
                Self.teamMaterials[marker.hex]=color;material=color
            }
            if var model=core.model { model.materials=[material];core.model=model }
            previousHex=marker.hex
        }
        if previousFirst != marker.firstInTeam {
            if var model=ring.model { model.materials=[marker.firstInTeam ? assets.firstGlass : assets.secondGlass];ring.model=model }
            previousFirst=marker.firstInTeam
        }
        let rank=marker.position == Int.max ? 100 : min(100,max(1,marker.position))
        let order=Int32(200+(100-rank)*4)
        if previousOrder != order {
            for (offset,model) in [core,ring,rim,halo].enumerated() {
                model.components.set(ModelSortGroupComponent(group: sortGroup,order: order+Int32(offset)))
            }
            previousOrder=order
        }
        if previousSelected != selected { halo.isEnabled=selected;previousSelected=selected }
        let t=Float(min(1,max(0,marker.reveal))),p=t*t*(3-2*t)
        let growth=0.68+0.32*p*p*(3-2*p)
        entity.position=position;entity.orientation=simd_quatf(from: SIMD3(0,1,0),to: normal)
        entity.scale=SIMD3(repeating: radius*growth)
        let alpha=p*Float(marker.dataOpacity)*exitOpacity
        let visible=alpha>0.001
        if entity.isEnabled != visible { entity.isEnabled=visible }
        if abs(alpha-previousOpacity)>0.001 || ((alpha == 0 || alpha == 1) && alpha != previousOpacity) {
            entity.components.set(OpacityComponent(opacity: alpha));previousOpacity=alpha
        }
    }
}
