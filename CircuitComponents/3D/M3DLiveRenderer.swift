import SwiftUI
import RealityKit
import UIKit
import QuartzCore
import simd

// Physical outer diameter when close enough; distant markers retain a readable
// screen-size floor. Selection halo may extend beyond this footprint.
private let CIRCUIT_3D_DRIVER_DIAMETER_METERS: Float = 3.80

@MainActor
struct M3DLiveRenderer: UIViewRepresentable {
    let input: CircuitPrototype3DCanvas
    let environment: M3DEnvironment
    let groundMap: CircuitPreparedMap
    let options: M3DOptions
    let active: Bool

    func makeCoordinator() -> Coordinator { Coordinator(input: input, environment: environment, groundMap: groundMap, options: options) }
    func makeUIView(context: Context) -> ARView {
        let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
        context.coordinator.install(view)
        context.coordinator.setActive(active)
        return view
    }
    func updateUIView(_ view: ARView, context: Context) {
        context.coordinator.update(input: input, options: options)
        context.coordinator.setActive(active)
    }
    static func dismantleUIView(_ view: ARView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor
    final class Coordinator: NSObject {
        var input: CircuitPrototype3DCanvas
        let environment: M3DEnvironment
        let groundMap: CircuitPreparedMap
        private var surfaceTexture: TextureResource?
        private var surfaceShowsGreen: Bool?
        private var detailTask: Task<Void,Never>?
        private var detailLastAttempt: CFTimeInterval = 0
        private var detailPreparedForEntry = false
        private var terrainTiles: [M3DTerrainSurface.Key:TerrainTile] = [:]
        private var refinedParents: [M3DTerrainSurface.Key:[M3DTerrainSurface.Key]] = [:]
        private var refinedContainers: [M3DTerrainSurface.Key:Entity] = [:]
        private var terrainBaseMaterial: (any RealityKit.Material)?
        private var detailClock = 0
        private struct TerrainTile {
            let model: ModelEntity
            var baseModel: ModelComponent
            let geometry: M3DTerrainSurface.Tile?
            var detail: TextureResource?
            var used: Int = 0
        }
        var options: M3DOptions
        weak var view: ARView?
        private let root = AnchorEntity(world: .zero)
        private let startingGrid = M3DStartingGrid()
        private let weatherRenderer = M3DWeatherRenderer()
        private var gridCameraBlend: Float = 0
        private var gridOrientationTarget: (yaw: Float, pitch: Float)?
        private var gridCameraReturn: (transform: Transform, fov: Float, time: Float)?
        private var reverseGridFOV: Float = 48
        private var gridMood: Float = 0
        private var gridBaseSun: Float = 2200
        private var gridBaseFill: Float = 800
        private var gridBaseEnvironment: Float = 0
        private var usesLitSceneMaterials: Bool { usesSolarMaterials && input.grid == nil }
        private var gridRowDrag = false
        private let decor = Entity()
        private let overlays = Entity()
        private let camera = PerspectiveCamera()
        private let sun = DirectionalLight()
        private let skyFill = DirectionalLight()
        private var lastPhysicalLighting: Bool?
        private var lastLightingPoll: CFTimeInterval = -100
        private var lastSolarInstant: TimeInterval?
        private var lastShadowDistance: Float = 0
        private var lastSolarOverride: Date?
        private var wasSolarTimeEditing = false
        private var originalEnvironmentExponent: Float = 0
        private var originalEnvironmentResource: EnvironmentResource?
        private var solarSkyResource: EnvironmentResource?
        private var solarSkyTask: Task<Void, Never>?
        private var solarSkyFailed = false
        private var streetRoot: Entity?
        private var streetTask: Task<Void, Never>?
        private var streetFailed = false
        private var streetStrength: Float = 0
        private var streetOpacity: Float = 0
        private var streetIntensityBucket = -1
        private var originalHDRDisabled = false
        private var lastSolarDiagnostic: CFTimeInterval = -100
        private var facilitySurfaces: [(ModelEntity, UIColor)] = []
        private var usesSolarMaterials: Bool { options.realisticSunlight && input.solarLocation != nil }
        private var displayLink: CADisplayLink?
        private var proxy: DisplayProxy?
        private var buildTask: Task<Void, Never>?
        private var buildGeneration = UUID()
        private var geometryRevision: UUID?
        private var lastTimestamp: CFTimeInterval?
        private var sourceBounds = CGRect.null
        private var sceneReady = false
        private var revealElapsed: Float = 0
        private var morphTime: Float = 0
        private var pendingReady = false
        private var snapshotInFlight = false
        private var flatHandoffRemaining: Float = 0
        private var strokeMeshes: [M3DGroundStroke] = []
        private var didNotifyFlat = true
        private var renderedYaw: Float = 0
        private var reverseCamera: (target: SIMD3<Float>,distance: Float,pitch: Float,yaw: Float,start: Float)?
        private var morphProgress: Float = 0
        private var elevationProgress: Float = 0.000001
        private var lowerPitchLimit: Float = 0.62
        private var flatYaw: Float = 0
        private let morphDuration = Float(CircuitSceneTransition.reliefDuration)
        private var yaw: Float = 0.2
        private var pitch: Float = 0.95
        private var renderedPitch: Float = 0.95
        private var orbitVelocity = SIMD2<Float>.zero
        private var isOrbitDragging = false
        private var lastOrbitMovement: CFTimeInterval = 0
        private let orbitSensitivity: Float = 0.006
        private let orbitDamping: Float = 5.0
        private let minimumPitch: Float = 0.62
        private let maximumPitch: Float = 1.56
        private var zoom: Float = 1
        private var pan = SIMD3<Float>.zero
        private var smoothedTarget = SIMD3<Float>.zero
        private var smoothedDistance: Float = 2500
        private var isCameraInitialized = false
        private let appearance = CircuitCarAppearanceStore()
        private let driverRoot=Entity()
        private var driverAssets: M3DDriverAssets?
        private var drivers: [Int:M3DDriverBadge]=[:]
        // Explicit color order, with ORDINARY per-model depth writes for ground
        // and buildings. Do not defer terrain depth across tiles (.postPass):
        // hills must still occlude farther hills. Only map annotations ignore Z.
        private let sceneSort = ModelSortGroup(depthPass: nil)
        private let trackBuildingOrder: Int32 = 100
        private var carHits: [(Int, CGPoint)] = []
        private var annotations: [Annotation] = []
        private var pieces: [Piece] = []
        private var status: UILabel?
        private var currentFrame = 0
        private var pieceOpacity: [ObjectIdentifier: Float] = [:]
        private var buildingReveals: [BuildingReveal] = []
        private var preparedBatches: [M3DPreparedBuildingBatch] = []
        private var buildingRevealElapsed: Float?
        private var lastBuildingMorph: Float = -1
        private var lastDecorBuildings: Bool?
        private var lastDecorEstimated: Bool?
        private var lastGarageShell: Bool?
        private var lastDecorOpacity: Float = -1
        private struct BuildingReveal {
            let container: Entity
            let delay: Float
            var opacity: Float = 0
        }
        // The wave reaches the circle edge after 3s; each batch fades for 0.55s.
        private let buildingWaveDuration: Float = 3
        private let buildingFadeDuration: Float = 0.55
        private struct Occluder {
            let entity: ModelEntity
            let min: SIMD3<Float>
            let max: SIMD3<Float>
            let terrain: Bool
            var baseOpacity: Float = 1
            var surface: M3DBuildingGeometry.Surface? = nil
            var opacity: Float = 1
            var targetOpacity: Float = 1
            var batch: M3DPreparedBuildingBatch? = nil
            var batchPart: Int = 0
        }
        private var occluders: [Occluder] = []
        private var trackFootprint: M3DBuildingGeometry.TrackIndex?
        private var occlusionElapsed: Float = 1
        private var occlusionDirty = true
        private var hasOcclusionFades = false
        private var lastOcclusionEye: SIMD3<Float>?
        private var lastOcclusionTarget: SIMD3<Float>?



        private struct Piece {
            let entity: Entity
            let layer: String
            let from: Double
            let to: Double
        }
        private struct Annotation {
            let source: CGPoint
            let label: String
            let layer: String
            let view: UILabel
        }

        init(input: CircuitPrototype3DCanvas, environment: M3DEnvironment, groundMap: CircuitPreparedMap, options: M3DOptions) {
            self.input = input; self.environment = environment; self.groundMap = groundMap; self.options = options
            flatYaw = atan2(Float(environment.mapping.matrix[0][1]), Float(environment.mapping.matrix[0][0]))
            yaw = flatYaw; renderedYaw = flatYaw
            renderedPitch = Float.pi/2-0.0001
        }

        func install(_ view: ARView) {
            self.view = view
            originalEnvironmentExponent = view.environment.lighting.intensityExponent
            originalEnvironmentResource = view.environment.lighting.resource
            originalHDRDisabled = view.renderOptions.contains(.disableHDR)
            view.environment.background = .color(.black)
            view.renderOptions.formUnion([.disableMotionBlur,.disableDepthOfField,.disableCameraGrain])
            camera.camera.near = 0.5; camera.camera.far = 15000
            camera.camera.fieldOfViewInDegrees = 48
            camera.camera.fieldOfViewOrientation = .vertical
            root.addChild(camera); root.addChild(decor); root.addChild(overlays); root.addChild(driverRoot)
            root.addChild(sun); root.addChild(skyFill)
            root.addChild(startingGrid.root)
            root.addChild(weatherRenderer.root)
            updateStartingGrid()
            if input.grid != nil { gridOrientationTarget = (startingGrid.initialYaw, 1.05) }
            updateSunlight(force: true)
            view.scene.addAnchor(root)
            let label = UILabel(); label.text = "Préparation du décor 3D…"
            label.font = .systemFont(ofSize: 13); label.textColor = .white
            label.textAlignment = .center; label.numberOfLines = 3
            view.addSubview(label); status = label
            let orbit = UIPanGestureRecognizer(target: self, action: #selector(orbit(_:)))
            orbit.maximumNumberOfTouches = 1; view.addGestureRecognizer(orbit)
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panGesture(_:)))
            pan.minimumNumberOfTouches = 2; pan.maximumNumberOfTouches = 2; view.addGestureRecognizer(pan)
            view.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
            let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
            view.addGestureRecognizer(tap)
            let proxy = DisplayProxy(); proxy.owner = self; self.proxy = proxy
            let link = CADisplayLink(target: proxy, selector: #selector(DisplayProxy.frame(_:)))
            let maximum = Float(UIScreen.main.maximumFramesPerSecond)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60,maximum), maximum: maximum, preferred: min(Float(CIRCUIT_TARGET_FPS),maximum))
            link.add(to: .main, forMode: .common); displayLink = link
            rebuild()
        }

