import Foundation
import CoreGraphics
import RealityKit
import UIKit
import simd

// Prototype switches: rebuild the app to compare FPS with and without lights.
nonisolated enum M3DStreetLightStyle {
    static let enabled = true
    static let spacingMeters: Float = 10
    static let heightMeters: Float = 7
    static let poolRadiusMeters: Float = 7.5 // along the road
    static let poolHalfWidthMeters: Float = 3.2
    static let roadsideOffsetMeters: Float = 3.5 // synthetic curb estimate
    static let bulbDiameterMeters: Float = 0.32
    static let chunkMeters: Float = 900
}

nonisolated enum M3DStreetLightGeometry {
    struct Road: @unchecked Sendable { let path: CGPath }
    struct Mesh: Sendable {
        var positions: [SIMD3<Float>] = []
        var uv: [SIMD2<Float>] = []
        var indices: [UInt32] = []
    }
    struct Batch: Sendable {
        var pools = Mesh()
        var bulbs = Mesh()
        var count = 0
    }
    struct Result: Sendable {
        let batches: [Batch]
        let count: Int
    }

    // Flatten in metres so the spacing does not depend on FIA drawing units.
    static func paths(_ path: CGPath, mapping: M3DEnvironment.Mapping) -> [[SIMD2<Float>]] {
        var lines: [[SIMD2<Float>]] = [], line: [SIMD2<Float>] = []
        func world(_ p: CGPoint) -> SIMD2<Float> {
            let x = Double(p.x), y = Double(p.y), m = mapping.matrix, t = mapping.translation
            return SIMD2(Float(x*m[0][0]+y*m[1][0]+t[0]), Float(x*m[0][1]+y*m[1][1]+t[1]))
        }
        func flush() { if line.count > 1 { lines.append(line) }; line = [] }
        func curve(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>, _ depth: Int) {
            let axis = d-a, length = max(0.0001, simd_length(axis))
            let e1 = abs(axis.x*(b.y-a.y)-axis.y*(b.x-a.x))/length
            let e2 = abs(axis.x*(c.y-a.y)-axis.y*(c.x-a.x))/length
            let excess=simd_length(b-a)+simd_length(c-b)+simd_length(d-c)-simd_length(d-a)
            if depth >= 12 || (max(e1,e2) < 0.25 && excess < 0.25) { line.append(d); return }
            let ab=(a+b)/2, bc=(b+c)/2, cd=(c+d)/2
            let abc=(ab+bc)/2, bcd=(bc+cd)/2, mid=(abc+bcd)/2
            curve(a,ab,abc,mid,depth+1); curve(mid,bcd,cd,d,depth+1)
        }
        path.applyWithBlock { pointer in
            let element = pointer.pointee
            switch element.type {
            case .moveToPoint: flush(); line = [world(element.points[0])]
            case .addLineToPoint: line.append(world(element.points[0]))
            case .addCurveToPoint:
                guard let start = line.last else { return }
                curve(start,world(element.points[0]),world(element.points[1]),world(element.points[2]),0)
            case .addQuadCurveToPoint:
                guard let start = line.last else { return }
                let control=world(element.points[0]), end=world(element.points[1])
                curve(start,start+(control-start)*(2.0/3.0),end+(control-end)*(2.0/3.0),end,0)
            case .closeSubpath: if let first=line.first { line.append(first) }; flush()
            @unknown default: break
            }
        }
        flush(); return lines
    }

    static func build(roads: [Road], environment: M3DEnvironment, relief: Bool) throws -> Result {
        var batches: [SIMD2<Int>:Batch] = [:], seen: Set<SIMD2<Int>> = []
        let boundary=environment.mapBoundary, center=SIMD2(boundary.center[0],boundary.center[1])
        let radiusSquared=boundary.radiusMeters*boundary.radiusMeters
        func height(_ p: SIMD2<Float>, lift: Float) -> Float {
            (relief ? environment.terrain.height(east: p.x,north: p.y) : 0)+lift
        }
        func add(_ point: SIMD2<Float>, along: SIMD2<Float>) {
            guard simd_length_squared(point-center) <= radiusSquared else { return }
            // Merge duplicate road representations and intersections within 2 m.
            let stamp=SIMD2(Int((point.x/2).rounded()),Int((point.y/2).rounded()))
            guard seen.insert(stamp).inserted else { return }
            let key=SIMD2(Int(floor(point.x/M3DStreetLightStyle.chunkMeters)),Int(floor(point.y/M3DStreetLightStyle.chunkMeters)))
            var batch=batches.removeValue(forKey: key) ?? Batch()
            let start=UInt32(batch.pools.positions.count)
            let across=SIMD2(-along.y,along.x)
            let radius=M3DStreetLightStyle.poolRadiusMeters
            let halfWidth=M3DStreetLightStyle.poolHalfWidthMeters
            batch.pools.positions.append(SIMD3(point.x,height(point,lift: 0.18),-point.y))
            batch.pools.uv.append(SIMD2(0.5,0.5))
            for k in 0..<8 {
                let angle=Float(k)*Float.pi/4
                let offset=along*(cos(angle)*radius)+across*(sin(angle)*halfWidth)
                let p=point+offset
                batch.pools.positions.append(SIMD3(p.x,height(p,lift: 0.18),-p.y))
                batch.pools.uv.append(SIMD2(0.5+cos(angle)/2,0.5+sin(angle)/2))
                batch.pools.indices += [start,start+1+UInt32(k),start+1+UInt32((k+1)%8)]
            }
            let bulbStart=UInt32(batch.bulbs.positions.count)
            // Small warm-white emitter on the roadside, separate from its
            // broad, faint pool on the carriageway. No orange 1.4m "beads".
            let lamp=point+across*M3DStreetLightStyle.roadsideOffsetMeters
            let diameter=M3DStreetLightStyle.bulbDiameterMeters, half=diameter/2
            for uv in [SIMD2<Float>(0,0),SIMD2(1,0),SIMD2(1,1),SIMD2(0,1)] {
                let offset=uv*diameter-SIMD2<Float>(repeating: half)
                batch.bulbs.positions.append(SIMD3(lamp.x+offset.x,height(lamp,lift: M3DStreetLightStyle.heightMeters),-lamp.y-offset.y))
                batch.bulbs.uv.append(uv)
            }
            batch.bulbs.indices += [bulbStart,bulbStart+1,bulbStart+2,bulbStart,bulbStart+2,bulbStart+3]
            batch.count += 1; batches[key]=batch
        }
        for road in roads {
            try Task.checkCancellation()
            for line in paths(road.path,mapping: environment.mapping) {
                var remaining: Float = M3DStreetLightStyle.spacingMeters/2
                for index in 1..<line.count {
                    if index % 256 == 0 { try Task.checkCancellation() }
                    let a=line[index-1], delta=line[index]-a, length=simd_length(delta)
                    guard length.isFinite, length>0.001 else { continue }
                    var distance=remaining
                    while distance <= length {
                        add(a+delta*(distance/length),along: delta/length); distance += M3DStreetLightStyle.spacingMeters
                    }
                    remaining=distance-length
                }
            }
        }
        let values=Array(batches.values)
        return Result(batches: values,count: values.reduce(0) { $0+$1.count })
    }
}

