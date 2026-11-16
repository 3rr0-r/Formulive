import Foundation
import RealityKit
import UIKit
import simd
import Observation

// Single existing master switch: the FPS overlay also controls weather debugging.
nonisolated enum M3DWeatherDebugOptions {
    static var enabled: Bool { CIRCUIT_DEBUG_PERFORMANCE }
}

@MainActor @Observable
final class M3DWindDebug {
    static let shared = M3DWindDebug()
    var simulated = false
    var speedKmh: Double = 60
    // Direction TOWARDS which the air moves: north 0°, east 90°.
    var directionDegrees: Double = 90
    var variationDegrees: Double = 60
    var gusts: Double = 0.25
    var evolutionSeconds: Double = 8
    var seed: Int = 1
    var width: Double = 1
    var length: Double = 1
    var opacityMultiplier: Double = 1
    var advection: Double = 35
    var density: Double = 1
    var altitude: Double = 0
    var depth: Double = 1
    var useSimulation: Bool { M3DWeatherDebugOptions.enabled && simulated }

    struct Snapshot: Equatable {
        let simulated: Bool
        let speed, direction, variation, gusts, period: Float
        let seed: Int
    }
    var snapshot: Snapshot {
        Snapshot(simulated: useSimulation,speed: Float(speedKmh),direction: Float(directionDegrees),
            variation: Float(variationDegrees),gusts: Float(gusts),period: Float(evolutionSeconds),seed: seed)
    }
    func reset() {
        speedKmh = 60; directionDegrees = 90; variationDegrees = 60; gusts = 0.25
        evolutionSeconds = 8; seed = 1; width = 1; length = 1
        opacityMultiplier = 1; advection = 35; density = 1; altitude = 0; depth = 1
    }
    func visiblePreset() {
        simulated = true; speedKmh = 80; variationDegrees = 35; gusts = 0.2
        width = 3; length = 2; opacityMultiplier = 2; density = 1; advection = 35
    }
    func velocity(east: Float,north: Float,time: Float) -> SIMD2<Float> {
        let t = time*2*Float.pi/max(1,Float(evolutionSeconds)), phase = Float(seed)*1.2345
        // Smooth, repeatable spatial/temporal variation instead of random jumps.
        let a = sin(east/1400+t+phase)
        let b = sin(north/1100-t*0.71+phase*1.31)
        let c = cos((east+north)/2300+t*0.5+phase*0.37)
        let angle = (Float(directionDegrees)+(a+b+c)/3*Float(variationDegrees))*Float.pi/180
        let pulse = sin(east/1800-north/1700+t*0.63+phase)
        let speed = max(0,Float(speedKmh)/3.6*(1+Float(gusts)*pulse))
        return SIMD2(sin(angle),cos(angle))*speed
    }
}

@MainActor @Observable
final class M3DRainDebug {
    static let shared = M3DRainDebug()
    var simulated = false
    var millimetresPerHour: Double = 6
    var intensityMultiplier: Double = 1
    var density: Double = 1
    var useSimulation: Bool { M3DWeatherDebugOptions.enabled && simulated }
    func reset() {
        millimetresPerHour = 6; intensityMultiplier = 1; density = 1
    }
}