        func update(input: CircuitPrototype3DCanvas, options: M3DOptions) {
            let rebuildNeeded = self.input.geometryRevision != input.geometryRevision || self.options.terrain != options.terrain || self.options.green != options.green
            if (self.input.followedDriver != nil && input.followedDriver == nil)
                || (self.input.focusProgress > 0 && input.focusProgress == 0)
                || (self.input.zoomProgress > 0 && input.zoomProgress == 0) { pan = .zero; zoom = 1; orbitVelocity = .zero }
            let revealAgain = !self.options.buildings && options.buildings
            let entering = !self.input.wantsThreeD && input.wantsThreeD
            if self.input.wantsThreeD && !input.wantsThreeD && sceneReady && morphProgress > 0 {
                reverseCamera = (smoothedTarget,smoothedDistance,renderedPitch,renderedYaw,morphProgress)
                reverseGridFOV = camera.camera.fieldOfViewInDegrees
            }
            let gridLightingChanged = (self.input.grid != nil) != (input.grid != nil)
            let gridRebuilt = self.input.grid?.revision != input.grid?.revision
            let gridChanged = self.input.grid?.revision != input.grid?.revision
                || self.input.grid?.selectedDriver != input.grid?.selectedDriver
            if self.input.grid != nil && input.grid == nil {
                gridCameraReturn = input.wantsThreeD ? (camera.transform,camera.camera.fieldOfViewInDegrees,0) : nil
            }
            self.input = input; self.options = options
            if gridLightingChanged {
                refreshLightingMaterials()
                for stroke in strokeMeshes { stroke.setGridStudio(input.grid != nil) }
            }
            updateStartingGrid()
            if gridChanged {
                pan = .zero; zoom = 1; orbitVelocity = .zero
                if gridRebuilt, input.grid != nil {
                    gridOrientationTarget = (startingGrid.initialYaw, 1.05)
                } else if input.grid == nil { gridOrientationTarget = nil }
            }
            updateSunlight()
            if entering && sceneReady {
                detailPreparedForEntry = false
                // Keep the built GPU scene and restart only its camera morph.
                didNotifyFlat = false; pendingReady = morphTime <= 0; revealElapsed = 0
                if morphTime > 0 { flatHandoffRemaining = 0 }
                reverseCamera = nil
                if morphTime <= 0 {
                    pan = .zero; zoom = 1; yaw = flatYaw; pitch = 0.95
                    restartBuildingReveal()
                }
                orbitVelocity = .zero; isOrbitDragging = false
            }
            if !input.wantsThreeD { orbitVelocity = .zero; isOrbitDragging = false }
            if revealAgain && !rebuildNeeded { restartBuildingReveal() }
            if rebuildNeeded { rebuild() }
        }

        func setActive(_ active: Bool) {
            displayLink?.isPaused = !active
            view?.isHidden = !active
            if !active { lastTimestamp = nil; orbitVelocity = .zero; isOrbitDragging = false }
        }

        func stop() {
            weatherRenderer.stop()
            startingGrid.stop()
            streetTask?.cancel(); streetTask = nil; streetRoot = nil
            solarSkyTask?.cancel(); solarSkyTask = nil
            buildTask?.cancel(); buildTask = nil
            detailTask?.cancel(); detailTask = nil
            displayLink?.invalidate(); displayLink = nil; proxy = nil
            annotations.forEach { $0.view.removeFromSuperview() }; annotations = []
            driverRoot.children.removeAll();drivers=[:];driverAssets=nil;pieces=[]
            sceneReady=false
            preparedBatches=[];occluders=[];buildingReveals=[];strokeMeshes=[];facilitySurfaces=[]
            terrainTiles=[:];refinedParents=[:];refinedContainers=[:]
            surfaceTexture=nil;terrainBaseMaterial=nil
            decor.children.removeAll();overlays.children.removeAll()
            view?.scene.anchors.removeAll(); view = nil
        }

        // Slab intersection against immutable world-space bounds. Re-evaluate
        // at 10Hz; opacity eases each frame, with no geometry rebuilding.
        private func segmentInterval(from origin: SIMD3<Float>,to target: SIMD3<Float>,
                                     min lo: SIMD3<Float>,max hi: SIMD3<Float>) -> (Float,Float)? {
            let d = target-origin
            var enter: Float = 0, leave: Float = 0.99999
            for axis in 0..<3 {
                if abs(d[axis]) < 0.00001 {
                    if origin[axis] < lo[axis] || origin[axis] > hi[axis] { return nil }
                } else {
                    let a=(lo[axis]-origin[axis])/d[axis], b=(hi[axis]-origin[axis])/d[axis]
                    enter=max(enter,min(a,b)); leave=min(leave,max(a,b))
                    if enter > leave { return nil }
                }
            }
            return (enter,leave)
        }

        private func updateOcclusion(camera eye: SIMD3<Float>,target: SIMD3<Float>?,dt: Float) {
            occlusionElapsed += dt
            let focusChanged = (target == nil) != (lastOcclusionTarget == nil)
            let rayMoved: Bool
            if let target, let previous = lastOcclusionTarget, let previousEye = lastOcclusionEye {
                rayMoved = simd_length_squared(target-previous)>0.0001 || simd_length_squared(eye-previousEye)>0.0001
            } else { rayMoved = target != nil }
            if occlusionElapsed >= 0.1 && (occlusionDirty || focusChanged || rayMoved) {
                occlusionElapsed = 0
                occlusionDirty = false; lastOcclusionEye = eye; lastOcclusionTarget = target
                for i in occluders.indices {
                    let item=occluders[i]
                    var desired = item.baseOpacity
                    if let target {
                        // No halo and no inflated box. Only a real intersection
                        // between the camera and the selected driver hides a building.
                        if let (a,b)=segmentInterval(from: eye,to: target,min: item.min,max: item.max) {
                            if !item.terrain {
                                if item.surface?.intersects(from: eye,to: target) == true { desired=0 }
                            } else if options.terrain {
                                let d=target-eye
                                for j in 0...16 {
                                    let t=a+(b-a)*Float(j)/16,q=eye+d*t
                                    if simd_length(SIMD2(q.x-target.x,q.z-target.z)) < 2 { continue }
                                    if q.y < self.environment.terrain.height(east: q.x,north: -q.z) { desired=0;break }
                                }
                            }
                        }
                    }
                    occluders[i].targetOpacity=desired
                    if abs(occluders[i].opacity-desired)>0 { hasOcclusionFades = true }
                }
            }
            // No per-building opacity scan at display refresh once all values
            // have settled. A new target or new geometry wakes the scan again.
            guard hasOcclusionFades else { return }
            hasOcclusionFades = false
            let ease=1-exp(-dt*9)
            for i in occluders.indices {
                let old=occluders[i].opacity, desired=occluders[i].targetOpacity
                if old == desired { continue }
                let next=abs(old-desired)<0.008 ? desired : old+(desired-old)*ease
                if next != desired { hasOcclusionFades = true }
                occluders[i].opacity=next
                if let batch=occluders[i].batch { batch.setOpacity(next,part: occluders[i].batchPart) }
                else { occluders[i].entity.components.set(OpacityComponent(opacity: next)) }
            }
            for batch in preparedBatches { batch.commit() }
        }

        private func addBuildingReveal(_ model: ModelEntity,to parent: Entity) {
            lastDecorBuildings = nil
            let container=Entity();container.name=model.name
            container.addChild(model);parent.addChild(container)
            container.components.set(OpacityComponent(opacity: 0))
            let bounds=model.visualBounds(relativeTo: decor),c=(bounds.min+bounds.max)*0.5
            let center=environment.mapBoundary.center
            let radius=max(1,environment.mapBoundary.radiusMeters)
            let distance=simd_length(SIMD2(c.x-center[0],-c.z-center[1]))
            buildingReveals.append(BuildingReveal(container: container,delay: min(1,distance/radius)*buildingWaveDuration))
        }
        private func restartBuildingReveal() {
            buildingRevealElapsed=0
            for i in buildingReveals.indices {
                buildingReveals[i].opacity=0
                buildingReveals[i].container.components.set(OpacityComponent(opacity: 0))
            }
        }
        private func updateBuildingReveal(dt: Float) {
            guard let elapsed=buildingRevealElapsed else { return }
            let next=elapsed+dt
            buildingRevealElapsed=next
            for i in buildingReveals.indices {
                let u=max(0,min(1,(next-buildingReveals[i].delay)/buildingFadeDuration))
                let alpha=u*u*(3-2*u)
                if abs(alpha-buildingReveals[i].opacity)>0.001 || (alpha==1 && buildingReveals[i].opacity<1) {
                    buildingReveals[i].opacity=alpha
                    buildingReveals[i].container.components.set(OpacityComponent(opacity: alpha))
                }
            }
            if next>=buildingWaveDuration+buildingFadeDuration { buildingRevealElapsed=nil }
        }

        private func buildingColor() -> UIColor {
            var r: CGFloat=0,g: CGFloat=0,b: CGFloat=0,a: CGFloat=1
            UIColor(CIRCUIT_MAP_COLORS["building"] ?? Color(white: 0.075)).getRed(&r,green: &g,blue: &b,alpha: &a)
            let gain=Circuit3DBuildingStyle.brightness
            return UIColor(red: min(1,r*gain),green: min(1,g*gain),blue: min(1,b*gain),alpha: 1)
        }
        private func groundMaterial(texture: TextureResource) -> any RealityKit.Material {
            M3DSolarMaterials.surface(texture: texture, solar: usesLitSceneMaterials)
        }

        // Material swaps reuse all meshes, textures, opacity buckets and spatial
        // batches. Toggling the sun never restarts scene geometry preparation.
        private func refreshLightingMaterials() {
            if let texture = surfaceTexture {
                terrainBaseMaterial = groundMaterial(texture: texture)
                for key in Array(terrainTiles.keys) {
                    guard var tile = terrainTiles[key] else { continue }
                    tile.baseModel.materials = [groundMaterial(texture: texture)]
                    if var model = tile.model.model {
                        model.materials = [groundMaterial(texture: tile.detail ?? texture)]
                        tile.model.model = model
                    }
                    terrainTiles[key] = tile
                }
            }
            let buildings = M3DPreparedBuildingBatch.materials(color: buildingColor(), solar: usesLitSceneMaterials)
            for batch in preparedBatches {
                if var model = batch.entity.model {
                    model.materials = batch.entity.name.hasPrefix("garage_")
                        ? Array(repeating: garageMaterial(color: buildingColor()),count: M3DPreparedBuildingBatch.opacitySteps+1) : buildings
                    batch.entity.model = model
                }
            }
            for (entity, color) in facilitySurfaces {
                if var model = entity.model {
                    model.materials = [entity.name == "fia_garage" ? garageMaterial(color: color)
                        : M3DSolarMaterials.surface(color: color, solar: usesLitSceneMaterials)]
                    entity.model = model
                }
            }
        }

        private func prepareStreetLighting() {
            guard M3DStreetLightStyle.enabled, streetRoot == nil, streetTask == nil, !streetFailed else { return }
            // Snapshot only road centre lines, not filled road polygons, paths,
            // waterways or the FIA racing line. No new HTTP request is needed.
            let roads = groundMap.shapes.compactMap { shape -> M3DStreetLightGeometry.Road? in
                guard shape.category == "road", !shape.filled else { return nil }
                return .init(path: shape.path.cgPath)
            }
            let environment = environment, relief = options.terrain, generation = buildGeneration
            streetTask = Task { @MainActor [weak self] in
                let started = CACurrentMediaTime()
                let worker = Task.detached(priority: .utility) {
                    try M3DStreetLightGeometry.build(roads: roads, environment: environment, relief: relief)
                }
                do {
                    let geometry = try await withTaskCancellationHandler(operation: { try await worker.value },
                        onCancel: { worker.cancel() })
                    try Task.checkCancellation()
                    guard let self, self.buildGeneration == generation else { return }
                    let container = try await M3DStreetLighting.make(geometry, sortGroup: self.sceneSort)
                    try Task.checkCancellation()
                    guard self.buildGeneration == generation else { return }
                    M3DStreetLighting.setIntensity(0, on: container)
                    container.isEnabled = false
                    self.streetRoot = container
                    self.streetOpacity = 0
                    self.streetIntensityBucket = 0
                    self.decor.addChild(container)
                    self.streetTask = nil
                    NSLog("[Circuit3D][street-additive-v2] roads=%d lamps=%d batches=%d draws=%d spacing=10m build=%.2fs nativeLights=0",
                          roads.count, geometry.count, geometry.batches.count, geometry.batches.count*2,
                          CACurrentMediaTime()-started)
                } catch {
                    guard let self, self.buildGeneration == generation else { return }
                    self.streetTask = nil
                    if !(error is CancellationError) {
                        self.streetFailed = true
                        NSLog("[Circuit3D][street-additive-v2] failed: %@",error.localizedDescription)
                    }
                }
            }
        }