@MainActor
enum M3DStreetLighting {
    private static var programTask: Task<UnlitMaterial.Program, Never>?

    private static func additiveProgram() async -> UnlitMaterial.Program {
        if let programTask { return await programTask.value }
        let task = Task { @MainActor in
            var descriptor = UnlitMaterial.Program.Descriptor()
            descriptor.applyPostProcessToneMap = false
            descriptor.blendMode = .add
            return await UnlitMaterial.Program(descriptor: descriptor)
        }
        programTask = task
        return await task.value
    }

    static func texture(emitter: Bool) throws -> TextureResource {
        let size=64
        // Additive blending ignores alpha. Bake the radial intensity into RGB,
        // with opaque BLACK outside the pool, so zero light adds exactly zero.
        let peak: CGFloat = emitter ? 0.95 : 0.22
        let middle: CGFloat = emitter ? 0.45 : 0.10
        guard let space=CGColorSpace(name: CGColorSpace.sRGB),
              let context=CGContext(data: nil,width: size,height: size,bitsPerComponent: 8,
                bytesPerRow: size*4,space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient=CGGradient(colorsSpace: space,colors: [
                CGColor(red: peak,green: 0.94*peak,blue: 0.82*peak,alpha: 1),
                CGColor(red: middle,green: 0.89*middle,blue: 0.70*middle,alpha: 1),
                CGColor(red: 0,green: 0,blue: 0,alpha: 1)
              ] as CFArray,locations: [0,0.35,1]) else { throw URLError(.cannotDecodeContentData) }
        context.setFillColor(CGColor(gray: 0,alpha: 1))
        context.fill(CGRect(x: 0,y: 0,width: size,height: size))
        context.drawRadialGradient(gradient,startCenter: CGPoint(x: 32,y: 32),startRadius: 0,
            endCenter: CGPoint(x: 32,y: 32),endRadius: 32,options: [])
        guard let image=context.makeImage() else { throw URLError(.cannotDecodeContentData) }
        return try TextureResource.generate(from: image,withName: "street-additive-\(UUID().uuidString)",options: .init(semantic: .color))
    }

    /// Additive light fades through RGB energy, not through transparency.
    /// The coordinator quantizes changes, so this never runs during steady light.
    static func setIntensity(_ intensity: Float, on container: Entity) {
        let linear = min(1,max(0,Double(intensity)))
        let encoded = linear <= 0.0031308 ? 12.92*linear : 1.055*pow(linear,1/2.4)-0.055
        let tint = UIColor(white: CGFloat(encoded),alpha: 1)
        for entity in container.children {
            guard var model = entity.components[ModelComponent.self] else { continue }
            for index in model.materials.indices {
                guard var material = model.materials[index] as? UnlitMaterial else { continue }
                material.color.tint = tint
                model.materials[index] = material
            }
            entity.components.set(model)
        }
    }

    static func make(_ geometry: M3DStreetLightGeometry.Result, sortGroup: ModelSortGroup) async throws -> Entity {
        let container=Entity(); container.name="prototype_street_lighting"
        let program = await additiveProgram()
        try Task.checkCancellation()
        func material(emitter: Bool) throws -> UnlitMaterial {
            let glowTexture=try texture(emitter: emitter)
            var material=UnlitMaterial(program: program)
            material.color = .init(tint: .white,texture: .init(glowTexture))
            // Keep the additive program; do not replace it with alpha blending.
            material.readsDepth = true
            material.writesDepth = false
            material.faceCulling = .none
            return material
        }
        let poolMaterial=try material(emitter: false)
        let bulbMaterial=try material(emitter: true)
        for (index,batch) in geometry.batches.enumerated() {
            try Task.checkCancellation()
            for (name,mesh) in [("pools",batch.pools),("bulbs",batch.bulbs)] {
                var descriptor=MeshDescriptor(name: "street-\(index)-\(name)")
                descriptor.positions=MeshBuffers.Positions(mesh.positions)
                descriptor.textureCoordinates=MeshBuffers.TextureCoordinates(mesh.uv)
                descriptor.primitives = .triangles(mesh.indices)
                let resource=try await MeshResource(from: [descriptor])
                let entity=ModelEntity(mesh: resource,materials: [name == "pools" ? poolMaterial : bulbMaterial])
                entity.components.set(ModelSortGroupComponent(group: sortGroup,order: 3))
                entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                container.addChild(entity)
            }
            await Task.yield()
        }
        return container
    }
}