nonisolated enum M3DWeatherPalette {
    static func color(_ value: Float,layer: M3DWeatherLayer) -> SIMD4<Float> {
        let stops: [(Float,SIMD3<Float>)]
        switch layer {
        case .temperature:
            stops = [(-20,.init(0.38,0.15,0.7)),(0,.init(0.1,0.4,0.95)),(10,.init(0.1,0.8,0.9)),
                     (20,.init(0.3,0.85,0.4)),(30,.init(1,0.85,0.2)),(40,.init(1,0.35,0.1)),(50,.init(0.8,0.05,0.2))]
        case .wind:
            stops = [(0,.init(0.05,0.3,0.65)),(15,.init(0.05,0.65,0.9)),(35,.init(0.15,0.85,0.65)),
                     (60,.init(1,0.85,0.2)),(90,.init(1,0.3,0.1)),(120,.init(0.65,0.15,0.65))]
        case .precipitation:
            guard value>0.02 else { return .zero }
            stops = [(0,.init(0.1,0.7,1)),(1,.init(0.15,0.4,1)),(3,.init(0.55,0.2,0.9)),
                     (10,.init(0.95,0.3,0.75)),(30,.init(1,0.6,0.3)),(60,.init(1,0.95,0.6))]
        case .none: return .zero
        }
        var color = stops.last!.1
        if value<=stops[0].0 { color = stops[0].1 }
        else {
            for index in 1..<stops.count where value<=stops[index].0 {
                let a = stops[index-1], b = stops[index]
                let t = (value-a.0)/(b.0-a.0)
                color = a.1+(b.1-a.1)*t; break
            }
        }
        let alpha: Float = layer == .precipitation ? min(1,max(0,value/0.3)) : 1
        return SIMD4(color.x,color.y,color.z,alpha)
    }
    static func raster(frame: M3DWeatherFrame,layer: M3DWeatherLayer,
                       center: SIMD2<Float>,radius: Float,size: Int) -> Data {
        var bytes = [UInt8](repeating: 0,count: size*size*4)
        for y in 0..<size {
            if Task.isCancelled { return Data() }
            let north = frame.radius*(1-2*(Float(y)+0.5)/Float(size))
            for x in 0..<size {
                let east = frame.radius*(2*(Float(x)+0.5)/Float(size)-1)
                let point = SIMD2(east,north)
                let edge = min(1,max(0,(radius-simd_distance(point,center))/max(10,radius*0.015)))
                guard edge>0, let value = frame.sample(east: east,north: north).scalar(layer) else { continue }
                let rgba: SIMD4<Float>
                if layer == .precipitation {
                    let wetness: Float = value > 0.02 ? min(0.65, 0.12 + 0.53 * (1 - exp(-value / 2))) : 0
                    rgba = SIMD4(1,1,1,wetness)
                } else { rgba = color(value,layer: layer) }
                let alpha = rgba.w*edge
                let offset = (y*size+x)*4
                // CGImage uses premultiplied alpha.
                bytes[offset] = UInt8(min(255,max(0,rgba.x*alpha*255)))
                bytes[offset+1] = UInt8(min(255,max(0,rgba.y*alpha*255)))
                bytes[offset+2] = UInt8(min(255,max(0,rgba.z*alpha*255)))
                bytes[offset+3] = UInt8(min(255,max(0,alpha*255)))
            }
        }
        return Data(bytes)
    }
}

@MainActor
final class M3DWeatherRenderer {
    let root = Entity()
    private var surface: ModelEntity?
    private var build: Task<Void,Never>?
    private var textureJob: Task<Void,Never>?
    private var textureWorker: Task<Data,Never>?
    private var colorTexture: TextureResource?
    private var opacityResource: TextureResource?
    private struct TextureRequest: Sendable {
        let key: String
        let mesh: String
        let frame: M3DWeatherFrame
        let layer: M3DWeatherLayer
        let center: SIMD2<Float>
        let radius: Float
    }
    private var desiredTexture: TextureRequest?
    private var meshKey = ""
    private var textureKey = ""
    private var frameKey = ""
    private var frame: M3DWeatherFrame?
    // Shared meshes/materials, bounded pools, no particle mesh creation in animation.
    private static let maximumWind = 1536
    private static let maximumRain = 6144
    private static let colorBins = 24
    private struct Particle {
        let entity: ModelEntity
        var point: SIMD2<Float> = .zero
        var age: Float = 0
        var sampleAge: Float = 10
        var wind: SIMD2<Float> = .zero
        var rain: Float = 0
        var ground: Float = 0
        var colorBin: Int = -1
        var rainLife: Float = 1.7
        var emissionChance: Float = 0
    }
    private var windParticles: [Particle] = []
    private var rainParticles: [Particle] = []
    private var windMaterials: [UnlitMaterial] = []
    private var rainMaterials: [UnlitMaterial] = []
    private var windMesh: MeshResource?
    private var rainMesh: MeshResource?
    private var streakTexture: TextureResource?
    private var activeLayer: M3DWeatherLayer = .none
    private var quality: Float = 1
    private var averageDelta: Float = 1 / 120
    private var budgetClock: Float = 0
    private var generation: Float = 0
    private var lastDebugSnapshot: M3DWindDebug.Snapshot?
    private var rainRandomState: UInt32 = UInt32.random(in: 1...UInt32.max)
    private var elapsed: Float = 0
    private var lastOpacity: Float = -1
    private var stopped = false