        private func updateStreetLighting(dt: Float) {
            let target: Float = M3DStreetLightStyle.enabled && usesSolarMaterials
                ? streetStrength * morphProgress : 0
            if target > 0.01 { prepareStreetLighting() }
            guard let streetRoot else { return }
            let next = streetOpacity + (target-streetOpacity)*(1-exp(-dt*4))
            if abs(next-streetOpacity) > 0.0005 || (target == 0 && streetOpacity > 0) {
                streetOpacity = abs(next-target) < 0.001 ? target : next
                // Alpha is deliberately ignored by additive blending. Fade
                // the emitted RGB instead, without rebuilding meshes/textures.
                let bucket = min(64,max(0,Int((streetOpacity*64).rounded())))
                if bucket != streetIntensityBucket {
                    streetIntensityBucket = bucket
                    M3DStreetLighting.setIntensity(Float(bucket)/64, on: streetRoot)
                }
                streetRoot.isEnabled = bucket > 0
            }
        }

        private func prepareSolarSky() {
            guard solarSkyResource == nil, solarSkyTask == nil, !solarSkyFailed else { return }
            solarSkyTask = Task { @MainActor [weak self] in
                do {
                    let resource = try await M3DSolarSky.resource()
                    guard !Task.isCancelled, let self, self.view != nil else { return }
                    self.solarSkyResource = resource
                    self.solarSkyTask = nil
                    self.updateSunlight(force: true)
                } catch {
                    guard !Task.isCancelled, let self else { return }
                    self.solarSkyTask = nil
                    self.solarSkyFailed = true
                    NSLog("[Circuit3D][solar-atmosphere-v6] sky failed: %@", error.localizedDescription)
                }
            }
        }

        private func updateSunlight(force: Bool = false) {
            // Read the live observable clock on each display tick. The Canvas
            // is Animatable and may retain a presentation copy of value inputs.
            let physical = usesSolarMaterials
            let materialChange = lastPhysicalLighting != physical
            if materialChange {
                lastPhysicalLighting = physical
                lastSolarInstant = nil
                // PBR light values require the HDR/tone-mapping pipeline.
                // Keep diffuse environment illumination: suppressing it makes
                // shadowed facades black, even while the sun is above the horizon.
                if let view {
                    if !physical {
                        view.environment.lighting.resource = originalEnvironmentResource
                        view.environment.lighting.intensityExponent = originalEnvironmentExponent
                    }
                    if physical { view.renderOptions.remove(.disableHDR) }
                    else if originalHDRDisabled { view.renderOptions.insert(.disableHDR) }
                    else { view.renderOptions.remove(.disableHDR) }
                }
                refreshLightingMaterials()
            }
            let now = CACurrentMediaTime()
            let overrideChanged = input.solarClock.overrideDate != lastSolarOverride
            let editingEnded = wasSolarTimeEditing && !input.solarClock.isEditing
            let pollInterval: CFTimeInterval = input.solarClock.isEditing ? 1.0/12.0 : 1
            guard force || materialChange || editingEnded || (overrideChanged && !input.solarClock.isEditing)
                || now - lastLightingPoll >= pollInterval else { return }
            lastLightingPoll = now
            lastSolarOverride = input.solarClock.overrideDate
            wasSolarTimeEditing = input.solarClock.isEditing
            guard physical, let location = input.solarLocation else {
                guard force || materialChange else { return }
                if skyFill.parent == nil { root.addChild(skyFill) }
                sun.isEnabled = true; sun.shadow = nil; skyFill.isEnabled = true
                sun.light.color = .white; sun.light.intensity = 2200
                sun.look(at: .zero, from: SIMD3<Float>(-1000,2000,1000), relativeTo: nil)
                skyFill.light.color = .white; skyFill.light.intensity = 800; skyFill.shadow = nil
                skyFill.look(at: .zero, from: SIMD3<Float>(1000,500,-1000), relativeTo: nil)
                captureGridAmbientBaseline()
                return
            }
            prepareSolarSky()
            let date = input.sceneInstant
            let instant = date.timeIntervalSince1970
            // Fit the camera-to-map envelope instead of multiplying the whole
            // camera distance by 2.4, which wastes shadow-map precision.
            let distance = min(16000, max(750, smoothedDistance + environment.mapBoundary.radiusMeters))
            if !force, !materialChange, !overrideChanged, !editingEnded, let previous = lastSolarInstant,
               abs(instant - previous) < 10, abs(distance - lastShadowDistance) < 150 { return }
            lastSolarInstant = instant
            let position = M3DSolarPosition.calculate(at: date, location: location)
            // Scene axes: x=east, y=up, z=south. The light's -Z axis points
            // FROM the sun towards the scene; its rays stay exactly parallel.
            let altitude = position.altitudeDegrees
            let apparent = M3DSolarAtmosphere.apparentAltitude(altitude)
            let illumination = M3DSolarIllumination(up: position.up)
            streetStrength = M3DSolarAtmosphere.streetStrength(altitude: altitude)
            let apparentUp = max(0, sin(apparent * Double.pi/180))
            let directLux = Float(32000 * sqrt(apparentUp))
            // Stylised atmospheric afterglow, not a second astronomical sun.
            // Below the apparent horizon this warm fill does NOT cast shadows.
            let afterglow = Float(900 * M3DSolarAtmosphere.smooth(-6,0,altitude)
                * (1-M3DSolarAtmosphere.smooth(0,8,altitude)))
            let castsSolarShadow = apparent > 0
            let lightAltitude = (castsSolarShadow ? apparent : 2) * Double.pi/180
            let azimuth = position.azimuthDegrees * Double.pi/180
            let toSun = SIMD3<Float>(Float(sin(azimuth)*cos(lightAltitude)),
                Float(sin(lightAltitude)),Float(-cos(azimuth)*cos(lightAltitude)))
            sun.orientation = simd_quatf(from: SIMD3<Float>(0,0,-1), to: -toSun)
            sun.isEnabled = directLux+afterglow > 0
            // Start the warm transition while the scene is still fully lit.
            let neutral = M3DSolarAtmosphere.smooth(1,45,altitude)
            let lightColor = UIColor(red: 1, green: CGFloat(0.32 + 0.66 * neutral),
                                     blue: CGFloat(0.06 + 0.90 * neutral), alpha: 1)
            sun.components.set(DirectionalLightComponent(color: lightColor,
                intensity: directLux+afterglow, isRealWorldProxy: false))
            if let view {
                view.environment.lighting.resource = solarSkyResource
                view.environment.lighting.intensityExponent = illumination.skyExponent
            }
            // Changing orientation is sufficient; do not recreate the shadow
            // component at each slider step when its projection is unchanged.
            if !sun.isEnabled || !castsSolarShadow { sun.shadow = nil }
            else if sun.shadow == nil || abs(distance - lastShadowDistance) >= 150 {
                sun.shadow = .init(maximumDistance: distance, depthBias: 1.0)
                lastShadowDistance = distance
            }
            // The environment supplies diffuse ambient light. Only the sun
            // casts directional shadows; no second directional light is added.
            skyFill.isEnabled = false
            skyFill.removeFromParent()
            captureGridAmbientBaseline()
            if force || materialChange || editingEnded || (overrideChanged && !input.solarClock.isEditing) || now - lastSolarDiagnostic >= 60 {
                lastSolarDiagnostic = now
                NSLog("[Circuit3D][solar-atmosphere-v6] altitude=%.1f azimuth=%.1f sunLux=%.0f ambient=%.2f HDR=%@ groundTexture=%@ terrainTiles=%d sky=%@ date=%@",
                      position.altitudeDegrees, position.azimuthDegrees,
                      Double(sun.light.intensity), Double(view?.environment.lighting.intensityExponent ?? originalEnvironmentExponent),
                      view?.renderOptions.contains(.disableHDR) == true ? "off" : "on",
                      surfaceTexture == nil ? "missing" : "ready", terrainTiles.count,
                      solarSkyResource == nil ? "preparing" : "explicit",
                      ISO8601DateFormatter().string(from: date))
            }

        }
        private func captureGridAmbientBaseline() {
            gridBaseSun = sun.light.intensity; gridBaseFill = skyFill.light.intensity
            gridBaseEnvironment = view?.environment.lighting.intensityExponent ?? originalEnvironmentExponent
            applyGridAmbient()
        }
        private func applyGridAmbient() {
            let direct = 1-gridMood
            sun.light.intensity = gridBaseSun*direct
            skyFill.light.intensity = gridBaseFill*direct
            view?.environment.lighting.intensityExponent = gridBaseEnvironment-8*gridMood
        }
        private func updateGridAmbient(dt: Float) {
            let target: Float = input.grid != nil && input.wantsThreeD && morphProgress > 0.98
                ? startingGrid.studioWeight : 0
            gridMood += (target-gridMood)*(1-exp(-dt*5))
            if gridMood < 0.0001 { gridMood = 0 }
            applyGridAmbient()
        }
        private func garageMaterial(color: UIColor) -> any RealityKit.Material {
            let base = M3DSolarMaterials.surface(color: color,solar: usesLitSceneMaterials)
            // Same ordered transparent pass as the ribbon, but opacity is ONE.
            // This makes the garage occlude the depth-independent track paint.
            if var material = base as? PhysicallyBasedMaterial {
                material.blending = .transparent(opacity: .init(floatLiteral: 1))
                material.readsDepth = true; material.writesDepth = true
                material.faceCulling = .none
                return material
            }
            if var material = base as? UnlitMaterial {
                material.blending = .transparent(opacity: .init(floatLiteral: 1))
                material.readsDepth = true; material.writesDepth = true
                material.faceCulling = .none
                return material
            }
            return base
        }

