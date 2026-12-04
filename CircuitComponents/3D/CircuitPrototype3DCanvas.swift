import SwiftUI
import Foundation

struct CircuitPrototype3DCanvas: View, Animatable {
    let circuit: FIACircuit
    let sessionDate: Date?
    let grid: CircuitGridSnapshot?
    let onGridDriver: (Int) -> Void
    let onGridFailure: (String) -> Void
    let onGridReady: () -> Void
    // Shared reference: lighting is independent of SwiftUI animation snapshots.
    let solarClock: M3DSolarClock
    let onSceneLoading: () -> Void
    let onSceneReady: () -> Void
    let onSceneFlat: () -> Void
    let wantsThreeD: Bool
    let canMorph: Bool
    let isCircuitSwitchExit: Bool
    let inputIsReturning: Bool
    let onSceneFailure: (String) -> Void
    let geographicMap: CircuitPreparedMap?
    let geographicMapOpacity: Double
    let geographicMapReveal: Double
    let geometryRevision: UUID
    let wallpaperIsVisible: Bool
    // Origin of the full-screen drawing layer in the controls' coordinate space.
    // Hit testing must use this offset, while the camera still fits the safe area.
    let drawingOrigin: CGPoint
    let trackPoints: [CGPoint]
    let pitLanePoints: [CGPoint]
    let pitFacilities: PitFacilities?
    let garageGroups: [GarageGroup]
    let teamColoursHex: [String: String]
    let garageDisplayOffset: CGSize

    // Precomputed overlay geometry. All expensive track projection and
    // sampling work is done once in loadCircuit(), never per animation frame.
    let sectorGeometries: [SectorOverlayGeometry]
    let straightModeGeometries: [StraightModeOverlayGeometry]
    let controlLineGeometry: MarkerOverlayGeometry?
    let cornerGeometries: [MarkerOverlayGeometry]
    let speedTrapGeometry: MarkerOverlayGeometry?
    let overtakeGeometries: [MarkerOverlayGeometry]

    var trackProgress: Double
    var pitLaneProgress: Double
    var paddockOpacity: Double
    var zoomProgress: Double
    var panX: Double
    var garageOpacity: Double
    var pitstopOpacity: Double

    var sectorProgress: Double
    var straightModeProgress: Double
    var controlLineProgress: Double
    var cornerProgress: Double
    var speedTrapProgress: Double
    var overtakeProgress: Double

    let replay: CircuitSceneReplay?
    let followedDriver: Int?
    let followCameraStartPoint: CGPoint?
    let followCameraTransitionStart: Date?
    let hitMap: CircuitSceneHitMap
    var focusProgress: Double
    var focusX: Double
    var focusY: Double
    var focusScale: Double
    // Camera fitting uses this rectangle; drawing uses the full page Canvas.
    var sceneRect: CGRect
    // Panneau lumière/météo ouvert : le circuit remonte dans la moitié haute si la vue est par défaut.
    var pushedUp: Bool


    let onTap: (CGPoint) -> Bool
    /// Glissement horizontal sur les stands zoomés : déplacement, déplacement prévu, terminé.
    let onPaddockPan: (CGFloat, CGFloat, Bool) -> Void
    let onDriver: (Int) -> Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var environment: M3DEnvironment?
    @State private var groundMap: CircuitPreparedMap?
    @State private var failure: String?
    @State var solarLocation: M3DSolarLocation?
    @State private var solarLocationCircuitID: String?
    @State private var solarFailure: String?
    @AppStorage("circuitRealisticSunlight") private var realisticSunlight = false
    @AppStorage("prototypeGreenEnabled") private var green = true
    @AppStorage("prototypeBuildingsEnabled") private var buildings = true
    @AppStorage("prototypeEstimatedEnabled") private var estimated = true
    @AppStorage("prototypeTerrainEnabled") private var terrain = true
    @AppStorage("circuitBuildingsHideTrack") private var buildingsHideTrack = true

    // Both weather and the sun read this exact instant, including replay time.
    var sceneInstant: Date {
        solarClock.overrideDate ?? replay.map { Date(timeIntervalSince1970: $0.timestamp(at: Date())) }
            ?? sessionDate ?? Date()
    }
    private var weatherRadius: Float {
        guard let environment else { return 10000 }
        let center = environment.mapBoundary.center
        return min(100000,max(5000,environment.mapBoundary.radiusMeters+hypot(center[0],center[1])))
    }