    private struct Geometry: Sendable {
        let positions: [SIMD3<Float>]
        let uv: [SIMD2<Float>]
        let normals: [SIMD3<Float>]
        let indices: [UInt32]
    }
    private nonisolated static func geometry(environment: M3DEnvironment,relief: Bool,radius: Float,wet: Bool) -> Geometry {
        let terrain = environment.terrain
        let columns = relief ? terrain.columns : 2, rows = relief ? terrain.rows : 2
        var positions: [SIMD3<Float>] = [], uv: [SIMD2<Float>] = [], indices: [UInt32] = []
        var normals: [SIMD3<Float>] = []
        positions.reserveCapacity(columns*rows); uv.reserveCapacity(columns*rows)
        for row in 0..<rows {
            for col in 0..<columns {
                let east = relief ? Float(terrain.x0+Double(col)*terrain.step) : (Float(col)*2-1)*radius
                let north = relief ? Float(terrain.north0+Double(row)*terrain.step) : (Float(row)*2-1)*radius
                let height = relief ? Float(terrain.values[row*columns+col]) : 0
                positions.append(SIMD3(east,height+(wet ? 0.12 : 1.3),-north))
                if relief && wet {
                    let h: Float = max(1,Float(terrain.step))
                    let dx = (terrain.height(east: east+h,north: north)-terrain.height(east: east-h,north: north))/(2*h)
                    let dn = (terrain.height(east: east,north: north+h)-terrain.height(east: east,north: north-h))/(2*h)
                    normals.append(simd_normalize(SIMD3(-dx,1,dn)))
                } else { normals.append(SIMD3(0,1,0)) }
                uv.append(SIMD2((east/radius+1)/2,(north/radius+1)/2))
                if row<rows-1 && col<columns-1 {
                    let a = UInt32(row*columns+col), b = a+1, c = a+UInt32(columns), d = c+1
                    indices += [a,b,c,b,d,c]
                }
            }
        }
        return Geometry(positions: positions,uv: uv,normals: normals,indices: indices)
    }
    private func prepare(environment: M3DEnvironment,relief: Bool,radius: Float,group: ModelSortGroup,wet: Bool,identity: String) {
        let key = "\(identity)|\(relief)|\(radius)|\(wet)|\(environment.terrain.columns)|\(environment.terrain.rows)"
        guard key != meshKey else { return }
        meshKey = key; surface?.removeFromParent(); surface = nil; textureKey = ""
        build?.cancel(); textureJob?.cancel(); textureWorker?.cancel(); textureJob = nil; desiredTexture = nil
        build = Task { @MainActor [weak self] in
            let worker = Task.detached(priority: .utility) { Self.geometry(environment: environment,relief: relief,radius: radius,wet: wet) }
            let data = await worker.value
            guard let self, !Task.isCancelled else { return }
            do {
                var descriptor = MeshDescriptor(name: "weather-terrain")
                descriptor.positions = MeshBuffers.Positions(data.positions)
                descriptor.normals = MeshBuffers.Normals(data.normals)
                descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(data.uv)
                descriptor.primitives = .triangles(data.indices)
                let mesh = try await MeshResource(from: [descriptor])
                guard !Task.isCancelled, meshKey == key else { return }
                let model = ModelEntity(mesh: mesh,materials: [UnlitMaterial(color: .clear)])
                model.components.set(ModelSortGroupComponent(group: group,order: wet ? 46 : 2))
                model.components.set(DynamicLightShadowComponent(castsShadow: false))
                root.addChild(model); surface = model
            } catch { if !Task.isCancelled, meshKey == key { meshKey = "" } }
        }
    }

