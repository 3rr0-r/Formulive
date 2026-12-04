import Foundation
import CoreGraphics
import RealityKit
import UIKit
import simd

// Prototype switches: rebuild the app to compare FPS with and without lights.
nonisolated enum M3DStreetLightStyle {
    static let enabled = true
    static let spacingMeters: Float = 28 // lamps alternate between both sides
    static let heightMeters: Float = 8
    static let roadsideOffsetMeters: Float = 4.5 // synthetic curb estimate
    static let armMeters: Float = 1.6 // the head leans over the carriageway
    static let poleWidthMeters: Float = 0.16
    static let glowDiameterMeters: Float = 0.9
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
        var bulbs = Mesh()
        var poles = Mesh()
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
            let across=SIMD2(-along.y,along.x)
            let side: Float = batch.count % 2 == 0 ? 1 : -1
            let foot=point+across*(M3DStreetLightStyle.roadsideOffsetMeters*side)
            let head=point+across*((M3DStreetLightStyle.roadsideOffsetMeters-M3DStreetLightStyle.armMeters)*side)
            let top=height(foot,lift: M3DStreetLightStyle.heightMeters)
            func quad(_ mesh: inout Mesh, _ corners: [SIMD3<Float>]) {
                let first=UInt32(mesh.positions.count)
                mesh.positions += corners
                mesh.uv += [SIMD2(0,0),SIMD2(1,0),SIMD2(1,1),SIMD2(0,1)]
                mesh.indices += [first,first+1,first+2,first,first+2,first+3]
            }
            // Three crossed halos: the head glows from every camera angle, not only from above.
            let centre=SIMD3(head.x,top,-head.y), half=M3DStreetLightStyle.glowDiameterMeters/2
            let x=SIMD3(along.x,0,-along.y)*half, z=SIMD3(across.x,0,-across.y)*half, y=SIMD3<Float>(0,half,0)
            for (a,b) in [(x,z),(x,y),(z,y)] {
                quad(&batch.bulbs,[centre-a-b,centre+a-b,centre+a+b,centre-a+b])
            }
            // Mast (two crossed blades) and arm up to the head.
            let ground=SIMD3(foot.x,height(foot,lift: 0),-foot.y), mast=SIMD3(foot.x,top,-foot.y)
            let w=M3DStreetLightStyle.poleWidthMeters/2
            for blade in [SIMD3(along.x,0,-along.y)*w, SIMD3(across.x,0,-across.y)*w] {
                quad(&batch.poles,[ground-blade,ground+blade,mast+blade,mast-blade])
            }
            let rise=SIMD3<Float>(0,w*2,0)
            quad(&batch.poles,[mast-rise,centre-rise,centre,mast])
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

    /// Halo d'une lampe. La lumière au sol est dessinée par le shader du sol : des disques superposés se découpaient.
    static func texture() throws -> TextureResource {
        let size=64
        // Additive blending ignores alpha. Bake the radial intensity into RGB,
        // with opaque BLACK outside the pool, so zero light adds exactly zero.
        let peak: CGFloat = 0.7
        // Warm LED white with a small hot core.
        let levels: [CGFloat] = [1, 0.55, 0.12, 0.03, 0]
        let locations: [CGFloat] = [0, 0.14, 0.34, 0.65, 1]
        guard let space=CGColorSpace(name: CGColorSpace.sRGB),
              let context=CGContext(data: nil,width: size,height: size,bitsPerComponent: 8,
                bytesPerRow: size*4,space: space,bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let gradient=CGGradient(colorsSpace: space,colors: levels.map {
                CGColor(red: $0*peak,green: 0.87*$0*peak,blue: 0.66*$0*peak,alpha: 1)
              } as CFArray,locations: locations) else { throw URLError(.cannotDecodeContentData) }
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
        func material() throws -> UnlitMaterial {
            let glowTexture=try texture()
            var material=UnlitMaterial(program: program)
            material.color = .init(tint: .white,texture: .init(glowTexture))
            // Keep the additive program; do not replace it with alpha blending.
            material.readsDepth = true
            material.writesDepth = false
            material.faceCulling = .none
            return material
        }
        let bulbMaterial=try material()
        // Lit, not additive: setIntensity leaves it alone and the moon shapes it.
        var poleMaterial=PhysicallyBasedMaterial()
        poleMaterial.baseColor = .init(tint: UIColor(white: 0.16, alpha: 1))
        poleMaterial.roughness = 0.8
        poleMaterial.faceCulling = .none
        for (index,batch) in geometry.batches.enumerated() {
            try Task.checkCancellation()
            let parts: [(String,M3DStreetLightGeometry.Mesh,any RealityKit.Material)] = [
                ("bulbs",batch.bulbs,bulbMaterial),("poles",batch.poles,poleMaterial)]
            for (name,mesh,material) in parts {
                var descriptor=MeshDescriptor(name: "street-\(index)-\(name)")
                descriptor.positions=MeshBuffers.Positions(mesh.positions)
                descriptor.textureCoordinates=MeshBuffers.TextureCoordinates(mesh.uv)
                descriptor.primitives = .triangles(mesh.indices)
                let resource=try await MeshResource(from: [descriptor])
                let entity=ModelEntity(mesh: resource,materials: [material])
                // Only the additive passes join the ordered ground sorting.
                if name != "poles" { entity.components.set(ModelSortGroupComponent(group: sortGroup,order: 3)) }
                entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                container.addChild(entity)
            }
            await Task.yield()
        }
        return container
    }
}