    typealias FocusAnimation = AnimatablePair<AnimatablePair<Double, Double>, AnimatablePair<Double, Double>>
    typealias CameraAnimation = AnimatablePair<FocusAnimation, FocusAnimation>
    var animatableData: AnimatablePair<CircuitSceneAnimationValues, CameraAnimation> {
        get {
            let scene = CircuitSceneAnimationValues(
                track: trackProgress,
                pitLane: pitLaneProgress,
                paddock: paddockOpacity,
                zoom: zoomProgress,
                panX: panX,
                garages: garageOpacity,
                pitstops: pitstopOpacity,
                sectors: sectorProgress,
                straightMode: straightModeProgress,
                controlLine: controlLineProgress,
                corners: cornerProgress,
                speedTrap: speedTrapProgress,
                overtake: overtakeProgress
            )
            let focus = FocusAnimation(AnimatablePair(focusProgress, focusScale), AnimatablePair(focusX, focusY))
            let frame = FocusAnimation(
                AnimatablePair(Double(sceneRect.minX), Double(sceneRect.minY)),
                AnimatablePair(Double(sceneRect.width), Double(sceneRect.height)))
            return AnimatablePair(scene, CameraAnimation(focus, frame))
        }
        set {
            let focus = newValue.second.first
            focusProgress = focus.first.first
            focusScale = focus.first.second
            focusX = focus.second.first
            focusY = focus.second.second
            let frame = newValue.second.second
            sceneRect = CGRect(x: CGFloat(frame.first.first), y: CGFloat(frame.first.second),
                width: CGFloat(frame.second.first), height: CGFloat(frame.second.second))
            let scene = newValue.first
            trackProgress = scene.track
            pitLaneProgress = scene.pitLane
            paddockOpacity = scene.paddock
            zoomProgress = scene.zoom
            panX = scene.panX
            garageOpacity = scene.garages
            pitstopOpacity = scene.pitstops
            sectorProgress = scene.sectors
            straightModeProgress = scene.straightMode
            controlLineProgress = scene.controlLine
            cornerProgress = scene.corners
            speedTrapProgress = scene.speedTrap
            overtakeProgress = scene.overtake
        }
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let environment, let groundMap {
                M3DLiveRenderer(input: self, environment: environment, groundMap: groundMap,
                    options: M3DOptions(green: green, buildings: buildings, estimated: estimated, terrain: terrain, realisticSunlight: realisticSunlight,
                        buildingsHideTrack: buildingsHideTrack),
                    active: scenePhase != .background && wallpaperIsVisible && (wantsThreeD || inputIsReturning))
            } else if let failure {
                Text(failure).foregroundStyle(.orange).padding()
            } else {
                CircuitLoadingIndicator(diameter: 64)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let solarFailure {
                Text(verbatim: solarFailure).font(.caption).foregroundStyle(.orange)
                    .padding(.bottom, 28).padding(.horizontal, 8).allowsHitTesting(false)
            }
            Text(verbatim: "3D · © OpenStreetMap · Mapzen/Tilezen" + ((environment?.landmarkCredits ?? []).isEmpty ? ""
                    : " · CC BY 4.0 : " + (environment?.landmarkCredits ?? []).joined(separator: ", ")))
                .lineLimit(1).minimumScaleFactor(0.6)
                .font(.system(size: 9)).foregroundStyle(.white.opacity(0.75))
                .padding(6).background(.black.opacity(0.4)).allowsHitTesting(false)
        }
        .overlay(alignment: .bottomLeading) {
            if wantsThreeD, grid == nil, solarClock.weather.layer != .none {
                M3DWeatherLegend(state: solarClock.weather,clock: solarClock,date: { sceneInstant },
                    center: environment.map { SIMD2($0.mapBoundary.center[0],$0.mapBoundary.center[1]) } ?? .zero)
                    .padding(.leading,12).padding(.bottom,110)
            }
        }
        .task(id: "weather|\(circuit.menuID)|\(solarLocation?.latitude ?? 0)|\(solarLocation?.longitude ?? 0)|\(weatherRadius)|\(M3DWeatherHTTP.dayKey(sceneInstant))|\(solarClock.weather.layer.rawValue)|\(solarClock.weather.retry)|\(wantsThreeD)|\(grid != nil)|\(scenePhase)|\(AppServerConfig.dataServerBaseURL)") {
            guard wantsThreeD, grid == nil, scenePhase != .background, solarClock.weather.layer != .none,
                  let solarLocation, environment != nil else { return }
            var retryDelay = 60
            while !Task.isCancelled {
                await solarClock.weather.load(location: solarLocation,date: sceneInstant,radius: weatherRadius)
                let delay = solarClock.weather.error == nil ? 900 : retryDelay
                if solarClock.weather.error != nil { retryDelay = min(900,retryDelay*2) }
                else { retryDelay = 60 }
                do { try await Task.sleep(for: .seconds(Double(delay))) } catch { return }
            }
        }
        .task(id: "solar|\(circuit.menuID)|\(geometryRevision)|\(AppServerConfig.dataServerBaseURL)|\(realisticSunlight)|\(solarClock.weather.layer != .none)") {
            guard realisticSunlight || solarClock.weather.layer != .none else { solarFailure = nil; return }
            solarFailure = nil
            if solarLocationCircuitID != circuit.menuID { solarLocation = nil }
            do {
                let location = try await PrototypeMapServer.shared.solarLocation(for: circuit)
                try Task.checkCancellation()
                solarLocation = location
                solarLocationCircuitID = circuit.menuID
            } catch is CancellationError {} catch {
                solarFailure = M3DWeatherText.text("Circuit coordinates unavailable for lighting and weather.")
            }
        }
        .task(id: "\(circuit.metadata.year)|\(circuit.metadata.circuit)|\(AppServerConfig.dataServerBaseURL)|\(geometryRevision)|\(geographicMap?.id ?? "")") {
            environment = nil; groundMap = nil; failure = nil; onSceneLoading()
            do {
                let surface: CircuitPreparedMap
                if let geographicMap { surface = geographicMap }
                else { surface = try await PrototypeMapServer.shared.background(for: circuit) }
                var loaded = try await PrototypeMapServer.shared.environment(for: circuit)
                try Task.checkCancellation()
                // Le relief du serveur suit les fonds marins : la mer doit rester plate.
                loaded.terrain = await M3DWaterField.levelledSea(loaded.terrain, mapping: loaded.mapping, map: surface)
                try Task.checkCancellation()
                groundMap = surface; environment = loaded
            } catch is CancellationError {} catch { failure = error.localizedDescription; onSceneFailure(error.localizedDescription) }
        }
    }
}