    func update(state: M3DWeatherState,date: Date,environment: M3DEnvironment,relief: Bool,
                visible: Bool,elevation: Float,dt: Float,metresPerPoint: Float,group: ModelSortGroup,
                location: M3DSolarLocation?,viewCenter: SIMD2<Float>,viewRadius: Float) {
        guard !stopped else { return }
        let debug = M3DWindDebug.shared
        let rainDebug = M3DRainDebug.shared
        let simulatedWind = state.layer == .wind && debug.useSimulation
        let simulatedRain = state.layer == .precipitation && rainDebug.useSimulation
        let simulated = simulatedWind || simulatedRain
        guard visible, state.layer != .none else {
            if root.isEnabled { root.isEnabled = false }; return
        }
        let newFrameKey: String
        let sourceRadius: Float
        let sourceIdentity: String
        let nextFrame: M3DWeatherFrame?
        if simulated {
            sourceRadius = max(1,environment.mapBoundary.radiusMeters)
            sourceIdentity = simulatedWind ? "debug-wind" : "debug-rain"
            newFrameKey = simulatedRain ? "\(sourceIdentity)|\(rainDebug.millimetresPerHour)" : sourceIdentity
            // No HTTP, JSON, circuit-name matching or source-date requirement.
            // Wind samples the generator below; rain uses this constant test field.
            if frameKey == newFrameKey { nextFrame = frame }
            else {
                let value = M3DWeatherFrame.Value(temperature: nil,
                    rain: simulatedRain ? Float(rainDebug.millimetresPerHour) : nil,wind: .zero)
                nextFrame = M3DWeatherFrame(radius: sourceRadius,columns: 2,rows: 2,
                    values: Array(repeating: value,count: 4))
            }
        } else {
            guard let field = state.field, let location,
                  abs(field.origin[0]-location.longitude)<0.00001,
                  abs(field.origin[1]-location.latitude)<0.00001,field.contains(date) else {
                if root.isEnabled { root.isEnabled = false }; return
            }
            sourceRadius = field.radius_m; sourceIdentity = field.id
            let rainMultiplier: Float = state.layer == .precipitation && M3DWeatherDebugOptions.enabled
                ? Float(rainDebug.intensityMultiplier) : 1
            newFrameKey = "\(field.id)|\(Int(date.timeIntervalSince1970/60))|rain-scale=\(rainMultiplier)"
            if newFrameKey == frameKey { nextFrame = frame }
            else if let original = field.frame(at: date),rainMultiplier != 1 {
                nextFrame = M3DWeatherFrame(radius: original.radius,columns: original.columns,rows: original.rows,
                    values: original.values.map { value in
                        .init(temperature: value.temperature,rain: value.rain.map { $0*rainMultiplier },wind: value.wind)
                    })
            } else { nextFrame = field.frame(at: date) }
        }
        if activeLayer != state.layer {
            activeLayer = state.layer
            build?.cancel(); textureJob?.cancel(); textureWorker?.cancel()
            textureJob = nil; desiredTexture = nil
            surface?.removeFromParent(); surface = nil; meshKey = ""; textureKey = ""
            for particle in windParticles { particle.entity.isEnabled = false }
            for particle in rainParticles { particle.entity.isEnabled = false }
        }
        let changedFrame = newFrameKey != frameKey
        if changedFrame { frameKey = newFrameKey; frame = nextFrame }
        guard let frame else { if root.isEnabled { root.isEnabled = false }; return }
        if !root.isEnabled { root.isEnabled = true }
        if abs(root.scale.y-elevation)>0.000001 { root.scale.y = elevation }
        let visibility: Float = state.layer == .wind && M3DWeatherDebugOptions.enabled ? Float(debug.opacityMultiplier) : 1
        let opacity = min(1,Float(state.opacity)*visibility)
        if opacity != lastOpacity { root.components.set(OpacityComponent(opacity: opacity)); lastOpacity = opacity }
        if state.layer != .wind {
            prepare(environment: environment,relief: relief,radius: sourceRadius,group: group,wet: state.layer == .precipitation,identity: sourceIdentity)
        }
        let key = "\(frameKey)|\(state.layer.rawValue)|\(meshKey)"
        if state.layer != .wind && surface != nil && textureKey != key {
            let layer = state.layer, center = SIMD2(environment.mapBoundary.center[0],environment.mapBoundary.center[1])
            let radius = environment.mapBoundary.radiusMeters
            desiredTexture = TextureRequest(key: key,mesh: meshKey,frame: frame,layer: layer,center: center,radius: radius)
            // Throttle, rather than debounce: a continuously dragged slider
            // still refreshes the layer, with one CPU/GPU preparation at a time.
            if textureJob == nil {
            textureJob = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
                guard let self, let latest = desiredTexture else { return }
                defer { if meshKey == latest.mesh { textureJob = nil } }
                let worker = Task.detached(priority: .utility) {
                    M3DWeatherPalette.raster(frame: latest.frame,layer: latest.layer,center: latest.center,radius: latest.radius,size: 192)
                }
                textureWorker = worker
                let bytes = await worker.value
                guard !Task.isCancelled, meshKey == latest.mesh, activeLayer == latest.layer,
                      desiredTexture?.key == latest.key, bytes.count == 192*192*4,
                      let provider = CGDataProvider(data: bytes as CFData),
                      let image = CGImage(width: 192,height: 192,bitsPerComponent: 8,bitsPerPixel: 32,
                          bytesPerRow: 192*4,space: CGColorSpaceCreateDeviceRGB(),
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                          provider: provider,decode: nil,shouldInterpolate: true,intent: .defaultIntent) else { return }
                do {
                    let texture: TextureResource
                    if let existing = colorTexture {
                        try existing.replace(withImage: image,options: .init(semantic: .color)); texture = existing
                    } else {
                        texture = try TextureResource.generate(from: image,options: .init(semantic: .color))
                        colorTexture = texture
                    }
                    var opacity = PhysicallyBasedMaterial.Opacity(floatLiteral: 1)
                    guard let mask = updateOpacityTexture(bytes: bytes,size: 192) else { throw URLError(.cannotDecodeContentData) }
                    opacity.texture = .init(mask)
                    if latest.layer == .precipitation {
                        // Neutral wet coat: existing environment/sun provide the reflections.
                        // This is not a second colored weather map or a screen-space mirror.
                        var material = PhysicallyBasedMaterial()
                        material.baseColor = .init(tint: UIColor(white: 0.16,alpha: 1))
                        material.metallic = 0.0
                        material.roughness = 0.07
                        material.specular = 0.85
                        material.clearcoat = 1.0
                        material.clearcoatRoughness = 0.04
                        material.blending = .transparent(opacity: opacity)
                        material.faceCulling = .none; material.readsDepth = true; material.writesDepth = false
                        surface?.model?.materials = [material]
                    } else {
                        var material = UnlitMaterial()
                        material.color = .init(tint: .white,texture: .init(texture))
                        material.blending = .transparent(opacity: opacity)
                        material.faceCulling = .none; material.readsDepth = true; material.writesDepth = false
                        surface?.model?.materials = [material]
                    }
                    textureKey = latest.key
                } catch { textureKey = "" }
            }
            }
        }
        updateParticles(layer: state.layer,frame: frame,environment: environment,relief: relief,
            dt: dt,metresPerPoint: metresPerPoint,group: group,viewCenter: viewCenter,
            viewRadius: viewRadius,changedFrame: changedFrame)
    }

    private func prepareParticleResources(rain: Bool) {
        if streakTexture == nil { streakTexture = Self.trailTexture() }
        if windMesh == nil { windMesh = MeshResource.generatePlane(width: 1,depth: 1) }
        if rain && rainMesh == nil {
            // Two crossed vertical quads remain visible when the camera rotates.
            var descriptor = MeshDescriptor(name: "weather-rain-cross")
            descriptor.positions = MeshBuffers.Positions([
                SIMD3<Float>(-0.5,-0.5,0),SIMD3(0.5,-0.5,0),SIMD3(-0.5,0.5,0),SIMD3(0.5,0.5,0),
                SIMD3(0,-0.5,-0.5),SIMD3(0,-0.5,0.5),SIMD3(0,0.5,-0.5),SIMD3(0,0.5,0.5)])
            descriptor.textureCoordinates = MeshBuffers.TextureCoordinates([
                SIMD2<Float>(0,0),SIMD2(1,0),SIMD2(0,1),SIMD2(1,1),
                SIMD2(0,0),SIMD2(1,0),SIMD2(0,1),SIMD2(1,1)])
            descriptor.primitives = .triangles([0,1,2,1,3,2,4,5,6,5,7,6])
            rainMesh = try? MeshResource.generate(from: [descriptor])
        }
        if windMaterials.isEmpty { windMaterials = materials(layer: .wind) }
        if rain && rainMaterials.isEmpty { rainMaterials = materials(layer: .precipitation) }
    }
    private func materials(layer: M3DWeatherLayer) -> [UnlitMaterial] {
        (0..<Self.colorBins).map { index in
            let t = Float(index)/Float(Self.colorBins-1)
            let value = layer == .wind ? t*120 : 0.03+60*t*t
            let rgba = M3DWeatherPalette.color(value,layer: layer)
            let rgb = SIMD3(rgba.x,rgba.y,rgba.z)
            // Rain keeps a lighter tint so it reads as falling water.
            let color = layer == .wind ? rgb : rgb*0.45+SIMD3<Float>(repeating: 0.55)
            let tint = UIColor(red: CGFloat(color.x),green: CGFloat(color.y),blue: CGFloat(color.z),alpha: 1)
            var material = UnlitMaterial(color: tint)
            material.faceCulling = .none; material.readsDepth = true; material.writesDepth = false
            var opacity = PhysicallyBasedMaterial.Opacity(floatLiteral: 0.9)
            if let streakTexture {
                material.color = .init(tint: tint,texture: .init(streakTexture))
                opacity.texture = .init(streakTexture)
            }
            material.blending = .transparent(opacity: opacity)
            return material
        }
    }
    private func updateBudget(dt: Float) {
        // Evaluate display cadence, not the deliberately limited 30 Hz particle cadence.
        averageDelta += (min(0.1,max(0.001,dt))-averageDelta)*0.035
        budgetClock += dt
        guard budgetClock > 1 else { return }
        budgetClock = 0
        if averageDelta > 1/50 { quality = max(0.25,quality-0.125) }
        else if averageDelta < 1/70 { quality = min(1,quality+0.0625) }
        switch ProcessInfo.processInfo.thermalState {
        case .critical: quality = min(quality,0.25)
        case .serious: quality = min(quality,0.5)
        default: break
        }
        if ProcessInfo.processInfo.isLowPowerModeEnabled { quality = min(quality,0.5) }
    }
    private static func fraction(_ value: Float) -> Float { value-floor(value) }
    private static func spawn(index: Int,generation: Float,center: SIMD2<Float>,radius: Float,
                              mapCenter: SIMD2<Float>,mapRadius: Float) -> SIMD2<Float> {
        let seed = Float(index)+generation*0.73
        let angle = seed*2.39996323
        let distance = radius*sqrt(fraction(seed*0.61803399+0.5))
        var point = center+SIMD2(cos(angle),sin(angle))*distance
        let offset = point-mapCenter, length = simd_length(offset)
        if length > mapRadius*0.98 { point = mapCenter+offset*(mapRadius*0.98/max(1,length)) }
        return point
    }
    private func rainRandom() -> Float {
        // Fast nonzero xorshift state; independent draws for births, lifetime and position.
        rainRandomState ^= rainRandomState << 13
        rainRandomState ^= rainRandomState >> 17
        rainRandomState ^= rainRandomState << 5
        return Float(rainRandomState >> 8)/16_777_216
    }
    private func rainSpawn(center: SIMD2<Float>,radius: Float,
                           mapCenter: SIMD2<Float>,mapRadius: Float) -> SIMD2<Float> {
        let angle = rainRandom()*2*Float.pi
        let distance = radius*sqrt(rainRandom())
        var point = center+SIMD2(cos(angle),sin(angle))*distance
        let offset = point-mapCenter, length = simd_length(offset)
        if length > mapRadius*0.98 { point = mapCenter+offset*(mapRadius*0.98/max(1,length)) }
        return point
    }
    private func updateParticles(layer: M3DWeatherLayer,frame: M3DWeatherFrame,
        environment: M3DEnvironment,relief: Bool,dt: Float,metresPerPoint: Float,
        group: ModelSortGroup,viewCenter: SIMD2<Float>,viewRadius: Float,changedFrame: Bool) {
        guard layer == .wind || layer == .precipitation else { return }
        updateBudget(dt: dt)
        let rain = layer == .precipitation
        prepareParticleResources(rain: rain)
        let maximum = rain ? Self.maximumRain : Self.maximumWind
        let debug = M3DWindDebug.shared
        let debugEnabled = M3DWeatherDebugOptions.enabled && !rain
        let snapshot = debug.snapshot
        let changedDebug = debugEnabled && snapshot != lastDebugSnapshot
        if changedDebug { lastDebugSnapshot = snapshot }
        let rainDebug = M3DRainDebug.shared
        let densityScale = rain
            ? (M3DWeatherDebugOptions.enabled ? Float(rainDebug.density) : 1)
            : (debugEnabled ? Float(debug.density) : 1)
        var speedSum: Float = 0, speedCount: Float = 0
        var peakRain: Float = 0
        for value in frame.values {
            if let wind = value.wind { speedSum += simd_length(wind)*3.6; speedCount += 1 }
            peakRain = max(peakRain,value.rain ?? 0)
        }
        let meanSpeed = debugEnabled && snapshot.simulated ? snapshot.speed : speedSum/max(1,speedCount)
        // More visible by default; strong winds fill a larger bounded pool.
        let windBudget = meanSpeed > 0.54 ? 768+768*min(1,max(0,meanSpeed/90)) : 0
        // Keep the same reference density at 60 mm/h, but scale the pool above
        // that reference instead of saturating the probability early.
        let rainReference = max(60,peakRain)
        let baseBudget: Float = rain ? (peakRain > 0 ? 3072*rainReference/60 : 0) : windBudget
        let target = min(maximum,max(0,Int(baseBudget*quality*densityScale)))
        let mesh = rain ? rainMesh : windMesh
        guard let mesh else { return }
        let palette = rain ? rainMaterials : windMaterials
        // Add a small batch per display tick to avoid allocating thousands at once.
        let existing = rain ? rainParticles.count : windParticles.count
        if existing < target {
            for index in existing..<min(target,existing+32) {
                let entity = ModelEntity(mesh: mesh,materials: [palette[0]])
                entity.components.set(ModelSortGroupComponent(group: group,order: 50))
                entity.components.set(DynamicLightShadowComponent(castsShadow: false))
                entity.isEnabled = false; root.addChild(entity)
                var particle = Particle(entity: entity,age: Float(index%97)/97*7)
                if rain {
                    particle.rainLife = 1.15+rainRandom()*1.35
                    particle.age = rainRandom()*particle.rainLife
                    particle.emissionChance = rainRandom()
                    rainParticles.append(particle)
                } else { windParticles.append(particle) }
            }
        }
        if changedFrame || changedDebug {
            if rain { for i in rainParticles.indices { rainParticles[i].sampleAge = 10 } }
            else { for i in windParticles.indices { windParticles[i].sampleAge = 10 } }
        }
        elapsed += dt
        guard elapsed >= 1/30 else { return }
        let delta = min(0.1,elapsed); elapsed = 0; generation += delta
        let center = SIMD2(environment.mapBoundary.center[0],environment.mapBoundary.center[1])
        let mapRadius = environment.mapBoundary.radiusMeters
        let radius = max(25,min(mapRadius,viewRadius))
        let count = rain ? rainParticles.count : windParticles.count
        let pixel = max(0.05,metresPerPoint)
        let columnHeight = min(650,max(25,pixel*100))
        let rainLength = min(columnHeight*0.3,max(2,pixel*14))
        let windDepth = min(500,max(12,pixel*55))*(debugEnabled ? Float(debug.depth) : 1)
        for index in 0..<count {
            var particle = rain ? rainParticles[index] : windParticles[index]
            let entity = particle.entity
            guard index < target else {
                if entity.isEnabled { entity.isEnabled = false }
                continue
            }
            particle.age += delta; particle.sampleAge += delta
            var life: Float = rain ? particle.rainLife : 7
            let outside = simd_distance(particle.point,viewCenter)>radius || simd_distance(particle.point,center)>mapRadius
            if outside || particle.age >= life || particle.colorBin < 0 {
                if rain {
                    particle.point = rainSpawn(center: viewCenter,radius: radius,mapCenter: center,mapRadius: mapRadius)
                    if particle.colorBin >= 0 {
                        particle.rainLife = 1.15+rainRandom()*1.35
                        // Independent pauses break periodic re-emission and visible waves.
                        particle.age = -(0.02+rainRandom()*0.23)
                        particle.emissionChance = rainRandom()
                    }
                    life = particle.rainLife
                } else {
                    particle.point = Self.spawn(index: index,generation: generation,center: viewCenter,
                        radius: radius,mapCenter: center,mapRadius: mapRadius)
                    if particle.colorBin >= 0 { particle.age = 0 }
                }
                particle.sampleAge = 10
            }
            if debugEnabled && snapshot.simulated {
                particle.wind = debug.velocity(east: particle.point.x,north: particle.point.y,time: generation)
            }
            if !rain { particle.point += particle.wind*(delta*(debugEnabled ? Float(debug.advection) : 35)) }
            if particle.sampleAge >= 0.35 {
                let value = frame.sample(east: particle.point.x,north: particle.point.y)
                particle.wind = debugEnabled && snapshot.simulated
                    ? debug.velocity(east: particle.point.x,north: particle.point.y,time: generation)
                    : value.wind ?? .zero
                particle.rain = value.rain ?? 0
                particle.ground = relief ? environment.terrain.height(east: particle.point.x,north: particle.point.y) : 0
                particle.sampleAge = 0
                let speed = simd_length(particle.wind)*3.6
                let unit = rain ? sqrt(max(0,(particle.rain-0.03)/60)) : speed/120
                let bin = min(Self.colorBins-1,max(0,Int(unit*Float(Self.colorBins-1))))
                if bin != particle.colorBin { entity.model?.materials = [palette[bin]]; particle.colorBin = bin }
            }
            // Expected visible density is linear in the local precipitation.
            // No square root, constant drizzle offset or shifted threshold.
            let density = min(1,max(0,particle.rain/rainReference))
            let drawRain = particle.age >= 0 && particle.emissionChance < density
            let localSpeed = simd_length(particle.wind)*3.6
            let localDensity = min(1,max(0,localSpeed/max(1,meanSpeed)))
            let drawWind = localSpeed > 0.54 && Self.fraction(Float(index)*0.56984029)<localDensity
            let shouldDraw = rain ? drawRain : drawWind
            if entity.isEnabled != shouldDraw { entity.isEnabled = shouldDraw }
            if shouldDraw {
                if rain {
                    let phase = min(1,particle.age/life)
                    entity.position = SIMD3(particle.point.x,particle.ground+rainLength/2+columnHeight*(1-phase),-particle.point.y)
                    entity.orientation = simd_quatf(angle: 0,axis: SIMD3(0,1,0))
                    let width = min(5,max(0.12,pixel*0.7))
                    entity.scale = SIMD3(width,rainLength,width)
                } else {
                    let altitude = debugEnabled ? Float(debug.altitude) : 0
                    // A stable per-trail altitude fills a volume, instead of one sheet.
                    let heightFraction = Self.fraction((Float(index)+0.5)*0.41421356)
                    let height = particle.ground+max(2,pixel*2)+altitude+windDepth*heightFraction
                    entity.position = SIMD3(particle.point.x,height,-particle.point.y)
                    entity.orientation = simd_quatf(angle: atan2(-particle.wind.x,particle.wind.y),axis: SIMD3(0,1,0))
                    let widthScale = debugEnabled ? Float(debug.width) : 1
                    let lengthScale = debugEnabled ? Float(debug.length) : 1
                    let width = min(12,max(0.25,pixel*0.9))*widthScale
                    entity.scale = SIMD3(width,1,min(180,max(4,pixel*28))*lengthScale)
                }
                let fade = min(1,particle.age/(rain ? 0.12 : 0.7))*min(1,(life-particle.age)/(rain ? 0.15 : 0.7))
                entity.components.set(OpacityComponent(opacity: max(0,fade)))
            }
            if rain { rainParticles[index] = particle } else { windParticles[index] = particle }
        }
    }
    private func updateOpacityTexture(bytes: Data,size: Int) -> TextureResource? {
        let rgba = [UInt8](bytes)
        let alpha = stride(from: 3,to: rgba.count,by: 4).map { rgba[$0] }
        guard let provider = CGDataProvider(data: Data(alpha) as CFData),
              let image = CGImage(width: size,height: size,bitsPerComponent: 8,bitsPerPixel: 8,bytesPerRow: size,
                space: CGColorSpaceCreateDeviceGray(),bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,decode: nil,shouldInterpolate: true,intent: .defaultIntent) else { return nil }
        do {
            if let existing = opacityResource {
                try existing.replace(withImage: image,options: .init(semantic: .raw)); return existing
            }
            let resource = try TextureResource.generate(from: image,options: .init(semantic: .raw))
            opacityResource = resource; return resource
        } catch { return nil }
    }
    private static func trailTexture() -> TextureResource? {
        let width = 8, height = 64
        var pixels = [UInt8](repeating: 0,count: width*height*4)
        for y in 0..<height {
            let t = Float(y)/Float(height-1)
            let along = min(1,t*12)*pow(1-t,1.4)
            for x in 0..<width {
                let across = pow(sin(Float.pi*(Float(x)+0.5)/Float(width)),1.5)
                let alpha = UInt8(min(255,max(0,along*across*255)))
                let offset = (y*width+x)*4
                pixels[offset] = alpha; pixels[offset+1] = alpha; pixels[offset+2] = alpha; pixels[offset+3] = alpha
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width,height: height,bitsPerComponent: 8,bitsPerPixel: 32,bytesPerRow: width*4,
                space: CGColorSpaceCreateDeviceRGB(),bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,decode: nil,shouldInterpolate: true,intent: .defaultIntent) else { return nil }
        return try? TextureResource.generate(from: image,withName: "weather-wind-trail-\(UUID().uuidString)",options: .init(semantic: .color))
    }
    func stop() {
        stopped = true; build?.cancel(); textureJob?.cancel(); textureWorker?.cancel()
        colorTexture = nil; opacityResource = nil
        root.children.removeAll(); windParticles = []; rainParticles = []; surface = nil; frame = nil
        windMaterials = []; rainMaterials = []; windMesh = nil; rainMesh = nil; streakTexture = nil
    }
}
