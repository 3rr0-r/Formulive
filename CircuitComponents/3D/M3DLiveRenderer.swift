import SwiftUI
import RealityKit
import UIKit
import QuartzCore
import simd

// Physical outer diameter when close enough; distant markers retain a readable
// screen-size floor. Selection halo may extend beyond this footprint.
let CIRCUIT_3D_DRIVER_DIAMETER_METERS: Float = 3.80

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
        var environment: M3DEnvironment
        /// Relief aplani une fois sous le complexe des stands (voir `flattenPitGround`).
        var pitGroundFlattened = false
        let groundMap: CircuitPreparedMap
        var surfaceTexture: TextureResource?
        var surfaceShowsGreen: Bool?
        var detailTask: Task<Void,Never>?
        var detailLastAttempt: CFTimeInterval = 0
        var detailPreparedForEntry = false
        var terrainTiles: [M3DTerrainSurface.Key:TerrainTile] = [:]
        var refinedParents: [M3DTerrainSurface.Key:[M3DTerrainSurface.Key]] = [:]
        var refinedContainers: [M3DTerrainSurface.Key:Entity] = [:]
        var terrainBaseMaterial: (any RealityKit.Material)?
        /// Eau et routes de tout le circuit, à résolution grossière.
        var groundArea: M3DGroundArea?
        var groundState = 0
        var detailClock = 0
        struct TerrainTile {
            let model: ModelEntity
            var baseModel: ModelComponent
            let geometry: M3DTerrainSurface.Tile?
            var detail: TextureResource?
            /// Eau et routes fines, avec la peinture détaillée.
            var area: M3DGroundArea?
            var used: Int = 0
        }
        var options: M3DOptions
        weak var view: ARView?
        let root = AnchorEntity(world: .zero)
        let startingGrid = M3DStartingGrid()
        let weatherRenderer = M3DWeatherRenderer()
        var gridCameraBlend: Float = 0
        var gridOrientationTarget: (yaw: Float, pitch: Float)?
        var gridCameraReturn: (transform: Transform, fov: Float, time: Float)?
        var reverseGridFOV: Float = 48
        var gridMood: Float = 0
        var gridBaseSun: Float = 2200
        var gridBaseFill: Float = 800
        var gridBaseEnvironment: Float = 0
        var usesLitSceneMaterials: Bool { usesSolarMaterials && input.grid == nil }
        var gridRowDrag = false
        let decor = Entity()
        let overlays = Entity()
        let camera = PerspectiveCamera()
        let sun = DirectionalLight()
        let skyFill = DirectionalLight()
        /// Clair de lune stylisé : sans lui la scène réaliste est noire la nuit.
        let moon = DirectionalLight()
        var moonStrength: Float = 0
        var gridBaseMoon: Float = 0
        var lastPhysicalLighting: Bool?
        var lastLightingPoll: CFTimeInterval = -100
        var lastSolarInstant: TimeInterval?
        var lastShadowDistance: Float = 0
        var lastSolarOverride: Date?
        var wasSolarTimeEditing = false
        var originalEnvironmentExponent: Float = 0
        var originalEnvironmentResource: EnvironmentResource?
        var solarSkyResource: EnvironmentResource?
        var solarSkyTask: Task<Void, Never>?
        var solarSkyFailed = false
        var streetRoot: Entity?
        var streetTask: Task<Void, Never>?
        var streetFailed = false
        var streetStrength: Float = 0
        var streetOpacity: Float = 0
        var streetIntensityBucket = -1
        var streetWarmup: Float = 0
        var windowGlow: Float = 0
        var windowGlowBucket = 0
        var hidingTrack = false
        var sunDirection = SIMD3<Float>(0,1,0)
        var sunLux: Float = 0
        var originalHDRDisabled = false
        var lastSolarDiagnostic: CFTimeInterval = -100
        var facilitySurfaces: [(ModelEntity, UIColor)] = []
        /// Toits des garages ouverts (estompés de près) et portique des feux de départ.
        var garageRoofs: [ModelEntity] = []
        var lastRoofOpacity: Float = -1
        var startGantry: M3DStartGantry?
        /// Maintenu allumé le temps du fondu quand le soleil réaliste est désactivé (le fondu précède le changement de pipeline).
        var lightingHeld = false
        var usesSolarMaterials: Bool { (options.realisticSunlight || lightingHeld) && input.solarLocation != nil }
        var displayLink: CADisplayLink?
        var proxy: DisplayProxy?
        var buildTask: Task<Void, Never>?
        var buildGeneration = UUID()
        var geometryRevision: UUID?
        var lastTimestamp: CFTimeInterval?
        var sourceBounds = CGRect.null
        var sceneReady = false
        var revealElapsed: Float = 0
        var morphTime: Float = 0
        var pendingReady = false
        var snapshotInFlight = false
        var flatHandoffRemaining: Float = 0
        var strokeMeshes: [M3DGroundStroke] = []
        var trackGround: Entity?
        var trackPieces: [(model: ModelEntity, kind: Int)] = []
        var trackGroundHasPit = false
        /// Champ des routes recadré sur le circuit (environ 0,6 m par pixel au lieu de 3,5).
        var trackArea: M3DGroundArea?
        var trackFloodlit = false
        var didNotifyFlat = true
        var renderedYaw: Float = 0
        var reverseCamera: (target: SIMD3<Float>,distance: Float,pitch: Float,yaw: Float,start: Float)?
        var morphProgress: Float = 0
        var elevationProgress: Float = 0.000001
        var lowerPitchLimit: Float = 0.62
        var flatYaw: Float = 0
        let morphDuration = Float(CircuitSceneTransition.reliefDuration)
        var yaw: Float = 0.2
        var pitch: Float = 0.95
        var renderedPitch: Float = 0.95
        var orbitVelocity = SIMD2<Float>.zero
        /// Élan du déplacement à un doigt, en points d'écran par seconde.
        var panVelocity = SIMD2<Float>.zero
        var isOrbitDragging = false
        var lastOrbitMovement: CFTimeInterval = 0
        let orbitSensitivity: Float = 0.006
        let orbitDamping: Float = 5.0
        let minimumPitch: Float = 0.62
        /// Débogage : caméra libre sur les stands (tourner, incliner, approcher, déplacer).
        var freeCamera: Bool { AppDebug.isOn(AppDebug.Key.freeCamera) }
        var freePitchOffset: Float = 0
        let maximumPitch: Float = 1.56
        var zoom: Float = 1
        var panelBlend: Float = 0
        var overviewDistance: Float?
        var lockedFlatTarget: SIMD3<Float>?
        var cameraSettling = true
        var lowRate = false
        var pan = SIMD3<Float>.zero
        var smoothedTarget = SIMD3<Float>.zero
        var smoothedDistance: Float = 2500
        var isCameraInitialized = false
        let appearance = CircuitCarAppearanceStore()
        let driverRoot=Entity()
        var driverAssets: M3DDriverAssets?
        var drivers: [Int:M3DDriverBadge]=[:]
        // Explicit color order, with ORDINARY per-model depth writes for ground
        // and buildings. Do not defer terrain depth across tiles (.postPass):
        // hills must still occlude farther hills. Only map annotations ignore Z.
        let sceneSort = ModelSortGroup(depthPass: nil)
        let trackBuildingOrder: Int32 = 100
        var carHits: [(Int, CGPoint)] = []
        var annotations: [Annotation] = []
        var pieces: [Piece] = []
        var status: UILabel?
        var currentFrame = 0
        var pieceOpacity: [ObjectIdentifier: Float] = [:]
        var buildingReveals: [BuildingReveal] = []
        var preparedBatches: [M3DPreparedBuildingBatch] = []
        var buildingRevealElapsed: Float?
        var lastBuildingMorph: Float = -1
        var lastDecorBuildings: Bool?
        var lastDecorEstimated: Bool?
        var lastGarageShell: Bool?
        var lastDecorOpacity: Float = -1
        struct BuildingReveal {
            let container: Entity
            let delay: Float
            var opacity: Float = 0
        }
        // The wave reaches the circle edge after 3s; each batch fades for 0.55s.
        let buildingWaveDuration: Float = 3
        let buildingFadeDuration: Float = 0.55
        struct Occluder {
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
        var occluders: [Occluder] = []
        var trackFootprint: M3DBuildingGeometry.TrackIndex?
        var occlusionElapsed: Float = 1
        var occlusionDirty = true
        var hasOcclusionFades = false
        var lastOcclusionEye: SIMD3<Float>?
        var lastOcclusionTarget: SIMD3<Float>?
        var lastStandsEye: SIMD3<Float>?



        struct Piece {
            let entity: Entity
            let layer: String
            let from: Double
            let to: Double
        }
        struct Annotation {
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
            // Comme dans Plans : un doigt déplace la carte ; deux doigts la tournent, l'inclinent ou la zooment.
            let move = UIPanGestureRecognizer(target: self, action: #selector(move(_:)))
            move.maximumNumberOfTouches = 1
            let tilt = UIPanGestureRecognizer(target: self, action: #selector(tilt(_:)))
            tilt.minimumNumberOfTouches = 2; tilt.maximumNumberOfTouches = 2
            for gesture in [move, tilt, UIRotationGestureRecognizer(target: self, action: #selector(rotate(_:))),
                            UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))] {
                gesture.delegate = self
                view.addGestureRecognizer(gesture)
            }
            let tap = UITapGestureRecognizer(target: self, action: #selector(tap(_:)))
            view.addGestureRecognizer(tap)
            let proxy = DisplayProxy(); proxy.owner = self; self.proxy = proxy
            let link = CADisplayLink(target: proxy, selector: #selector(DisplayProxy.frame(_:)))
            // The system clamps the range to the display of the scene hosting this link.
            let maximum = Float(CIRCUIT_TARGET_FPS)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60,maximum), maximum: maximum, preferred: min(Float(CIRCUIT_TARGET_FPS),maximum))
            link.add(to: .main, forMode: .common); displayLink = link
            rebuild()
        }

        func update(input: CircuitPrototype3DCanvas, options: M3DOptions) {
            let rebuildNeeded = self.input.geometryRevision != input.geometryRevision || self.options.terrain != options.terrain || self.options.green != options.green
            if (self.input.followedDriver != nil && input.followedDriver == nil)
                || (self.input.focusProgress > 0 && input.focusProgress == 0)
                || (self.input.zoomProgress > 0 && input.zoomProgress == 0) { pan = .zero; zoom = 1; orbitVelocity = .zero; panVelocity = .zero }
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
            if self.options.realisticSunlight && !options.realisticSunlight && lastPhysicalLighting == true { lightingHeld = true }
            self.input = input; self.options = options
            if gridLightingChanged {
                refreshLightingMaterials()
                for stroke in strokeMeshes { stroke.setGridStudio(input.grid != nil) }
            }
            updateStartingGrid()
            if gridChanged {
                pan = .zero; zoom = 1; orbitVelocity = .zero; panVelocity = .zero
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
                orbitVelocity = .zero; panVelocity = .zero; isOrbitDragging = false
            }
            if !input.wantsThreeD { orbitVelocity = .zero; panVelocity = .zero; isOrbitDragging = false }
            if revealAgain && !rebuildNeeded { restartBuildingReveal() }
            if rebuildNeeded { rebuild() }
        }

        func setActive(_ active: Bool) {
            displayLink?.isPaused = !active
            view?.isHidden = !active
            if !active { lastTimestamp = nil; orbitVelocity = .zero; panVelocity = .zero; isOrbitDragging = false }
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
            preparedBatches=[];occluders=[];buildingReveals=[];strokeMeshes=[];facilitySurfaces=[];garageRoofs=[];lastRoofOpacity = -1;startGantry=nil;trackGround=nil;trackPieces=[];trackGroundHasPit=false;trackArea=nil
            terrainTiles=[:];refinedParents=[:];refinedContainers=[:]
            surfaceTexture=nil;terrainBaseMaterial=nil;groundArea=nil
            decor.children.removeAll();overlays.children.removeAll()
            view?.scene.anchors.removeAll(); view = nil
        }

        // Material swaps reuse all meshes, textures, opacity buckets and spatial
        // batches. Toggling the sun never restarts scene geometry preparation.
        // La 3D plate doit ressembler à la 2D, et l'éclairage naturel doit arriver progressivement (inclinaison,
        // activation dans le menu lumière/météo). Une copie « non éclairée » (la carte 2D exacte) recouvre chaque
        // tuile du sol et s'efface à mesure que l'éclairage arrive. Sans soleil réaliste, aucune copie n'est utilisée.
        var groundOverlays: [ModelEntity] = []
        var buildingTwins: [(lit: ModelEntity, flat: ModelEntity)] = []
        var lastTwinOpacity: Float = -1
        var litFade: Float = 1
        var lastOverlayOpacity: Float = -1
        var overlayOpacityNow: Float = 1
        func color(_ hex: String) -> UIColor {
            var value: UInt64 = 0; Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&value)
            return UIColor(red: CGFloat((value >> 16) & 255)/255, green: CGFloat((value >> 8) & 255)/255, blue: CGFloat(value & 255)/255, alpha: 1)
        }
        func world(_ point: CGPoint, lift: Float = 0) -> SIMD3<Float> {
            environment.world(point, relief: options.terrain, lift: lift)
        }

    }

    @MainActor
    final class DisplayProxy: NSObject {
        weak var owner: Coordinator?
        @objc func frame(_ link: CADisplayLink) { owner?.tick(link) }
    }
}