        private func color(_ hex: String) -> UIColor {
            var value: UInt64 = 0; Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&value)
            return UIColor(red: CGFloat((value >> 16) & 255)/255, green: CGFloat((value >> 8) & 255)/255, blue: CGFloat(value & 255)/255, alpha: 1)
        }
        private func world(_ point: CGPoint, lift: Float = 0) -> SIMD3<Float> {
            environment.world(point, relief: options.terrain, lift: lift)
        }

        private func updateStartingGrid() {
            startingGrid.update(input.grid, circuit: input.circuit, points: input.trackPoints,
                environment: environment, terrain: options.terrain, sortGroup: sceneSort,
                failure: input.onGridFailure, ready: input.onGridReady)
        }

        private func rebuild() {
            streetTask?.cancel(); streetTask = nil
            streetRoot = nil; streetOpacity = 0; streetIntensityBucket = -1; streetFailed = false
            buildTask?.cancel()
            detailTask?.cancel(); detailTask = nil
            terrainTiles = [:]; refinedParents = [:]; refinedContainers = [:]; terrainBaseMaterial = nil
            detailLastAttempt = 0; detailPreparedForEntry = false; detailClock = 0
            let generation = UUID(); buildGeneration = generation
            geometryRevision = input.geometryRevision
            let snapshot = input, options = options
            sourceBounds = snapshot.trackPoints.reduce(CGRect.null) { $0.union(CGRect(origin: $1,size: CGSize(width: 0.001,height: 0.001))) }
            sceneReady = false; revealElapsed = 0; morphTime = 0; morphProgress = 0; elevationProgress = 0.000001
            strokeMeshes = []; flatHandoffRemaining = 0
            pendingReady = false; snapshotInFlight = false; didNotifyFlat = !input.wantsThreeD
            renderedPitch = Float.pi/2-0.0001; isCameraInitialized = false
            annotations.forEach { $0.view.removeFromSuperview() }; annotations = []
            pieces = []; pieceOpacity = [:]; occluders = []
            occlusionDirty = true; hasOcclusionFades = false
            lastOcclusionEye = nil; lastOcclusionTarget = nil; occlusionElapsed = 1
            preparedBatches = []; buildingReveals = []; buildingRevealElapsed = nil; lastBuildingMorph = -1
            facilitySurfaces = []; lastPhysicalLighting = nil
            lastDecorBuildings = nil; lastDecorEstimated = nil; lastGarageShell = nil; lastDecorOpacity = -1
            decor.children.removeAll(); overlays.children.removeAll()
            driverRoot.children.removeAll();drivers=[:]
            status?.text = "Préparation du décor 3D…"; status?.isHidden = false
            buildTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let preparationStarted=CACurrentMediaTime()
                defer { CircuitPerformanceDiagnostics.shared.log("SCENE_PREPARE revision=ground-strokes-v1 seconds=\(String(format: "%.2f",CACurrentMediaTime()-preparationStarted)) batches=\(preparedBatches.count) terrainTiles=\(terrainTiles.count)") }
                do {
                    if driverAssets == nil {
                        let assets=try await M3DDriverAssets.make()
                        try Task.checkCancellation();guard buildGeneration == generation else { return }
                        driverAssets=assets
                    }
                    try Task.checkCancellation();guard buildGeneration == generation else { return }
                    let sourceCamera=snapshot.hitMap.snapshot()
                    let sourceScale=sourceCamera.sourceToScreen.map { hypot($0.a,$0.b) } ?? 0
                    let metresPerUnit=hypot(Float(environment.mapping.matrix[0][0]),Float(environment.mapping.matrix[0][1]))
                    let halfWidth: Float = sourceScale>0.000001
                        ? Float(sourceCamera.sourceWidths?.track ?? 5)*metresPerUnit/Float(sourceScale)/2 : 5
                    let trackPoints=snapshot.trackPoints.map { environment.world($0,relief: false) }
                    let footprint=await Task.detached(priority: .utility) {
                        M3DBuildingGeometry.TrackIndex(points: trackPoints,halfWidth: halfWidth)
                    }.value
                    try Task.checkCancellation(); guard buildGeneration == generation else { return }
                    trackFootprint=footprint
                    if surfaceTexture == nil || surfaceShowsGreen != options.green {
                        let paint = CircuitTerrainPaint.snapshot(map: groundMap,mapping: environment.mapping,
                            boundary: environment.mapBoundary,showsGreen: options.green)
                        let drawing = Task.detached(priority: .utility) { try CircuitTerrainPaint.draw(paint) }
                        let image = try await withTaskCancellationHandler {
                            try await drawing.value
                        } onCancel: { drawing.cancel() }
                        try Task.checkCancellation(); guard buildGeneration == generation else { return }
                        surfaceTexture = try TextureResource.generate(from: image,withName: "circuit-ground-\(UUID().uuidString)",options: .init(semantic: .color))
                        surfaceShowsGreen = options.green
                    }
                    guard let surfaceTexture else { throw URLError(.cannotDecodeContentData) }
                    let surfaceMaterial = groundMaterial(texture: surfaceTexture)
                    terrainBaseMaterial=surfaceMaterial
                    let boundary=environment.mapBoundary,terrain=environment.terrain,relief=options.terrain
                    let groundWorker=Task.detached(priority: .utility) {
                        try M3DTerrainSurface.keys(boundary: boundary,terrain: terrain).compactMap {
                            try M3DTerrainSurface.build($0,boundary: boundary,terrain: terrain,relief: relief)
                        }
                    }
                    let ground=try await withTaskCancellationHandler(operation: { try await groundWorker.value },onCancel: { groundWorker.cancel() })
                    try Task.checkCancellation(); guard buildGeneration == generation else { return }
                    let r=Double(boundary.radiusMeters),c=boundary.center
                    let covers=Double(c[0])-r>=terrain.x0 && Double(c[0])+r<=terrain.x0+Double(terrain.columns-1)*terrain.step
                        && Double(c[1])-r>=terrain.north0 && Double(c[1])+r<=terrain.north0+Double(terrain.rows-1)*terrain.step
                    CircuitPerformanceDiagnostics.shared.log("TERRAIN revision=ground-strokes-v1 tiles=\(ground.count) triangles=\(ground.reduce(0) { $0+$1.indices.count/3 }) demStep=\(terrain.step) demCoversMap=\(covers)")
                    for tile in ground {
                        let model=try await makeTerrainTile(tile,material: surfaceMaterial)
                        try Task.checkCancellation(); guard buildGeneration == generation else { return }
                        decor.addChild(model)
                        terrainTiles[tile.key]=TerrainTile(model: model,baseModel: model.model!,geometry: tile.key.span == M3DTerrainSurface.detailCells ? tile : nil)
                        occluders.append(Occluder(entity: model,min: tile.minimum,max: tile.maximum,terrain: true))
                        occlusionDirty = true
                    }
                    let materials=M3DPreparedBuildingBatch.materials(color: buildingColor(), solar: usesLitSceneMaterials)
                    for batch in environment.preparedBuildings ?? [] {
                        try Task.checkCancellation()
                        let isGarage = batch.name.hasPrefix("garage_")
                        let batchMaterials: [any RealityKit.Material] = isGarage
                            ? Array(repeating: garageMaterial(color: buildingColor()),count: M3DPreparedBuildingBatch.opacitySteps+1) : materials
                        let built=try await M3DPreparedBuildingBatch.make(batch,environment: environment,
                            relief: options.terrain,materials: batchMaterials,forceOpaque: isGarage)
                        try Task.checkCancellation();guard buildGeneration == generation else { return }
                        preparedBatches.append(built)
                        built.entity.components.set(ModelSortGroupComponent(group: sceneSort,
                            order: isGarage ? 110 : (batch.onTrack ? trackBuildingOrder : 5)))
                        addBuildingReveal(built.entity,to: decor)
                        if !batch.name.hasPrefix("garage_") {
                            for (index,part) in batch.parts.enumerated() {
                                var lo=SIMD3<Float>(part.minimum[0],part.minimum[1],part.minimum[2])
                                var hi=SIMD3<Float>(part.maximum[0],part.maximum[1],part.maximum[2])
                                if !options.terrain {
                                    let points=batch.indices[part.offset..<(part.offset+part.count)].map { built.positions[Int($0)] }
                                    lo=points.reduce(points[0]) { simd_min($0,$1) };hi=points.reduce(points[0]) { simd_max($0,$1) }
                                }
                                let surface=M3DBuildingGeometry.Surface(positions: built.positions,normals: [],
                                    indices: Array(batch.indices[part.offset..<(part.offset+part.count)]),
                                    minimum: lo,maximum: hi,onTrack: batch.onTrack)
                                let base: Float=batch.onTrack ? Circuit3DBuildingStyle.trackOpacity : 1
                                occluders.append(Occluder(entity: built.entity,min: lo,max: hi,terrain: false,
                                    baseOpacity: base,surface: surface,opacity: base,targetOpacity: base,batch: built,batchPart: index))
                            }
                            occlusionDirty=true
                        }
                        await Task.yield()
                    }
                    // The original vector paint is shared by all terrain chunks.
                    // Session overlays stay separate and retain their progress.
                    try await addLine(snapshot.trackPoints,color: UIColor(CircuitDrawingStyle.trackColor),layer: "track",generation: generation,lift: 0.45)
                    try await addLine(snapshot.pitLanePoints,color: UIColor(CircuitDrawingStyle.pitColor),layer: "pit",generation: generation)
                    for sector in snapshot.sectorGeometries {
                        let sectorColor: UIColor = sector.name == "S1" ? UIColor(Color.red) : sector.name == "S2" ? UIColor(Color.yellow) : UIColor(Color.blue)
                        try await addLine(sector.points,color: sectorColor,layer: "sectors",generation: generation)
                    }
                    for zone in snapshot.straightModeGeometries {
                        try await addLine(zone.points,color: UIColor(zone.kind == .normal ? Color.red : Color.blue),layer: "straight",generation: generation,normals: zone.outsideNormals)
                    }
                    if let m = snapshot.controlLineGeometry { addAnnotation(m,layer: "control") }
                    for m in snapshot.cornerGeometries { addAnnotation(m,layer: "corners") }
                    if let m = snapshot.speedTrapGeometry { addAnnotation(m,layer: "speed") }
                    for m in snapshot.overtakeGeometries { addAnnotation(m,layer: "overtake") }
                    let garagePolygons = (snapshot.pitFacilities?.garageSegments ?? []).compactMap { segment -> [[Double]]? in
                        guard let polygon = segment.geometry?.polygon,polygon.count>2 else { return nil }
                        return polygon
                    }
                    if !garagePolygons.isEmpty {
                        for polygon in garagePolygons {
                            try await addFacility(polygon,color: buildingColor(),height: 5,layer: "garages",generation: generation)
                        }
                    } else if let polygon = snapshot.pitFacilities?.f1Garages?.geometry.polygon,polygon.count>2 {
                        try await addFacility(polygon,color: buildingColor(),height: 5,layer: "garages",generation: generation)
                    }
                    // One light label per contiguous team allocation, not per cell.
                    var runs: [(name: String, centers: [CGPoint], numbers: [Int])] = []
                    for segment in (snapshot.pitFacilities?.garageSegments ?? []).sorted(by: { ($0.number ?? 0) < ($1.number ?? 0) }) {
                        guard let center = segment.geometry?.center else { continue }
                        let name = segment.occupant?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        guard !name.isEmpty else { continue }
                        if let last = runs.indices.last, runs[last].name == name {
                            runs[last].centers.append(CGPoint(x: center.x,y: center.y))
                            if let number = segment.number { runs[last].numbers.append(number) }
                        } else { runs.append((name,[CGPoint(x: center.x,y: center.y)],segment.number.map { [$0] } ?? [])) }
                    }
                    for run in runs {
                        let center = run.centers.reduce(CGPoint.zero) { CGPoint(x: $0.x+$1.x,y: $0.y+$1.y) }
                        let position = CGPoint(x: center.x/CGFloat(run.centers.count),y: center.y/CGFloat(run.centers.count))
                        let range: String
                        if let first = run.numbers.min(), let last = run.numbers.max() { range = first == last ? "\(first)" : "\(first)–\(last)" }
                        else { range = "" }
                        addLabel(source: position,label: range.isEmpty ? run.name : "\(run.name) · \(range)",layer: "garageLabels")
                    }
                    for zone in snapshot.pitFacilities?.pitstopZones ?? [] {
                        guard let polygon = zone.geometry?.polygon, polygon.count > 2 else { continue }
                        let team = TeamNameHelper.normalized(zone.team)
                        let hex = snapshot.teamColoursHex[team] ?? TeamNameHelper.defaultColoursHex[team] ?? "AAAAAA"
                        try await addFacility(polygon,color: color(hex),height: 0.25,layer: "pitstops",generation: generation)
                    }
                    try Task.checkCancellation(); guard buildGeneration == generation else { return }
                    restartBuildingReveal()
                    status?.isHidden = true
                    sceneReady = true; revealElapsed = 0; pendingReady = true
                    didNotifyFlat = !input.wantsThreeD
                } catch is CancellationError {} catch {
                    if buildGeneration == generation { status?.text = "Décor 3D : \(error.localizedDescription)"; input.onSceneFailure(error.localizedDescription) }
                }
            }
        }

        private func addLine(_ points: [CGPoint],color: UIColor,layer: String,
                             generation: UUID,lift: Float = 0.6,normals: [CGVector]? = nil) async throws {
            guard points.count > 1 else { return }
            let stroke = try await M3DGroundStroke.make(points: points,environment: environment,
                relief: options.terrain,color: color,layer: layer,lift: lift,normals: normals)
            try Task.checkCancellation(); guard buildGeneration == generation else { return }
            let order: Int32 = layer == "pit" ? 10 : layer == "track" ? 20 : layer == "sectors" ? 30 : 40
            stroke.entity.components.set(ModelSortGroupComponent(group: sceneSort,order: order))
            stroke.entity.components.set(DynamicLightShadowComponent(castsShadow: false))
            stroke.setGridStudio(input.grid != nil)
            overlays.addChild(stroke.entity); strokeMeshes.append(stroke)
            pieces.append(Piece(entity: stroke.entity,layer: layer,from: 0,to: 1))
        }
        private func updateStrokeWidths() {
            guard let view else { return }
            let snapshot=input.hitMap.snapshot()
            let widths=snapshot.sourceWidths ?? CircuitDrawingStyle.widths(magnification: 1)
            // Canvas widths are UI points AFTER its source-to-screen transform.
            // Undo that transform once to recover a geographic width. Applying
            // the same pixel width separately at every 3D point inflated bends
            // and erased the perspective relationship between near/far sections.
            let m=environment.mapping.matrix
            let metresPerUnit=Float(hypot(m[0][0],m[0][1]))
            let sourceScale=snapshot.sourceToScreen.map { Float(hypot($0.a,$0.b)) } ?? 0
            let focal=Float(view.bounds.height)/(2*tan(24*Float.pi/180))
            let metresPerPoint=sourceScale>0.000001 ? metresPerUnit/sourceScale : max(1,smoothedDistance)/max(1,focal)
            let fringe=max(0.0001,smoothedDistance/max(1,focal))
            for stroke in strokeMeshes {
                let width: CGFloat
                switch stroke.layer {
                case "track": width=widths.track
                case "pit": width=widths.pit
                case "sectors": width=widths.sector
                default: width=widths.straight
                }
                stroke.update(widthMeters: Float(width)*metresPerPoint,fringeMeters: fringe,
                    offsetMeters: 13*metresPerPoint)
            }
        }

        private func makeTerrainTile(_ tile: M3DTerrainSurface.Tile,material: any RealityKit.Material) async throws -> ModelEntity {
            var descriptor=MeshDescriptor(name: "heightfield-\(tile.key.x)-\(tile.key.y)-\(tile.key.span)-\(UUID().uuidString)")
            descriptor.positions=MeshBuffers.Positions(tile.positions)
            let normals = await Task.detached(priority: .utility) {
                M3DSolarMaterials.normals(positions: tile.positions, indices: tile.indices)
            }.value
            try Task.checkCancellation()
            descriptor.normals=MeshBuffers.Normals(normals)
            descriptor.textureCoordinates=MeshBuffers.TextureCoordinates(tile.uv)
            descriptor.primitives = .triangles(tile.indices)
            let mesh=try await MeshResource(from: [descriptor])
            let model=ModelEntity(mesh: mesh,materials: [material])
            model.name="heightfield_\(tile.key.x)_\(tile.key.y)_\(tile.key.span)"
            model.components.set(ModelSortGroupComponent(group: sceneSort,order: 0))
            return model
        }

        // Split a coarse tile into identical native cells, then commit the switch
        // atomically: the parent and its children are never drawn together.
        private func refineTerrain(_ parent: M3DTerrainSurface.Key,generation: UUID) async throws {
            guard refinedParents[parent] == nil,let coarse=terrainTiles[parent],let material=terrainBaseMaterial else { return }
            let terrain=environment.terrain,boundary=environment.mapBoundary,relief=options.terrain
            let worker=Task.detached(priority: .utility) {
                try M3DTerrainSurface.children(parent).compactMap {
                    try M3DTerrainSurface.build($0,boundary: boundary,terrain: terrain,relief: relief)
                }
            }
            let tiles=try await withTaskCancellationHandler(operation: { try await worker.value },onCancel: { worker.cancel() })
            var ready: [(M3DTerrainSurface.Tile,ModelEntity)]=[]
            for tile in tiles {
                let model=try await makeTerrainTile(tile,material: material)
                try Task.checkCancellation(); guard buildGeneration == generation else { throw CancellationError() }
                ready.append((tile,model))
            }
            guard !ready.isEmpty else { return }
            // No await between hiding the parent and attaching its replacements.
            let inherited=occluders.first(where: { $0.entity === coarse.model })?.opacity ?? 1
            let container=Entity();container.name="heightfield_refined"
            for (_,model) in ready {
                model.components.set(OpacityComponent(opacity: inherited));container.addChild(model)
            }
            coarse.model.isEnabled=false
            decor.addChild(container);refinedContainers[parent]=container
            for (tile,model) in ready {
                terrainTiles[tile.key]=TerrainTile(model: model,baseModel: model.model!,geometry: tile.key.span == M3DTerrainSurface.detailCells ? tile : nil)
                occluders.append(Occluder(entity: model,min: tile.minimum,max: tile.maximum,terrain: true,
                    opacity: inherited,targetOpacity: inherited))
                occlusionDirty = true
            }
            refinedParents[parent]=ready.map { $0.0.key }
        }

        private func updateGroundDetail(dt: Float) {
            if pendingReady && detailPreparedForEntry { return }
            guard (morphProgress > 0.999 || pendingReady), input.wantsThreeD, smoothedDistance < 1400,
                  detailTask == nil, CACurrentMediaTime()-detailLastAttempt > 0.45 else { return }
            let terrain=environment.terrain,span=M3DTerrainSurface.detailCells
            let x=Int(floor(((Double(smoothedTarget.x)-terrain.x0)/terrain.step)/Double(span)))*span
            let y=Int(floor(((Double(-smoothedTarget.z)-terrain.north0)/terrain.step)/Double(span)))*span
            let center=SIMD2<Double>(Double(smoothedTarget.x),Double(-smoothedTarget.z))
            let nearby = (-1...1).flatMap { dy in (-1...1).map { dx in
                M3DTerrainSurface.Key(x: x+dx*span,y: y+dy*span,span: span)
            }}.filter { terrainTiles[$0.parent] != nil && (refinedParents[$0.parent] == nil || terrainTiles[$0] != nil) }.sorted { a,b in
                let A=M3DTerrainSurface.bounds(a,terrain: terrain),B=M3DTerrainSurface.bounds(b,terrain: terrain)
                return simd_length_squared(SIMD2<Double>(Double(A.midX),Double(A.midY))-center)<simd_length_squared(SIMD2<Double>(Double(B.midX),Double(B.midY))-center)
            }
            let wanted=Array(nearby.prefix(4))
            for key in wanted where terrainTiles[key]?.detail != nil {
                detailClock+=1;terrainTiles[key]?.used=detailClock
            }
            guard let key=wanted.first(where: { terrainTiles[$0]?.detail == nil }) else { return }
            detailLastAttempt=CACurrentMediaTime()
            let rect=M3DTerrainSurface.bounds(key,terrain: terrain)
            let boundary=M3DEnvironment.Boundary(center: [Float(rect.midX),Float(rect.midY)],radiusMeters: Float(rect.width/2))
            let paint=CircuitTerrainPaint.snapshot(map: groundMap,mapping: environment.mapping,
                boundary: boundary,showsGreen: options.green,pixelSize: 2048)
            let generation=buildGeneration
            detailTask=Task { @MainActor [weak self] in
                guard let self else { return }
                defer { if buildGeneration == generation { detailTask=nil } }
                do {
                    try await refineTerrain(key.parent,generation: generation)
                    try Task.checkCancellation();guard buildGeneration == generation else { return }
                    guard let tile=terrainTiles[key],let geometry=tile.geometry else { detailPreparedForEntry=true;return }
                    let worker=Task.detached(priority: .utility) { try CircuitTerrainPaint.draw(paint) }
                    let image=try await withTaskCancellationHandler(operation: { try await worker.value },onCancel: { worker.cancel() })
                    try Task.checkCancellation();guard buildGeneration == generation else { return }
                    let texture=try TextureResource.generate(from: image,withName: "circuit-detail-\(UUID().uuidString)",options: .init(semantic: .color))
                    let detailNormals = await Task.detached(priority: .utility) {
                        M3DSolarMaterials.normals(positions: geometry.positions, indices: geometry.indices)
                    }.value
                    try Task.checkCancellation()
                    // Bake local UVs into this small mesh. Do not transform
                    // the material's global UV channel or reuse its mesh at eviction.
                    var descriptor=MeshDescriptor(name: "terrain-detail-\(UUID().uuidString)")
                    descriptor.positions=MeshBuffers.Positions(geometry.positions)
                    descriptor.normals=MeshBuffers.Normals(detailNormals)
                    descriptor.primitives = .triangles(geometry.indices)
                    descriptor.textureCoordinates=MeshBuffers.TextureCoordinates(geometry.positions.map {
                        CircuitTerrainPaint.uv(east: $0.x,north: -$0.z,boundary: boundary)
                    })
                    let mesh=try await MeshResource(from: [descriptor])
                    try Task.checkCancellation();guard buildGeneration == generation else { return }
                    tile.model.model=ModelComponent(mesh: mesh,materials: [groundMaterial(texture: texture)])
                    detailClock+=1;terrainTiles[key]?.detail=texture;terrainTiles[key]?.used=detailClock
                    detailPreparedForEntry=true;detailLastAttempt=CACurrentMediaTime()
                    trimTerrainDetail(keeping: Set(wanted))
                } catch is CancellationError { }
                catch { detailPreparedForEntry=true;NSLog("[Circuit3D] Terrain detail: %@",error.localizedDescription) }
            }
        }

        private func trimTerrainDetail(keeping wanted: Set<M3DTerrainSurface.Key>) {
            var detailed=terrainTiles.filter { $0.value.detail != nil }.sorted { $0.value.used<$1.value.used }
            while detailed.count>4 {
                let i=detailed.firstIndex(where: { !wanted.contains($0.key) }) ?? 0
                let old=detailed.remove(at: i).key
                if let tile=terrainTiles[old] { tile.model.model=tile.baseModel }
                terrainTiles[old]?.detail=nil
            }
            // Retain only parents near the current detail area. Coarse geometry
            // remains cached and is re-enabled before children are removed.
            let parents=Set(wanted.map(\.parent))
            for parent in Array(refinedParents.keys) where !parents.contains(parent) {
                let children=refinedParents.removeValue(forKey: parent) ?? []
                terrainTiles[parent]?.model.isEnabled=true
                refinedContainers.removeValue(forKey: parent)?.removeFromParent()
                for child in children {
                    if let old=terrainTiles.removeValue(forKey: child) {
                        old.model.removeFromParent();occluders.removeAll { $0.entity === old.model }
                        occlusionDirty = true
                    }
                }
            }
        }

        private func makeMesh(_ positions: [SIMD3<Float>], indices: [UInt32], color: UIColor) async throws -> ModelEntity {
            var descriptor = MeshDescriptor()
            descriptor.positions = MeshBuffers.Positions(positions)
            var winding = indices
            for k in stride(from: 0,to: winding.count,by: 3) {
                let a = positions[Int(winding[k])], b = positions[Int(winding[k+1])], c = positions[Int(winding[k+2])]
                if simd_cross(b-a,c-a).y < 0 { winding.swapAt(k+1,k+2) }
            }
            descriptor.normals = MeshBuffers.Normals(M3DSolarMaterials.normals(positions: positions, indices: winding))
            descriptor.primitives = .triangles(winding)
            let resource = try await MeshResource(from: [descriptor])
            return ModelEntity(mesh: resource, materials: [M3DSolarMaterials.surface(color: color, solar: usesSolarMaterials)])
        }

        private func addFacility(_ polygon: [[Double]], color: UIColor, height: Float, layer: String, generation: UUID) async throws {
            let source = polygon.filter { $0.count >= 2 }.map { CGPoint(x: $0[0],y: $0[1]) }
            guard source.count > 2 else { return }
            var points = source.map { world($0,lift: 1) }
            let base = points.map(\.y).max() ?? 0
            points = points.map { SIMD3<Float>($0.x,base + height,$0.z) }
            var indices: [UInt32] = []
            for i in 1..<(points.count-1) { indices += [0,UInt32(i+1),UInt32(i)] }
            let topCount = points.count
            for i in 0..<topCount {
                let j = (i+1)%topCount, k = UInt32(points.count)
                points += [points[i],points[j],SIMD3(points[i].x,base,points[i].z),SIMD3(points[j].x,base,points[j].z)]
                indices += [k,k+2,k+1,k+1,k+2,k+3]
            }
            let model = try await makeMesh(points,indices: indices,color: color)
            facilitySurfaces.append((model, color))
            try Task.checkCancellation(); guard buildGeneration == generation else { return }
            model.components.set(ModelSortGroupComponent(group: sceneSort,order: layer == "pitstops" ? 45 : 5))
            let container=Entity()
            if layer == "garages" {
                model.name = "fia_garage"
                model.model?.materials = [garageMaterial(color: color)]
                model.components.set(ModelSortGroupComponent(group: sceneSort,order: 110))
                // F1 garages never inherit the generic on-track 65% fade.
                model.components.set(OpacityComponent(opacity: 1))
                addBuildingReveal(model,to: container)
            } else { container.addChild(model) }
            overlays.addChild(container)
            pieces.append(Piece(entity: container,layer: layer,from: 0,to: 1))

        }

        private func addAnnotation(_ marker: MarkerOverlayGeometry, layer: String) {
            addLabel(source: marker.source,label: marker.label,layer: layer)
        }

        private func addLabel(source: CGPoint, label text: String, layer: String) {
            guard let view else { return }
            let label = UILabel(); label.text = text
            label.font = .systemFont(ofSize: 10,weight: .semibold); label.textColor = .white
            label.backgroundColor = UIColor.black.withAlphaComponent(0.55)
            label.layer.cornerRadius = 4; label.clipsToBounds = true
            if layer == "garageLabels" {
                label.font = .systemFont(ofSize: 9,weight: .medium)
                label.textColor = UIColor(white: 0.12,alpha: 1)
                label.backgroundColor = .clear
                label.layer.cornerRadius = 0
            }
            label.textAlignment = .center; label.sizeToFit()
            label.bounds.size.width += 8; label.bounds.size.height += 6
            label.isUserInteractionEnabled = false; view.addSubview(label)
            annotations.append(Annotation(source: source,label: text,layer: layer,view: label))
        }

        private func progress(_ layer: String) -> Double {
            let overviewOnly = input.trackProgress > 0.99 && input.zoomProgress < 0.05
            if !overviewOnly {
                switch layer {
                case "sectors","straight","control","corners","speed","overtake": return 0
                default: break
                }
            }
            switch layer {
            case "track": return input.trackProgress
            case "pit": return input.pitLaneProgress
            case "sectors": return input.sectorProgress
            case "straight": return input.straightModeProgress
            case "control": return input.controlLineProgress
            case "corners": return input.cornerProgress
            case "speed": return input.speedTrapProgress
            case "overtake": return input.overtakeProgress
            case "garages": return input.grid != nil ? max(0,input.trackProgress) : input.paddockOpacity
            case "pitstops": return input.pitstopOpacity
            case "garageLabels": return input.garageOpacity
            default: return 1
            }
        }

        fileprivate func tick(_ link: CADisplayLink) {
            guard let view, view.bounds.width > 0, view.bounds.height > 0 else { return }
            let dt = Float(min(0.1,max(0.001,link.timestamp-(lastTimestamp ?? (link.timestamp-1/60)))))
            lastTimestamp = link.timestamp
            guard sceneReady else { return }
            updateSunlight()
            updateStreetLighting(dt: dt)
            if input.canMorph || !input.wantsThreeD { revealElapsed += dt }
            // One clock drives position, distance, yaw, pitch AND relief in both directions.
            // No second camera easing can lag behind this progress.
            let previousMorph = morphTime
            if input.wantsThreeD {
                if input.canMorph && !pendingReady {
                    if flatHandoffRemaining > 0 { flatHandoffRemaining = max(0,flatHandoffRemaining-dt)
                        if flatHandoffRemaining == 0 { input.onSceneReady() }
                    }
                    else { morphTime = min(morphDuration,morphTime+dt) }
                }
            } else { morphTime = max(0,morphTime-dt) }
            let u = morphTime/morphDuration
            morphProgress = u*u*(3-2*u)
            elevationProgress = 0.000001 + 0.999999*morphProgress
            let isMorphing = morphTime != previousMorph

            for layer in [decor,overlays] { layer.scale.y = elevationProgress }
            if !isOrbitDragging && morphProgress >= 0.999 && input.wantsThreeD
                && !(input.grid != nil && startingGrid.ownsCamera) {
                let decay=exp(-orbitDamping*dt)
                yaw += orbitVelocity.x*((1-decay)/orbitDamping)
                // Damped spring returns the elastic overscroll to the safe interval.
                let steps = max(1,Int(ceil(dt*120))), h = dt/Float(steps)
                for _ in 0..<steps {
                    let limit = min(maximumPitch,max(lowerPitchLimit,pitch))
                    if abs(pitch-limit) > 0.00001 {
                        orbitVelocity.y += (-100*(pitch-limit)-12*orbitVelocity.y)*h
                    } else { orbitVelocity.y *= exp(-orbitDamping*h) }
                    pitch += orbitVelocity.y*h
                }
                orbitVelocity.x *= decay
                if simd_length(orbitVelocity)<0.002 { orbitVelocity = .zero }
            }
            CircuitRenderCounter.record(Date())
            CircuitPerformanceDiagnostics.shared.setRenderingActive(true)
            status?.frame = CGRect(x: 20,y: view.bounds.midY - 40,width: max(0,view.bounds.width-40),height: 80)
            let waveWasRunning = buildingRevealElapsed != nil
            if revealElapsed > 0.55 { updateBuildingReveal(dt: dt) }
            if waveWasRunning || morphProgress != lastBuildingMorph {
                for batch in buildingReveals {
                    batch.container.components.set(OpacityComponent(opacity: batch.opacity*morphProgress))
                }
                lastBuildingMorph = morphProgress
            }
            let hasGarageSlices = input.pitFacilities?.garageSegments.contains { ($0.geometry?.polygon.count ?? 0)>2 } ?? false
            let hasGarageFootprint = (input.pitFacilities?.f1Garages?.geometry.polygon.count ?? 0)>2
            let shell = !hasGarageSlices && !hasGarageFootprint
            if lastDecorBuildings != options.buildings || lastDecorEstimated != options.estimated || lastGarageShell != shell {
                for child in decor.children {
                    if child.name.hasPrefix("mapped_") { child.isEnabled = options.buildings }
                    else if child.name.hasPrefix("estimated_") { child.isEnabled = options.buildings && options.estimated }
                    else if child.name.hasPrefix("garage_shell") { child.isEnabled = shell }
                }
                lastDecorBuildings=options.buildings;lastDecorEstimated=options.estimated;lastGarageShell=shell
            }
            let decorOpacity=Float(input.geographicMapOpacity)
            if abs(decorOpacity-lastDecorOpacity)>0.0001 {
                decor.components.set(OpacityComponent(opacity: decorOpacity));lastDecorOpacity=decorOpacity
            }
            for stroke in strokeMeshes { stroke.setProgress(progress(stroke.layer)) }
            for piece in pieces {
                let p = progress(piece.layer)
                piece.entity.isEnabled = p > piece.from + 0.001
                if piece.entity.isEnabled {
                    let trimmed = ["track","pit","sectors","straight"].contains(piece.layer)
                    let alpha: Float = trimmed ? 1 : Float(min(1,max(0,(p-piece.from)/max(0.001,piece.to-piece.from))))
                    let id = ObjectIdentifier(piece.entity)
                    if abs((pieceOpacity[id] ?? -1)-alpha)>0.001 {
                        piece.entity.components.set(OpacityComponent(opacity: alpha)); pieceOpacity[id] = alpha
                    }
                }
            }
            if let desired = gridOrientationTarget {
                let ease = 1-exp(-dt*4)
                yaw += atan2(sin(desired.yaw-yaw),cos(desired.yaw-yaw))*ease
                pitch += (desired.pitch-pitch)*ease
                if abs(atan2(sin(desired.yaw-yaw),cos(desired.yaw-yaw))) < 0.001,
                   abs(desired.pitch-pitch) < 0.001 { gridOrientationTarget = nil }
            }
            let now = Date(), timestamp = input.replay?.timestamp(at: now) ?? 0
            var sourcePositions: [Int: CGPoint] = [:]
            for (number,samples) in input.replay?.samples ?? [:] {
                if let point = CircuitCarInterpolator.point(in: samples,at: timestamp) { sourcePositions[number] = point }
            }
            let gridPose: M3DStartingGrid.CameraPose?
            if input.grid != nil && input.wantsThreeD && morphProgress > 0.999 {
                gridPose = startingGrid.cameraPose(dt: dt,from: camera.transform,
                    target: smoothedTarget,fieldOfView: camera.camera.fieldOfViewInDegrees)
            } else { gridPose = nil }
            if let pose = gridPose {
                camera.transform = pose.transform
                camera.camera.fieldOfViewInDegrees = pose.fieldOfView
                camera.camera.near = 0.05
                smoothedTarget = pose.target
                smoothedDistance = max(0.1,simd_distance(camera.position,pose.target))
                let offset = camera.position-pose.target
                renderedPitch = asin(min(1,max(-1,offset.y/smoothedDistance)))
                renderedYaw = atan2(offset.x,offset.z)
                yaw = renderedYaw; pitch = renderedPitch
                gridOrientationTarget = nil
            } else {
                let overviewTarget = sourceBounds.isNull ? SIMD3<Float>.zero
                    : world(CGPoint(x: sourceBounds.midX,y: sourceBounds.midY))
                var target = overviewTarget
                var magnification: Float = 1
                if let followed = input.followedDriver, let point = sourcePositions[followed] {
                    var followedPoint = point
                    if let start = input.followCameraTransitionStart, let origin = input.followCameraStartPoint {
                        let t = CGFloat(min(1,max(0,now.timeIntervalSince(start)/0.55)))
                        let blend = t*t*(3-2*t)
                        followedPoint = CGPoint(x: origin.x+(point.x-origin.x)*blend,
                                                y: origin.y+(point.y-origin.y)*blend)
                    }
                    let follow = Float(min(1,max(0,input.focusProgress)))
                    target = overviewTarget*(1-follow)+world(followedPoint,lift: 2)*follow
                    magnification = 1 + Float(max(0,input.focusScale-1))*follow
                } else if input.focusProgress > 0.01 {
                    let focus = Float(input.focusProgress)
                    target = overviewTarget*(1-focus)+world(CGPoint(x: input.focusX,y: input.focusY),lift: 1)*focus
                    magnification = 1 + Float(max(0,input.focusScale-1)*input.focusProgress)
                } else if input.zoomProgress > 0.01, let geometry = input.pitFacilities?.f1Garages?.geometry {
                    if let c = geometry.center { target = world(CGPoint(x: c.x,y: c.y),lift: 2) }
                    let metresPerScreenPoint = 2*smoothedDistance*tan(24*Float.pi/180)/Float(max(1,view.bounds.height))
                    target -= SIMD3<Float>(cos(yaw),0,-sin(yaw))*Float(input.panX)*metresPerScreenPoint
                    magnification = 1 + Float(input.zoomProgress)*10
                }
                let gridWanted: Float = input.grid != nil && startingGrid.isReady && startingGrid.focus != nil
                    && input.wantsThreeD && morphProgress > 0.999 ? 1 : 0
                gridCameraBlend += (gridWanted-gridCameraBlend)*(1-exp(-dt*3.5))
                if gridCameraBlend < 0.0001 { gridCameraBlend = 0 }
                if gridCameraBlend > 0.9999 { gridCameraBlend = 1 }
                if let gridTarget = startingGrid.focus { target += (gridTarget-target)*gridCameraBlend }
                let fit = Float(view.bounds.height/max(200,input.sceneRect.height))
                let normalDistance = min(10000,max(90,2500*zoom*fit/magnification))
                // Account for tall phones and the card strip when framing the grid.
                let aspectFit = max(1, Float(view.bounds.height/max(1,view.bounds.width))*0.65)
                let gridDistance = max(12,startingGrid.fitDistance*aspectFit*zoom)
                let orbitDistance = normalDistance+(gridDistance-normalDistance)*gridCameraBlend
                var flatDistance = orbitDistance
                var flatAnchor = target
                // The 2D renderer publishes its exact affine camera, including safe-area
                // origin, driver focus, paddock rotation and pan. Bounds alone lose these.
                let snapshot = input.hitMap.snapshot()
                if let affine = snapshot.sourceToScreen {
                    let scale = hypot(affine.a,affine.b)
                    let determinant = affine.a*affine.d-affine.b*affine.c
                    if scale > 0.000001, abs(determinant) > 1e-12 {
                        let inverse = affine.inverted()
                        let source = CGPoint(x: view.bounds.midX-input.sceneRect.minX,
                            y: view.bounds.midY-input.sceneRect.minY).applying(inverse)
                        var flatTarget = world(source)
                        flatTarget.y = 0; flatAnchor = flatTarget
                        let metresPerUnit = hypot(Float(environment.mapping.matrix[0][0]),Float(environment.mapping.matrix[0][1]))
                        flatDistance = Float(view.bounds.height)*metresPerUnit/(2*Float(scale)*tan(24*Float.pi/180))
                        let rightSource = SIMD2<Double>(Double(inverse.a),Double(inverse.b))
                        let m = environment.mapping.matrix
                        let east = rightSource.x*m[0][0]+rightSource.y*m[1][0]
                        let north = rightSource.x*m[0][1]+rightSource.y*m[1][1]
                        flatYaw = Float(atan2(north,east))
                        target = flatTarget*(1-morphProgress)+target*morphProgress
                    }
                }
                let reverse = input.wantsThreeD ? nil : reverseCamera
                let returnBlend = min(1,morphProgress/max(0.000001,reverse?.start ?? 1))
                let cameraYaw = reverse.map { flatYaw+atan2(sin($0.yaw-flatYaw),cos($0.yaw-flatYaw))*returnBlend }
                    ?? (flatYaw+atan2(sin(yaw-flatYaw),cos(yaw-flatYaw))*morphProgress)
                renderedYaw = cameraYaw
                target.y *= elevationProgress
                target += pan*morphProgress
                let distance = reverse.map { flatDistance*(1-returnBlend)+$0.distance*returnBlend }
                    ?? (flatDistance*(1-morphProgress)+orbitDistance*morphProgress)
                let framingPitch = (Float.pi/2-0.0001)*(1-morphProgress)+pitch*morphProgress
                let up = SIMD3<Float>(-sin(cameraYaw)*sin(framingPitch),cos(framingPitch),-cos(cameraYaw)*sin(framingPitch))
                let screenShift = Float((input.sceneRect.midY-view.bounds.midY)/view.bounds.height)
                target += up*screenShift*distance*0.89*morphProgress
                if let reverse { target = flatAnchor*(1-returnBlend)+reverse.target*returnBlend }
                target = target*(1-morphProgress)+clampCameraTarget(target)*morphProgress
                let factor: Float = isCameraInitialized && !isMorphing ? 1-exp(-dt*6) : 1
                smoothedTarget += (target-smoothedTarget)*factor
                smoothedTarget = smoothedTarget*(1-morphProgress)+clampCameraTarget(smoothedTarget)*morphProgress
                smoothedDistance += (distance-smoothedDistance)*factor
                isCameraInitialized = true
                let required=safePitch(target: smoothedTarget,distance: smoothedDistance,yaw: cameraYaw)
                lowerPitchLimit = required
                let elastic = softPitch(pitch,low: minimumPitch,high: maximumPitch)
                let overhead = Float.pi/2-0.0001
                let desired = reverse.map { overhead*(1-returnBlend)+$0.pitch*returnBlend }
                    ?? (overhead*(1-morphProgress)+elastic*morphProgress)
                if isMorphing || !isCameraInitialized { renderedPitch = desired }
                else { renderedPitch += (desired-renderedPitch)*(1-exp(-dt*8)) }
                // The analytic disk constraint is a hard floor even while easing.
                renderedPitch=max(required,min(Float.pi/2-0.0001,renderedPitch))
                let direction = SIMD3<Float>(sin(cameraYaw)*cos(renderedPitch),sin(renderedPitch),cos(cameraYaw)*cos(renderedPitch))
                var eye=smoothedTarget+direction*smoothedDistance
                let ground=options.terrain ? self.environment.terrain.height(east: eye.x,north: -eye.z) : 0
                let closeClearance: Float = 35 - 32*gridCameraBlend
                eye.y=max(eye.y,ground+max(closeClearance,smoothedDistance*0.025))
                camera.camera.near = max(0.5,min(50,smoothedDistance*0.005))
                camera.camera.far = max(15000,smoothedDistance+environment.mapBoundary.radiusMeters*4)
                camera.look(at: smoothedTarget,from: eye,relativeTo: nil)
                if !input.wantsThreeD {
                    camera.camera.fieldOfViewInDegrees = 48+(reverseGridFOV-48)*returnBlend
                } else if input.grid == nil { camera.camera.fieldOfViewInDegrees = 48 }
                if var returning = gridCameraReturn {
                    returning.time += dt
                    let u = min(1,returning.time/0.8), t = u*u*(3-2*u)
                    var transform = camera.transform
                    transform.translation = returning.transform.translation+(transform.translation-returning.transform.translation)*t
                    transform.rotation = simd_slerp(returning.transform.rotation,transform.rotation,t)
                    camera.transform = transform
                    camera.camera.fieldOfViewInDegrees = returning.fov+(48-returning.fov)*t
                    gridCameraReturn = u < 1 ? returning : nil
                }
            }
            updateGridAmbient(dt: dt)
            let weatherMetresPerPoint = 2*smoothedDistance*tan(camera.camera.fieldOfViewInDegrees*Float.pi/360)/Float(max(1,view.bounds.height))
            let weatherViewRadius = min(environment.mapBoundary.radiusMeters,
                max(100,weatherMetresPerPoint*Float(view.bounds.height)*0.75/max(0.35,sin(renderedPitch))))
            weatherRenderer.update(state: input.solarClock.weather,date: input.sceneInstant,environment: environment,
                relief: options.terrain,visible: input.wantsThreeD && input.grid == nil && morphProgress>0.98 && !input.isCircuitSwitchExit,
                elevation: elevationProgress,dt: dt,metresPerPoint: weatherMetresPerPoint,group: sceneSort,location: input.solarLocation,
                viewCenter: SIMD2(smoothedTarget.x,-smoothedTarget.z),viewRadius: weatherViewRadius)
            startingGrid.updateLights(realistic: usesSolarMaterials,
                visible: input.wantsThreeD && morphProgress > 0.98 && !input.isCircuitSwitchExit)
            updateStrokeWidths()
            updateGroundDetail(dt: dt)
            let followedPoint: SIMD3<Float>? = input.grid != nil ? nil
                : input.followedDriver.flatMap { sourcePositions[$0] }.map { world($0,lift: 2) }
            startingGrid.animate(dt: dt, morph: morphProgress, elevation: elevationProgress,
                exitProgress: input.isCircuitSwitchExit ? Float(max(0,input.trackProgress)) : 1)
            let unscaledEye=SIMD3(camera.position.x,camera.position.y/max(0.000001,elevationProgress),camera.position.z)
            updateOcclusion(camera: unscaledEye,target: morphProgress > 0.99 ? followedPoint : nil,dt: dt)


            let markers = appearance.frame(points: sourcePositions,replay: input.replay,at: now,circuit: String(describing: input.geometryRevision),movementTolerance: 0.5)
            let activeNumbers=Set(markers.map(\.number));carHits=[]
            let sourceWidths=input.hitMap.snapshot().sourceWidths
            let radiusPoints=Float(min(11,6*sqrt(max(1,(sourceWidths?.pit ?? 3)/3))))
            let focal=Float(view.bounds.height)/(2*tan(24*Float.pi/180))
            let matrix=camera.transform.matrix
            let forward = -SIMD3<Float>(matrix.columns.2.x,matrix.columns.2.y,matrix.columns.2.z)
            // Size follows the rendered camera, never the UI zoom animation.
            // At a distance use a readable screen-size floor; close up use a
            // fixed world size. The two meet continuously, without shrinking
            // to the physical size before the smoothed camera has arrived.
            let physicalRadius=max(0.05,CIRCUIT_3D_DRIVER_DIAMETER_METERS)/2
            if let assets=driverAssets {
                for marker in markers {
                    let number=marker.number
                    if drivers[number] == nil {
                        let badge=M3DDriverBadge(assets: assets,sortGroup: sceneSort)
                        driverRoot.addChild(badge.entity);drivers[number]=badge
                    }
                    guard let badge=drivers[number] else { continue }
                    let source=world(marker.source)
                    var point=source;point.y*=elevationProgress
                    let relative=point-camera.position,depth=simd_dot(relative,forward)
                    guard depth>1 else { badge.entity.isEnabled=false;continue }
                    let perspectiveBound=max(1,simd_length(relative)/depth)
                    let overviewRadius=radiusPoints*depth/max(1,focal)/perspectiveBound
                    let radius=overviewRadius+(max(overviewRadius,physicalRadius)-overviewRadius)*morphProgress
                    let normal=options.terrain ? environment.terrain.normal(east: source.x,north: -source.z,elevation: elevationProgress) : SIMD3<Float>(0,1,0)
                    point+=normal*(0.45*elevationProgress+radius*0.08)
                    guard let screen=projectRendered(point) else { badge.entity.isEnabled=false;continue }
                    let fade=input.isCircuitSwitchExit ? max(0,input.trackProgress) : 1
                    badge.update(marker: marker,selected: number == input.followedDriver,
                        position: point,normal: normal,radius: radius,exitOpacity: Float(fade))
                    carHits.append((number,screen))
                }
            }
            for number in Array(drivers.keys) where !activeNumbers.contains(number) {
                drivers.removeValue(forKey: number)?.entity.removeFromParent()
            }
            var hit = input.hitMap.snapshot()
            if currentFrame % 4 == 0 {
                hit = CircuitSceneHitMap.Snapshot(); hit.origin = input.drawingOrigin
                hit.track = projectedPath(input.trackPoints,closed: true,stride: 12)
                hit.pitLane = projectedPath(input.pitLanePoints,closed: false,stride: 10)
                if let polygon = input.pitFacilities?.f1Garages?.geometry.polygon {
                    hit.garages = projectedPath(polygon.filter { $0.count >= 2 }.map { CGPoint(x: $0[0],y: $0[1]) },closed: true,stride: 1)
                }
            }
            hit.markers = []
            var occupiedGarageLabels: [CGRect] = []
            for annotation in annotations {
                guard progress(annotation.layer)>0.2, let p = project(world(annotation.source,lift: 5)) else { annotation.view.isHidden = true; continue }
                annotation.view.center = p
                if annotation.layer == "garageLabels" {
                    let rect = annotation.view.frame.insetBy(dx: -6,dy: -4)
                    if occupiedGarageLabels.contains(where: { $0.intersects(rect) }) { annotation.view.isHidden = true; continue }
                    occupiedGarageLabels.append(rect)
                }
                annotation.view.isHidden = false
                hit.markers.append(CircuitMarkerHit(rect: annotation.view.frame.insetBy(dx: -8,dy: -8),source: annotation.source,label: annotation.label))
            }
            input.hitMap.update(hit)
            currentFrame += 1
            if (pendingReady && input.wantsThreeD) || (!input.wantsThreeD && morphTime <= 0 && !didNotifyFlat) {
                confirmRenderedFrame()
            }
        }

        // GPU-backed snapshot completion confirms a real flat frame, not just
        // a mesh upload or a SceneEvents.Update that precedes drawing.
        private func confirmRenderedFrame() {
            guard !snapshotInFlight, let view else { return }
            // When starting already zoomed in, finish the local paint under the
            // opaque Canvas before confirming the first frame for the crossfade.
            if pendingReady && detailTask != nil { return }
            snapshotInFlight = true
            let generation = buildGeneration
            view.snapshot(saveToHDR: false) { [weak self] image in
                let rendered = image != nil
                Task { @MainActor [weak self] in
                    guard let self, self.view != nil, self.buildGeneration == generation else { return }
                    self.snapshotInFlight = false
                    guard rendered else { return }
                    if self.pendingReady && self.input.wantsThreeD {
                        self.pendingReady = false; self.didNotifyFlat = false
                        self.flatHandoffRemaining = Float(CircuitSceneTransition.handoffDuration)
                        self.input.onSceneReady()
                    } else if !self.input.wantsThreeD && self.morphTime <= 0 && !self.didNotifyFlat {
                        self.didNotifyFlat = true
                        self.pan = .zero; self.zoom = 1; self.yaw = self.flatYaw; self.pitch = 0.95
                        self.input.onSceneFlat()
                    }
                }
            }
        }

        private func project(_ point: SIMD3<Float>) -> CGPoint? {
            var point=point;point.y*=elevationProgress
            return projectRendered(point)
        }
        private func projectRendered(_ point: SIMD3<Float>) -> CGPoint? {
            guard let view else { return nil }
            let backward=camera.transform.matrix.columns.2
            let forward = -SIMD3<Float>(backward.x,backward.y,backward.z)
            guard simd_dot(point-camera.position,forward)>0,let p=view.project(point),
                  view.bounds.insetBy(dx: -50,dy: -50).contains(p) else { return nil }
            return p
        }

        private func projectedPath(_ points: [CGPoint], closed: Bool, stride step: Int) -> Path {
            var path = Path(), hasPoint = false
            for (i,source) in points.enumerated() where i % step == 0 || i == points.count-1 {
                guard let p = project(world(source,lift: 1)) else { continue }
                if hasPoint { path.addLine(to: p) } else { path.move(to: p); hasPoint = true }
            }
            if closed { path.closeSubpath() }; return path
        }

        private func clampCameraTarget(_ point: SIMD3<Float>) -> SIMD3<Float> {
            let center=environment.mapBoundary.center
            let limit=max(100,environment.mapBoundary.radiusMeters-220)
            var result=point
            let horizontal=SIMD2(point.x-center[0],-point.z-center[1])
            let length=simd_length(horizontal)
            if length>limit {
                let clamped=horizontal*(limit/length)
                result.x=center[0]+clamped.x;result.z = -(center[1]+clamped.y)
            }
            let ground=options.terrain ? self.environment.terrain.height(east: result.x,north: -result.z) : 0
            result.y=max(result.y,ground+2)
            return result
        }
        private func safePitch(target: SIMD3<Float>,distance: Float,yaw: Float) -> Float {
            let center=environment.mapBoundary.center,radius=environment.mapBoundary.radiusMeters
            let relative=SIMD2(target.x-center[0],target.z+center[1])
            let direction=SIMD2(sin(yaw),cos(yaw))
            let inner=max(150,radius-80),projection=simd_dot(relative,direction)
            let discriminant=max(0,projection*projection+inner*inner-simd_length_squared(relative))
            let travel=max(0,-projection+sqrt(discriminant))
            let diskLimit=acos(min(1,max(0,travel/max(1,distance))))
            let t=min(1,max(0,(simd_length(relative)/radius-0.50)/0.42))
            let edge=t*t*(3-2*t)
            return min(maximumPitch,max(minimumPitch+edge*0.52,diskLimit))
        }
        private func softPitch(_ value: Float,low: Float,high: Float) -> Float {
            let margin: Float = min(0.10,(high-low)/3)
            guard margin > 0 else { return low }
            if value < low+margin { return low+margin*exp((value-low-margin)/margin) }
            if value > high-margin { return high-margin*exp((high-margin-value)/margin) }
            return value
        }
        private func resistedPitch(_ value: Float) -> Float {
            let limit = min(maximumPitch,max(lowerPitchLimit,value))
            let delta = value-limit
            return limit + delta/(1+abs(delta)/0.12)
        }
        @objc private func orbit(_ gesture: UIPanGestureRecognizer) {
            guard sceneReady, morphProgress > 0.99 else { return }
            if input.grid != nil {
                orbitVelocity = .zero; isOrbitDragging = false
                switch gesture.state {
                case .began: gridRowDrag = startingGrid.beginRowScroll()
                case .changed:
                    if gridRowDrag { startingGrid.dragRows(translationY: gesture.translation(in: view).y) }
                case .ended:
                    if gridRowDrag {
                        let value = gesture.translation(in: view).y
                        startingGrid.endRowScroll(translationY: value,
                            predictedTranslationY: value+gesture.velocity(in: view).y*0.18)
                    }
                    gridRowDrag = false
                case .cancelled,.failed:
                    if gridRowDrag { startingGrid.endRowScroll(translationY: .zero,cancelled: true) }
                    gridRowDrag = false
                default: break
                }
                return
            }
            switch gesture.state {
            case .began:
                gridOrientationTarget = nil
                isOrbitDragging=true;orbitVelocity = .zero
                lastOrbitMovement=CACurrentMediaTime()
            case .changed:
                let delta=gesture.translation(in: view);gesture.setTranslation(.zero,in: view)
                yaw -= Float(delta.x)*orbitSensitivity
                pitch=resistedPitch(pitch+Float(delta.y)*orbitSensitivity)
                let v=gesture.velocity(in: view)
                orbitVelocity=SIMD2(min(4,max(-4,-Float(v.x)*orbitSensitivity)),
                                    min(2.5,max(-2.5,Float(v.y)*orbitSensitivity)))
                lastOrbitMovement=CACurrentMediaTime()
            case .ended:
                isOrbitDragging=false
                if CACurrentMediaTime()-lastOrbitMovement>0.10 { orbitVelocity = .zero }
            case .cancelled,.failed:
                isOrbitDragging=false;orbitVelocity = .zero
            default: break
            }
        }
        @objc private func panGesture(_ gesture: UIPanGestureRecognizer) {
            guard morphProgress > 0.99 else { return }
            guard input.grid == nil else { return }
            orbitVelocity = .zero
            let delta = gesture.translation(in: view); gesture.setTranslation(.zero,in: view)
            let right = SIMD3<Float>(cos(yaw),0,-sin(yaw)), forward = SIMD3<Float>(sin(yaw),0,cos(yaw))
            pan += (-right*Float(delta.x)-forward*Float(delta.y))*smoothedDistance*0.001
            pan.x = min(1500,max(-1500,pan.x)); pan.z = min(1500,max(-1500,pan.z))
        }
        @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
            guard morphProgress > 0.99 else { return }
            guard input.grid == nil else { return }
            orbitVelocity = .zero
            zoom = min(2.5,max(0.15,zoom/Float(gesture.scale))); gesture.scale = 1
        }
        @objc private func tap(_ gesture: UITapGestureRecognizer) {
            let p = gesture.location(in: view)
            if input.grid != nil {
                if let number = startingGrid.nearestDriver(at: p, project: { self.projectRendered($0) }) {
                    input.onGridDriver(number)
                    pan = .zero
                } else {
                    _ = input.onTap(CGPoint(x: p.x+input.drawingOrigin.x,y: p.y+input.drawingOrigin.y))
                }
                return
            }
            if let car = carHits.min(by: { hypot($0.1.x-p.x,$0.1.y-p.y)<hypot($1.1.x-p.x,$1.1.y-p.y) }),hypot(car.1.x-p.x,car.1.y-p.y)<22 {
                if input.onDriver(car.0) { pan = .zero }; return
            }
            if input.onTap(CGPoint(x: p.x+input.drawingOrigin.x,y: p.y+input.drawingOrigin.y)) { pan = .zero }
        }
    }

    @MainActor
    private final class DisplayProxy: NSObject {
        weak var owner: Coordinator?
        @objc func frame(_ link: CADisplayLink) { owner?.tick(link) }
    }
}

// Ground-space strokes: the same geographic width everywhere along a layer.
// Segment rectangles + round joins/caps match Canvas StrokeStyle(.round).
// Camera movement affects perspective, never the shape of the painted path.
@MainActor
private final class M3DGroundStroke {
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


// One GPU mesh per spatial batch. Individual buildings retain their index ranges
// and exact ray tests. Only a fading building changes material bucket; other
// buildings in the same batch keep all of their triangles and opacity.
@MainActor
private final class M3DPreparedBuildingBatch {
    static let opacitySteps=40
    private struct Vertex {
        var position: SIMD3<Float>
        var normal: SIMD3<Float>
    }
    let entity: ModelEntity
    let positions: [SIMD3<Float>]
    private let mesh: LowLevelMesh
    private let indices: [UInt32]
    private let ranges: [Range<Int>]
    private let bounds: BoundingBox
    private var buckets: [Int]
    private var dirty=true
    private init(entity: ModelEntity,mesh: LowLevelMesh,positions: [SIMD3<Float>],
                 indices: [UInt32],ranges: [Range<Int>],bounds: BoundingBox,opacity: Float) {
        self.entity=entity;self.mesh=mesh;self.positions=positions;self.indices=indices
        self.ranges=ranges;self.bounds=bounds
        self.buckets=Array(repeating: Int((opacity*Float(Self.opacitySteps)).rounded()),count: ranges.count)
    }
    static func materials(color: UIColor, solar: Bool = false) -> [any RealityKit.Material] {
        (0...opacitySteps).map { step in
            M3DSolarMaterials.surface(color: color, opacity: Float(step)/Float(opacitySteps), solar: solar)
        }
    }
    static func make(_ batch: M3DEnvironment.PreparedBatch,environment: M3DEnvironment,
                     relief: Bool,materials: [any RealityKit.Material],forceOpaque: Bool = false) async throws -> M3DPreparedBuildingBatch {
        let worker=Task.detached(priority: .utility) {
            stride(from: 0,to: batch.positions.count,by: 3).map { i -> SIMD3<Float> in
                var p=SIMD3<Float>(batch.positions[i],batch.positions[i+1],batch.positions[i+2])
                if !relief { p.y-=environment.terrain.height(east: p.x,north: -p.z) }
                return p
            }
        }
        let positions=await worker.value
        try Task.checkCancellation()
        var descriptor=LowLevelMesh.Descriptor()
        descriptor.vertexCapacity=positions.count;descriptor.indexCapacity=batch.indices.count;descriptor.indexType = .uint32
        descriptor.vertexAttributes=[
            .init(semantic: .position,format: .float3,offset: MemoryLayout<Vertex>.offset(of: \.position)!),
            .init(semantic: .normal,format: .float3,offset: MemoryLayout<Vertex>.offset(of: \.normal)!) ]
        descriptor.vertexLayouts=[.init(bufferIndex: 0,bufferStride: MemoryLayout<Vertex>.stride)]
        let mesh=try LowLevelMesh(descriptor: descriptor)
        mesh.withUnsafeMutableBytes(bufferIndex: 0) { bytes in
            let vertices=bytes.bindMemory(to: Vertex.self)
            for i in positions.indices {
                let k=i*3
                vertices[i]=Vertex(position: positions[i],normal: SIMD3(batch.normals[k],batch.normals[k+1],batch.normals[k+2]))
            }
        }
        let lo=positions.reduce(positions[0]) { simd_min($0,$1) },hi=positions.reduce(positions[0]) { simd_max($0,$1) }
        let bounds=BoundingBox(min: lo,max: hi)
        mesh.withUnsafeMutableIndices { raw in
            let target=raw.bindMemory(to: UInt32.self)
            for i in batch.indices.indices { target[i]=batch.indices[i] }
        }
        let initialMaterial=batch.onTrack && !forceOpaque ? Int((Circuit3DBuildingStyle.trackOpacity*Float(opacitySteps)).rounded()) : opacitySteps
        mesh.parts.replaceAll([LowLevelMesh.Part(indexCount: batch.indices.count,topology: .triangle,
            materialIndex: initialMaterial,bounds: bounds)])
        let resource=try await MeshResource(from: mesh)
        let entity=ModelEntity(mesh: resource,materials: materials);entity.name=batch.name
        let result=M3DPreparedBuildingBatch(entity: entity,mesh: mesh,positions: positions,indices: batch.indices,
            ranges: batch.parts.map { $0.offset..<($0.offset+$0.count) },bounds: bounds,
            opacity: batch.onTrack && !forceOpaque ? Circuit3DBuildingStyle.trackOpacity : 1)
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

// All drivers share these four meshes and the two glass materials. No texture
// snapshot, topology rebuild or per-frame material allocation is needed.
@MainActor
private struct M3DDriverAssets {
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
private final class M3DDriverBadge {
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
