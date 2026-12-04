// CircuitCanvas.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

nonisolated struct CircuitStaticDrawingKey: Equatable {
    let geometry: UUID
    let values: [Double]
    let colours: [String: String]
}

struct CircuitStaticDrawing: View, Equatable {
    let key: CircuitStaticDrawingKey
    let draw: (inout GraphicsContext, CGSize) -> Void
    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.key == rhs.key }
    var body: some View {
        Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
            let span = CircuitPerformanceDiagnostics.shared.begin("CanvasDraw")
            defer { CircuitPerformanceDiagnostics.shared.end(span) }
            draw(&context, size)
        }
    }
}

/// Reuse the fit and paddock measurements while the camera size is unchanged.
/// Following a driver changes the camera centre, not these geometry measurements.
@MainActor
final class CircuitSceneGeometryCache {
    private var revision: UUID?
    private var size: CGSize = .zero
    private var offset: CGSize = .zero
    private var garageCount = 0
    private var paddockSource: PaddockZoomSource?
    private var result: (base: TrackDisplayTransform, metrics: PaddockZoomMetrics?)?
    private(set) var trackPath = Path()
    private(set) var pitPath = Path()
    private(set) var sourceBounds: CGRect = .zero
    private(set) var movementTolerance: CGFloat = 0.0001

    private func sourcePath(_ points: [CGPoint], closed: Bool) -> Path {
        var path = Path()
        if let first = points.first {
            path.move(to: first)
            path.addLines(Array(points.dropFirst()))
            if closed { path.closeSubpath() }
        }
        return path
    }

    func geometry(revision: UUID, size: CGSize, track: [CGPoint], pit: [CGPoint],
                  building: F1Garages?, garageCount: Int, offset: CGSize)
        -> (base: TrackDisplayTransform, metrics: PaddockZoomMetrics?)? {
        if self.revision == revision, self.size == size, self.offset == offset,
           self.garageCount == garageCount { return result }
        let span = CircuitPerformanceDiagnostics.shared.begin("GeometryCacheMiss")
        defer { CircuitPerformanceDiagnostics.shared.end(span) }
        if self.revision != revision {
            trackPath = sourcePath(track, closed: true)
            pitPath = sourcePath(pit, closed: false)
            let bounds = trackPath.boundingRect
            sourceBounds = bounds
            movementTolerance = max(hypot(bounds.width, bounds.height) * 0.0002, 0.0001)
        }
        if self.revision != revision || self.offset != offset || self.garageCount != garageCount {
            let preparation = CircuitPerformanceDiagnostics.shared.begin("GeometrySourcePrepare")
            paddockSource = building.flatMap {
                PaddockZoomSource(trackPoints: track, pitLanePoints: pit, building: $0,
                    garageCount: garageCount, buildingDisplayOffset: offset)
            }
            CircuitPerformanceDiagnostics.shared.end(preparation)
        }
        self.revision = revision; self.size = size; self.offset = offset; self.garageCount = garageCount
        guard track.count > 1, let base = TrackDisplayTransform(referenceBounds: sourceBounds, size: size) else {
            result = nil; return nil
        }
        let metrics = paddockSource?.metrics(base: base, size: size)
        result = (base, metrics)
        return result
    }
}

/// Gap estimation revisits the same historical samples many times. Cache their
/// exact projection; retain a bounded working set rather than a whole race map.
@MainActor
final class CircuitHistoricalProgressCache {
    private var drivers: [Int: [TimeInterval: Double]] = [:]
    var lastStandingsTime: TimeInterval?
    func reset() { drivers = [:]; lastStandingsTime = nil }
    func invalidate(driver: Int, samples: [CircuitLocationSample]) {
        guard drivers[driver] != nil else { return }
        for sample in samples { drivers[driver]?[sample.time] = nil }
    }
    func progress(_ sample: CircuitLocationSample, driver: Int,
                  projector: CircuitTrackProgressProjector) -> Double {
        if let result = drivers[driver]?[sample.time] { return result }
        let result = projector.progress(CGPoint(x: sample.x, y: sample.y))
        if (drivers[driver]?.count ?? 0) >= 4096 {
            // Preserve nearby samples after a seek or a long replay; max 4096
            // entries per driver, with no repeated projection during each tick.
            drivers[driver] = drivers[driver]?.filter { abs($0.key - sample.time) <= 180 }
        }
        drivers[driver, default: [:]][sample.time] = result
        return result
    }
}

struct ZoomableCircuitCanvas: View, Animatable {
    @Environment(\.circuitSessionWeatherStore) private var sessionWeatherStore
    let geographicMap: CircuitPreparedMap?
    let geographicMapOpacity: Double
    let geographicMapReveal: Double
    let geometryRevision: UUID
    let wallpaperIsVisible: Bool
    // Keep the existing caller contract and stop the hidden 2D scene while 3D
    // is active. The default also preserves older preview/fallback callers.
    var isRendering: Bool = true
    // Origin of the full-screen drawing layer in the controls' coordinate space.
    // Hit testing must use this offset, while the camera still fits the safe area.
    let drawingOrigin: CGPoint
    @State private var geometryCache = CircuitSceneGeometryCache()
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

    @Environment(\.scenePhase) private var scenePhase
    @State private var carAppearance = CircuitCarAppearanceStore()
    @State private var carAnimationDeadline = Date.distantPast
    let replay: CircuitSceneReplay?
    let followedDriver: Int?
    let followCameraStartPoint: CGPoint?
    let followCameraTransitionStart: Date?
    let hitMap: CircuitSceneHitMap
    /// Change à chaque déplacement de pastille : force le redessin du dessin statique mis en cache.
    var markerRevision: Int = 0
    var focusProgress: Double
    var focusX: Double
    var focusY: Double
    var focusScale: Double
    // Camera fitting uses this rectangle; drawing uses the full page Canvas.
    var sceneRect: CGRect
    var fitsReplayDrivers = false

    private let trackBaseLineWidth: CGFloat = 5
    private let pitLaneBaseLineWidth: CGFloat = 3
    private let pitstopStrokeWidth: CGFloat = 1.5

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
        TimelineView(.animation(minimumInterval: CircuitFramePolicy.animationInterval,
            paused: !isRendering || scenePhase == .background || (replay?.playing != true && carAnimationDeadline == .distantPast))) { timeline in
            GeometryReader { geometry in
                if isRendering {
                    scene(at: timeline.date, canvasSize: geometry.size)
                }
            }
            .onChange(of: timeline.date) { _, date in
                if replay?.playing != true, carAnimationDeadline != .distantPast, date >= carAnimationDeadline {
                    carAnimationDeadline = .distantPast
                }
            }
        }
        .onAppear { wakeCarTransitions() }
        .onChange(of: isRendering) { _, visible in
            if visible { wakeCarTransitions() }
        }
        .onChange(of: followCameraTransitionStart) { _, _ in wakeCarTransitions() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { wakeCarTransitions() }
        }
        // A paused seek or newly downloaded car still gets its finite fade.
        // Once settled, no animation timer remains running on an idle page.
        .onChange(of: replay?.session) { _, _ in wakeCarTransitions() }
        .onChange(of: replay?.playing) { _, playing in
            if playing != true { wakeCarTransitions() }
        }
        .onChange(of: replay?.cursor) { _, _ in
            if replay?.playing != true { wakeCarTransitions() }
        }
        .onChange(of: replay?.samples.values.reduce(0) { $0 + $1.count }) { _, _ in
            if replay?.playing != true { wakeCarTransitions() }
        }
    }

    private func wakeCarTransitions() {
        carAnimationDeadline = Date().addingTimeInterval(0.85)
    }

    private func replayDriverFit(_ points: [Int: CGPoint], in size: CGSize, scale: CGFloat)
        -> (center: CGPoint, scale: CGFloat)? {
        guard let first = points.values.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for point in points.values {
            minX = min(minX, point.x); maxX = max(maxX, point.x)
            minY = min(minY, point.y); maxY = max(maxY, point.y)
        }
        let width = max(1, (maxX - minX) * scale)
        let height = max(1, (maxY - minY) * scale)
        let fit = min((size.width - 88) / width, (size.height - 88) / height)
        guard fit > 1 else { return nil }
        return (CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2), min(5, fit))
    }

    /// Both layers are built from these SAME presentation camera values, at
    /// the same timestamp. Glass must remain a live SwiftUI view, not a Canvas
    /// symbol flattened into an image that cannot sample the circuit behind it.
    private func scene(at date: Date, canvasSize: CGSize) -> AnyView {
            let span = CircuitPerformanceDiagnostics.shared.begin("SceneBuild")
            defer { CircuitPerformanceDiagnostics.shared.end(span) }
            CircuitRenderCounter.record(date)
            CircuitPerformanceDiagnostics.shared.setRenderingActive(
                replay?.playing == true || date < carAnimationDeadline
                    || (trackProgress > 0 && trackProgress < 0.999)
                    || (focusProgress > 0 && focusProgress < 0.999)
                    || (zoomProgress > 0 && zoomProgress < 0.999))
            let size = sceneRect.size
            let building = pitFacilities?.f1Garages
            guard size.width > 0, size.height > 0,
                  let geometry = geometryCache.geometry(revision: geometryRevision, size: size,
                    track: trackPoints, pit: pitLanePoints, building: building,
                    garageCount: pitFacilities?.physicalGarageCount ?? 1, offset: garageDisplayOffset)
            else { return AnyView(EmptyView()) }
            let base = geometry.base
            let metrics = geometry.metrics

            let targetScale = metrics?.targetScale ?? 1
            let currentScale = 1 + (targetScale - 1) * CGFloat(zoomProgress)

            let offsetX = (metrics?.targetOffset.width ?? 0) * CGFloat(zoomProgress)
                + CGFloat(panX) * CGFloat(zoomProgress)

            let offsetY = (metrics?.targetOffset.height ?? 0) * CGFloat(zoomProgress)

            let currentGarageOffset = CGSize(
                width: garageDisplayOffset.width * CGFloat(zoomProgress),
                height: garageDisplayOffset.height * CGFloat(zoomProgress)
            )

            // Rotation is driven by the same zoom progress, so the circuit
            // smoothly turns while zooming and the paddock ends horizontal.
            // Budapest is already almost horizontal, therefore its rotation
            // is practically zero; Melbourne/Silverstone rotate as needed.
            let currentRotation =
                (metrics?.targetRotation ?? 0)
                * CGFloat(zoomProgress)

            let carTime = replay?.timestamp(at: date) ?? 0
            let carPoints: [Int: CGPoint] = replay.map { frame in
                frame.samples.compactMapValues { CircuitCarInterpolator.point(in: $0, at: carTime) }
            } ?? [:]
            let autoFit = fitsReplayDrivers
                ? replayDriverFit(carPoints, in: size, scale: base.scale * currentScale)
                : nil
            let focusAmount = autoFit == nil ? CGFloat(min(max(focusProgress, 0), 1)) : 1
            let zoom = autoFit?.scale ?? CGFloat(max(focusScale, 1))
            let focusMagnification = 1 + (zoom - 1) * focusAmount
            let trackLineWidth = trackBaseLineWidth * currentScale * focusMagnification
            let pitLaneLineWidth = pitLaneBaseLineWidth * currentScale * focusMagnification
            let targetFocus = autoFit?.center ?? followedDriver.flatMap { carPoints[$0] } ?? CGPoint(x: focusX, y: focusY)
            let focusSource: CGPoint
            if followedDriver != nil, let start = followCameraTransitionStart, let origin = followCameraStartPoint {
                let t = CGFloat(min(max(date.timeIntervalSince(start) / 0.55, 0), 1))
                let progress = t * t * (3 - 2 * t)
                focusSource = CGPoint(x: origin.x + (targetFocus.x - origin.x) * progress,
                                      y: origin.y + (targetFocus.y - origin.y) * progress)
            } else {
                focusSource = targetFocus
            }
            let sourceToScreenScale = max(base.scale * currentScale * focusMagnification, 0.000001)
            let pitLaneHalfWidthSource = (pitLaneLineWidth / 2) / sourceToScreenScale
            let pitstopHalfStrokeSource = (pitstopStrokeWidth / 2) / sourceToScreenScale
            let pitLaneSafetySource = 1.25 / sourceToScreenScale
            let pitstopSideInsetSource = 0.8 / sourceToScreenScale

            func clamp01(_ value: CGFloat) -> CGFloat {
                min(max(value, 0), 1)
            }

            func smoothStep(_ value: CGFloat) -> CGFloat {
                let x = clamp01(value)
                return x * x * (3 - 2 * x)
            }

            func normalized(_ vector: CGVector) -> CGVector {
                let length = max(sqrt(vector.dx * vector.dx + vector.dy * vector.dy), 0.0001)
                return CGVector(dx: vector.dx / length, dy: vector.dy / length)
            }

            /// A marker at lap fraction 0 appears first, a marker near 1 appears last.
            func sequentialReveal(globalProgress: Double, lapFraction: CGFloat) -> CGFloat {
                let global = CGFloat(globalProgress)
                let start = lapFraction * 0.74
                let window: CGFloat = 0.22
                return smoothStep((global - start) / window)
            }

            // First apply the zoom/translation exactly as before. Rotation
            // is then applied around the CURRENT garage centre. Keeping the
            // garage centre as the pivot avoids the paddock describing a large
            // arc across the screen while it rotates.
            func unrotatedTransform(_ source: CGPoint) -> CGPoint {
                let basePoint = base.convert(source)

                return CGPoint(
                    x: basePoint.x * currentScale + offsetX,
                    y: basePoint.y * currentScale + offsetY
                )
            }

            let rotationPivot: CGPoint = {
                guard let building else {
                    return CGPoint(
                        x: size.width / 2,
                        y: size.height / 2
                    )
                }

                let originalCenter =
                    FacilityGeometryHelper.center(
                        of: building.geometry
                    )

                let displayedCenter = CGPoint(
                    x: originalCenter.x + currentGarageOffset.width,
                    y: originalCenter.y + currentGarageOffset.height
                )

                return unrotatedTransform(displayedCenter)
            }()

            let rotationCosine = cos(currentRotation)
            let rotationSine = sin(currentRotation)
            func rotateScreenPoint(
                _ point: CGPoint,
                around pivot: CGPoint,
                angle: CGFloat
            ) -> CGPoint {
                guard abs(angle) > 0.000001 else {
                    return point
                }

                let dx = point.x - pivot.x
                let dy = point.y - pivot.y
                let cosine = rotationCosine
                let sine = rotationSine

                return CGPoint(
                    x: pivot.x + dx * cosine - dy * sine,
                    y: pivot.y + dx * sine + dy * cosine
                )
            }

            func basicTransform(_ source: CGPoint) -> CGPoint {
                rotateScreenPoint(unrotatedTransform(source), around: rotationPivot, angle: currentRotation)
            }
            let focusScreen = basicTransform(focusSource)
            func transform(_ source: CGPoint) -> CGPoint {
                let point = basicTransform(source)
                return CGPoint(
                    x: point.x * focusMagnification + (size.width / 2 - focusScreen.x * focusMagnification) * focusAmount,
                    y: point.y * focusMagnification + (size.height / 2 - focusScreen.y * focusMagnification) * focusAmount)
            }

            let affineOrigin = transform(.zero)
            let affineX = transform(CGPoint(x: 1, y: 0))
            let affineY = transform(CGPoint(x: 0, y: 1))
            let sceneAffine = CGAffineTransform(a: affineX.x - affineOrigin.x, b: affineX.y - affineOrigin.y,
                c: affineY.x - affineOrigin.x, d: affineY.y - affineOrigin.y,
                tx: affineOrigin.x, ty: affineOrigin.y)
            // Define wallpaper coordinates once at the full-canvas overview
            // scale, then map them through the EXACT source-to-screen camera.
            // Scene fitting, focus, paddock rotation and pan all share this map.
            let bounds = geometryCache.sourceBounds
            let wallpaperReference = TrackDisplayTransform(referencePoints: [
                bounds.origin, CGPoint(x: bounds.maxX, y: bounds.maxY)], size: canvasSize) ?? base
            func wallpaperScreen(_ pixel: CGPoint) -> CGPoint {
                let source = CGPoint(
                    x: wallpaperReference.minX + (pixel.x - wallpaperReference.offsetX) / wallpaperReference.scale,
                    y: wallpaperReference.minY + (pixel.y - wallpaperReference.offsetY) / wallpaperReference.scale)
                let screen = source.applying(sceneAffine)
                return CGPoint(x: screen.x + sceneRect.minX, y: screen.y + sceneRect.minY)
            }
            let wallpaperOrigin = wallpaperScreen(.zero)
            let wallpaperX = wallpaperScreen(CGPoint(x: 1, y: 0))
            let wallpaperY = wallpaperScreen(CGPoint(x: 0, y: 1))
            let wallpaperCamera = CGAffineTransform(
                a: wallpaperX.x - wallpaperOrigin.x, b: wallpaperX.y - wallpaperOrigin.y,
                c: wallpaperY.x - wallpaperOrigin.x, d: wallpaperY.y - wallpaperOrigin.y,
                tx: wallpaperOrigin.x, ty: wallpaperOrigin.y)
            let sourceTrackPath = geometryCache.trackPath
            let sourcePitPath = geometryCache.pitPath

            func transformGarage(_ source: CGPoint) -> CGPoint {
                transform(
                    CGPoint(
                        x: source.x + currentGarageOffset.width,
                        y: source.y + currentGarageOffset.height
                    )
                )
            }

            func linePath(
                _ points: [CGPoint],
                closed: Bool,
                garageGeometry: Bool = false
            ) -> Path {
                guard let first = points.first else { return Path() }

                var path = Path()
                path.move(to: garageGeometry ? transformGarage(first) : transform(first))

                for point in points.dropFirst() {
                    path.addLine(to: garageGeometry ? transformGarage(point) : transform(point))
                }

                if closed { path.closeSubpath() }
                return path
            }

            func offsetLinePath(
                points: [CGPoint],
                normals: [CGVector],
                offsetSource: CGFloat
            ) -> Path {
                let count = min(points.count, normals.count)
                guard count > 0 else { return Path() }

                func offsetPoint(_ index: Int) -> CGPoint {
                    let point = points[index]
                    let normal = normals[index]
                    return transform(
                        CGPoint(
                            x: point.x + normal.dx * offsetSource,
                            y: point.y + normal.dy * offsetSource
                        )
                    )
                }

                var path = Path()
                path.move(to: offsetPoint(0))

                if count > 1 {
                    for index in 1..<count {
                        path.addLine(to: offsetPoint(index))
                    }
                }

                return path
            }

            func polygonPath(_ polygon: [[Double]], garageGeometry: Bool = false) -> Path {
                linePath(
                    FacilityGeometryHelper.points(from: polygon),
                    closed: true,
                    garageGeometry: garageGeometry
                )
            }

            func screenPoint(_ coordinates: [Double], garageGeometry: Bool = false) -> CGPoint? {
                guard coordinates.count >= 2 else { return nil }

                let source = CGPoint(
                    x: CGFloat(coordinates[0]),
                    y: CGFloat(coordinates[1])
                )

                return garageGeometry ? transformGarage(source) : transform(source)
            }

            func screenBounds(_ polygon: [[Double]], garageGeometry: Bool = false) -> CGRect? {
                let converted = polygon.compactMap {
                    screenPoint($0, garageGeometry: garageGeometry)
                }

                guard !converted.isEmpty else { return nil }

                let minX = converted.map(\.x).min() ?? 0
                let maxX = converted.map(\.x).max() ?? 0
                let minY = converted.map(\.y).min() ?? 0
                let maxY = converted.map(\.y).max() ?? 0

                return CGRect(
                    x: minX,
                    y: minY,
                    width: maxX - minX,
                    height: maxY - minY
                )
            }

            /// Position finale d'une pastille : place automatique + déplacement manuel de l'utilisateur.
            func moved(_ key: String, _ base: CGPoint, around anchor: CGPoint) -> CGPoint {
                let o = hitMap.offset(key)
                var p = CGPoint(x: base.x + o.width, y: base.y + o.height)
                // Zone autorisée : un disque autour du point de la piste visé, pas autour de la position d'origine.
                let d = hypot(p.x - anchor.x, p.y - anchor.y), limit: CGFloat = 56
                if d > limit {
                    p = CGPoint(x: anchor.x + (p.x - anchor.x) * limit / d, y: anchor.y + (p.y - anchor.y) * limit / d)
                    hitMap.setOffset(key, CGSize(width: p.x - base.x, height: p.y - base.y), maxRadius: .infinity)
                }
                return p
            }
            /// Point du contour de la pastille (capsule/cercle) le plus proche de l'ancre : la ligne s'y arrête.
            func edgePoint(_ anchor: CGPoint, _ center: CGPoint, _ size: CGSize) -> CGPoint {
                let half = max(0, (size.width - size.height) / 2), r = size.height / 2
                let sx = min(center.x + half, max(center.x - half, anchor.x))
                let dx = anchor.x - sx, dy = anchor.y - center.y
                let d = max(hypot(dx, dy), 0.0001)
                return CGPoint(x: sx + dx / d * r, y: center.y + dy / d * r)
            }
            /// Pastille saisie : léger zoom autour de son centre.
            func lifted(_ key: String, _ center: CGPoint, _ source: GraphicsContext) -> GraphicsContext {
                guard hitMap.grabbed == key else { return source }
                var c = source
                c.translateBy(x: center.x, y: center.y); c.scaleBy(x: 1.18, y: 1.18); c.translateBy(x: -center.x, y: -center.y)
                return c
            }
            /// Fond « verre » : teinte sombre translucide, reflet dégradé et liseré clair.
            func glassFill(_ path: Path, _ rect: CGRect, accent: Color?, in ctx: GraphicsContext) {
                var c = ctx
                c.fill(path, with: .color(Color.black.opacity(0.38)))
                c.fill(path, with: .linearGradient(Gradient(colors: [Color.white.opacity(0.34), Color.white.opacity(0.06)]),
                    startPoint: CGPoint(x: rect.minX, y: rect.minY), endPoint: CGPoint(x: rect.maxX, y: rect.maxY)))
                c.stroke(path, with: .color(Color.white.opacity(0.5)), style: StrokeStyle(lineWidth: 0.8))
                if let accent { c.stroke(path.strokedPath(StrokeStyle(lineWidth: 0.1)), with: .color(accent.opacity(0.9)), style: StrokeStyle(lineWidth: 1.2)) }
            }

            func badgeSize(for text: String) -> CGSize {
                CGSize(
                    width: max(32, CGFloat(text.count) * 6.6 + 12),
                    height: 24
                )
            }

            func drawBadge(
                _ text: String,
                center: CGPoint,
                accent: Color,
                reveal: CGFloat,
                on sourceContext: GraphicsContext
            ) {
                let reveal = clamp01(reveal)
                guard reveal > 0.001 else { return }

                let finalSize = badgeSize(for: text)
                let scale = 0.72 + 0.28 * smoothStep(reveal)
                let size = CGSize(
                    width: finalSize.width * scale,
                    height: finalSize.height * scale
                )

                let rect = CGRect(
                    x: center.x - size.width / 2,
                    y: center.y - size.height / 2,
                    width: size.width,
                    height: size.height
                )

                let path = Path(roundedRect: rect, cornerRadius: size.height / 2)

                var localContext = sourceContext
                localContext.opacity = Double(smoothStep(reveal))

                glassFill(path, rect, accent: accent, in: localContext)

                localContext.draw(
                    Text(verbatim: CircuitL10n.text(text))
                        .font(.system(size: 10 * scale, weight: .bold, design: .rounded))
                        .foregroundStyle(.white),
                    at: center,
                    anchor: .center
                )
            }

            func drawPlainSectorLabel(
                _ text: String,
                center: CGPoint,
                color: Color,
                reveal: CGFloat,
                on sourceContext: GraphicsContext
            ) {
                let reveal = clamp01(reveal)
                guard reveal > 0.001 else { return }

                let scale = 0.78 + 0.22 * smoothStep(reveal)
                var localContext = sourceContext
                localContext.opacity = Double(smoothStep(reveal))

                localContext.draw(
                    Text(verbatim: CircuitL10n.text(text))
                        .font(.system(size: 13 * scale, weight: .heavy, design: .rounded))
                        .foregroundStyle(color),
                    at: center,
                    anchor: .center
                )
            }

            func drawIconBadge(
                systemName: String,
                center: CGPoint,
                accent: Color,
                reveal: CGFloat,
                on sourceContext: GraphicsContext
            ) {
                let reveal = clamp01(reveal)
                guard reveal > 0.001 else { return }

                let scale = 0.70 + 0.30 * smoothStep(reveal)
                let size = CGSize(width: 28 * scale, height: 24 * scale)

                let rect = CGRect(
                    x: center.x - size.width / 2,
                    y: center.y - size.height / 2,
                    width: size.width,
                    height: size.height
                )

                let path = Path(roundedRect: rect, cornerRadius: size.height / 2)

                var localContext = sourceContext
                localContext.opacity = Double(smoothStep(reveal))

                glassFill(path, rect, accent: accent, in: localContext)

                localContext.draw(
                    Text(Image(systemName: systemName))
                        .font(.system(size: 11 * scale, weight: .bold))
                        .foregroundStyle(.white),
                    at: center,
                    anchor: .center
                )
            }

            func drawCornerBadge(
                _ text: String,
                center: CGPoint,
                reveal: CGFloat,
                on sourceContext: GraphicsContext
            ) {
                let reveal = clamp01(reveal)
                guard reveal > 0.001 else { return }

                let scale = 0.68 + 0.32 * smoothStep(reveal)
                let diameter = 22 * scale

                let rect = CGRect(
                    x: center.x - diameter / 2,
                    y: center.y - diameter / 2,
                    width: diameter,
                    height: diameter
                )

                var localContext = sourceContext
                localContext.opacity = Double(smoothStep(reveal))

                let path = Path(ellipseIn: rect)
                glassFill(path, rect, accent: nil, in: localContext)

                localContext.draw(
                    Text(verbatim: CircuitL10n.text(text))
                        .font(.system(size: 10 * scale, weight: .bold, design: .rounded))
                        .foregroundStyle(.white),
                    at: center,
                    anchor: .center
                )
            }

            let screenRect = zoomProgress > 0.01 || focusProgress > 0.01
                ? CGRect(x: -sceneRect.minX, y: -sceneRect.minY,
                    width: canvasSize.width, height: canvasSize.height)
                : CGRect(origin: .zero, size: size)

            let signature = "\(trackPoints.count):\(trackPoints.first?.x ?? 0):\(trackPoints.first?.y ?? 0)"
            let carMarkers = carAppearance.frame(points: carPoints, replay: replay, at: date,
                circuit: signature, movementTolerance: geometryCache.movementTolerance)
            let carRadius: CGFloat = min(11, 6 * sqrt(max(currentScale * focusMagnification, 1)))
            let drawingKey = CircuitStaticDrawingKey(geometry: geometryRevision,
                values: [Double(sceneRect.minX), Double(sceneRect.minY), Double(size.width), Double(size.height),
                    Double(drawingOrigin.x), Double(drawingOrigin.y),
                    Double(canvasSize.width), Double(canvasSize.height), trackProgress, pitLaneProgress,
                    paddockOpacity, zoomProgress, panX, garageOpacity, pitstopOpacity, sectorProgress,
                    straightModeProgress, controlLineProgress, cornerProgress, speedTrapProgress, overtakeProgress,
                    focusProgress, focusScale, focusAmount > 0 ? Double(focusScreen.x) : 0,
                    focusAmount > 0 ? Double(focusScreen.y) : 0,
                    Double(garageDisplayOffset.width), Double(garageDisplayOffset.height), Double(markerRevision)],
                colours: teamColoursHex)
            return AnyView(ZStack(alignment: .topLeading) {
                CircuitHalftoneBackground(isVisible: wallpaperIsVisible,
                    referenceSize: canvasSize, camera: wallpaperCamera)
                if CIRCUIT_MAP_BACKGROUND_ENABLED {
                    CircuitGeographicBackground(map: geographicMap,
                        camera: CGAffineTransform(a: sceneAffine.a, b: sceneAffine.b,
                            c: sceneAffine.c, d: sceneAffine.d,
                            tx: sceneAffine.tx + sceneRect.minX, ty: sceneAffine.ty + sceneRect.minY),
                        sourceCenter: CGPoint(x: geometryCache.sourceBounds.midX, y: geometryCache.sourceBounds.midY),
                        progress: geographicMapReveal, opacity: geographicMapOpacity).equatable()
                }
                if let sessionWeatherStore, let replay {
                    CircuitSessionWindLayer(store: sessionWeatherStore,
                        cursor: Date(timeIntervalSince1970: replay.timestamp(at: date)),
                        camera: wallpaperCamera, referenceSize: canvasSize,
                        active: wallpaperIsVisible && scenePhase != .background)
                }
                CircuitStaticDrawing(key: drawingKey) { context, _ in
                    context.translateBy(x: sceneRect.minX, y: sceneRect.minY)
                    let trackPath = sourceTrackPath.applying(sceneAffine)
                    let pitPath = sourcePitPath.applying(sceneAffine)
                    var markerHits: [CircuitMarkerHit] = []
                    var labelPlacer = OverlayLabelPlacer(screenBounds: screenRect)
            func recordMarker(_ source: CGPoint, _ label: String, _ center: CGPoint, _ reveal: CGFloat) {
                guard reveal > 0.2 else { return }
                for (index, point) in [transform(source), center].enumerated() {
                    markerHits.append(CircuitMarkerHit(rect: CGRect(x: point.x - 22, y: point.y - 22, width: 44, height: 44),
                        source: source, label: label, isLabel: index == 1))
                }
            }

            // ====================================================
            // LAYER 1 : PITLANE
            // ====================================================

            if pitLanePoints.count > 1, pitLaneProgress > 0.001 {
                let path = pitPath
                let trimmed = path.trimmedPath(
                    from: 0,
                    to: CGFloat(min(max(pitLaneProgress, 0), 1))
                )

                context.stroke(
                    trimmed,
                    with: .color(Color(white: 0.42)),
                    style: StrokeStyle(
                        lineWidth: pitLaneLineWidth,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
            }

            // ====================================================
            // LAYER 2 : TRACK
            // ====================================================

            if trackPoints.count > 1, trackProgress > 0.001 {
                let path = trackPath
                let trimmed = path.trimmedPath(
                    from: 0,
                    to: CGFloat(min(max(trackProgress, 0), 1))
                )

                context.stroke(
                    trimmed,
                    with: .color(Color(white: 0.82)),
                    style: StrokeStyle(
                        lineWidth: trackLineWidth,
                        lineCap: .round,
                        lineJoin: .round
                    )
                )
            }

            // ====================================================
            // LAYER 3 : OVERVIEW FILTERS
            // ====================================================
            //
            // Important performance rule:
            // sector / Straight Mode geometry is already computed before the
            // animation begins. During a frame we only transform points and
            // trim a Path, exactly like the main circuit animation.
            // ====================================================

            if trackProgress > 0.99, zoomProgress < 0.05 {

                // ------------------------------------------------
                // SECTORS
                // The 3 paths share the exact same progress, so they start
                // and finish simultaneously.
                // ------------------------------------------------

                if sectorProgress > 0.001 {
                    let progress = clamp01(CGFloat(sectorProgress))
                    let labelReveal = smoothStep((progress - 0.58) / 0.42)

                    for sector in sectorGeometries {
                        let color: Color
                        switch sector.name {
                        case "S1": color = .red
                        case "S2": color = .yellow
                        default: color = .blue
                        }

                        let fullPath = linePath(sector.points, closed: false)
                        let animatedPath = fullPath.trimmedPath(from: 0, to: progress)

                        context.stroke(
                            animatedPath,
                            with: .color(color.opacity(0.98)),
                            style: StrokeStyle(
                                lineWidth: max(4.5, trackLineWidth * 0.88),
                                lineCap: .round,
                                lineJoin: .round
                            )
                        )
                    }
                }

                // ------------------------------------------------
                // STRAIGHT MODE
                // The costly zone extraction + local normal calculation is
                // cached. Only a tiny screen-distance offset and trim remain.
                // ------------------------------------------------

                if straightModeProgress > 0.001 {
                    let progress = clamp01(CGFloat(straightModeProgress))
                    let offsetSource = 6.5 / sourceToScreenScale
                    let lineWidth: CGFloat = 3.2

                    for zone in straightModeGeometries {
                        guard zone.points.count > 1,
                              zone.points.count == zone.outsideNormals.count else {
                            continue
                        }

                        let fullPath = offsetLinePath(
                            points: zone.points,
                            normals: zone.outsideNormals,
                            offsetSource: offsetSource
                        )

                        let animatedPath = fullPath.trimmedPath(from: 0, to: progress)
                        let color: Color = zone.kind == .normal ? .red : .blue

                        context.stroke(
                            animatedPath,
                            with: .color(color),
                            style: StrokeStyle(
                                lineWidth: lineWidth,
                                lineCap: .round,
                                lineJoin: .round
                            )
                        )
                        if progress > 0.2 {
                            markerHits.append(CircuitMarkerHit(rect: animatedPath.boundingRect.insetBy(dx: -7, dy: -7),
                                source: zone.points[zone.points.count / 2],
                                label: zone.kind == .normal ? "Straight Mode" : "Low Drag", path: animatedPath))
                        }
                    }
                }

                // ------------------------------------------------
                // CONTROL LINE
                // ------------------------------------------------

                if controlLineProgress > 0.001,
                   let controlLineGeometry,
                   screenRect.insetBy(dx: -24, dy: -24).contains(transform(controlLineGeometry.source)) {
                    let reveal = smoothStep(CGFloat(controlLineProgress))
                    let anchor = transform(controlLineGeometry.source)
                    let tangent = controlLineGeometry.tangent
                    let normal = CGVector(dx: -tangent.dy, dy: tangent.dx)
                    let halfLength: CGFloat = 11

                    var lineContext = context
                    lineContext.opacity = Double(reveal)

                    var line = Path()
                    line.move(
                        to: CGPoint(
                            x: anchor.x - normal.dx * halfLength,
                            y: anchor.y - normal.dy * halfLength
                        )
                    )
                    line.addLine(
                        to: CGPoint(
                            x: anchor.x + normal.dx * halfLength,
                            y: anchor.y + normal.dy * halfLength
                        )
                    )

                    lineContext.stroke(
                        line,
                        with: .color(.white),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round)
                    )

                    let labelCenter = moved("Control Line", labelPlacer.place(
                        anchor: anchor,
                        primaryDirection: controlLineGeometry.outwardNormal,
                        labelSize: CGSize(width: 28, height: 24),
                        preferredDistance: 31
                    ), around: anchor)

                    recordMarker(controlLineGeometry.source, "Control Line", labelCenter, reveal)
                    drawIconBadge(
                        systemName: "flag.checkered",
                        center: labelCenter,
                        accent: .white,
                        reveal: reveal,
                        on: lifted("Control Line", labelCenter, context)
                    )
                }

                // ------------------------------------------------
                // SPEED TRAP
                // ------------------------------------------------

                if speedTrapProgress > 0.001,
                   let speedTrapGeometry,
                   screenRect.insetBy(dx: -24, dy: -24).contains(transform(speedTrapGeometry.source)) {
                    let reveal = smoothStep(CGFloat(speedTrapProgress))
                    let anchor = transform(speedTrapGeometry.source)
                    let outward = speedTrapGeometry.outwardNormal
                    let finalSize = badgeSize(for: "T")

                    let center = moved("Speed Trap", labelPlacer.place(
                        anchor: anchor,
                        primaryDirection: outward,
                        labelSize: finalSize,
                        preferredDistance: 30
                    ), around: anchor)

                    var connectorContext = context
                    connectorContext.opacity = Double(reveal)

                    let n = normalized(outward)
                    var connector = Path()
                    connector.move(to: anchor)
                    connector.addLine(
                        to: edgePoint(anchor, center, finalSize)
                    )

                    connectorContext.stroke(
                        connector,
                        with: .color(Color.orange.opacity(0.9)),
                        style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
                    )

                    connectorContext.fill(
                        Path(ellipseIn: CGRect(x: anchor.x - 3, y: anchor.y - 3, width: 6, height: 6)),
                        with: .color(.orange)
                    )

                    recordMarker(speedTrapGeometry.source, "Speed Trap", center, reveal)
                    drawBadge(
                        "T",
                        center: center,
                        accent: .orange,
                        reveal: reveal,
                        on: lifted("Speed Trap", center, context)
                    )
                }

                // ------------------------------------------------
                // OVERTAKE MARKERS
                // Already sorted by lap fraction during loadCircuit().
                // ------------------------------------------------

                if overtakeProgress > 0.001 {
                    for item in overtakeGeometries {
                        let reveal = sequentialReveal(
                            globalProgress: overtakeProgress,
                            lapFraction: item.lapFraction
                        )

                        let anchor = transform(item.source)
                        guard screenRect.insetBy(dx: -24, dy: -24).contains(anchor) else { continue }
                        let finalSize = badgeSize(for: item.label)

                        let center = moved(item.label, labelPlacer.place(
                            anchor: anchor,
                            primaryDirection: item.outwardNormal,
                            labelSize: finalSize,
                            preferredDistance: 33
                        ), around: anchor)

                        if reveal > 0.001 {
                            var connectorContext = context
                            connectorContext.opacity = Double(reveal)
                            let n = normalized(item.outwardNormal)

                            var connector = Path()
                            connector.move(to: anchor)
                            connector.addLine(
                                to: edgePoint(anchor, center, finalSize)
                            )

                            connectorContext.stroke(
                                connector,
                                with: .color(Color.purple.opacity(0.9)),
                                style: StrokeStyle(lineWidth: 1.4, lineCap: .round)
                            )

                            connectorContext.fill(
                                Path(ellipseIn: CGRect(x: anchor.x - 3, y: anchor.y - 3, width: 6, height: 6)),
                                with: .color(.purple)
                            )
                        }

                        recordMarker(item.source, item.label, center, reveal)
                        drawBadge(
                            item.label,
                            center: center,
                            accent: .purple,
                            reveal: reveal,
                            on: lifted(item.label, center, context)
                        )
                    }
                }

                // ------------------------------------------------
                // CORNERS
                // Already sorted by lap fraction. No nearest-point scan is
                // executed while the progressive reveal is animating.
                // ------------------------------------------------

                if cornerProgress > 0.001 {
                    for corner in cornerGeometries {
                        let reveal = sequentialReveal(
                            globalProgress: cornerProgress,
                            lapFraction: corner.lapFraction
                        )

                        let anchor = transform(corner.source)
                        guard screenRect.insetBy(dx: -24, dy: -24).contains(anchor) else { continue }
                        let center = moved("Corner " + corner.label, labelPlacer.place(
                            anchor: anchor,
                            primaryDirection: corner.outwardNormal,
                            labelSize: CGSize(width: 22, height: 22),
                            preferredDistance: 20
                        ), around: anchor)

                        if reveal > 0.001 {
                            var connectorContext = context
                            connectorContext.opacity = Double(reveal)
                            let n = normalized(corner.outwardNormal)

                            var connector = Path()
                            connector.move(to: anchor)
                            connector.addLine(
                                to: edgePoint(anchor, center, CGSize(width: 22, height: 22))
                            )

                            connectorContext.stroke(
                                connector,
                                with: .color(Color.white.opacity(0.46)),
                                style: StrokeStyle(lineWidth: 1, lineCap: .round)
                            )
                        }

                        recordMarker(corner.source, "Corner " + corner.label, center, reveal)
                        drawCornerBadge(
                            corner.label,
                            center: center,
                            reveal: reveal,
                            on: lifted("Corner " + corner.label, center, context)
                        )
                    }
                }
            }

            // ====================================================
            // LAYER 4 : GARAGE BUILDING
            // ====================================================

            if let building, paddockOpacity > 0.001 {
                let path = polygonPath(building.geometry.polygon, garageGeometry: true)

                var buildingContext = context
                buildingContext.opacity = paddockOpacity

                buildingContext.fill(
                    path,
                    with: .color(Color(white: 0.26))
                )

                buildingContext.stroke(
                    path,
                    with: .color(Color.white.opacity(0.28)),
                    style: StrokeStyle(lineWidth: 1)
                )
            }

            func drawFacilityText(_ label: String, polygons: [[CGPoint]],
                                  tangent: CGVector, colour: Color,
                                  maximumFont: CGFloat, normalFraction: CGFloat = 0.5,
                                  boundary: [CGPoint]? = nil, on sourceContext: GraphicsContext) {
                let points = polygons.flatMap { $0 }
                guard !label.isEmpty, points.count >= 3 else { return }
                var angle = atan2(tangent.dy, tangent.dx)
                // Names follow the box while remaining readable left-to-right.
                if angle > .pi / 2 { angle -= .pi }
                if angle < -.pi / 2 { angle += .pi }
                let u = CGVector(dx: cos(angle), dy: sin(angle))
                let v = CGVector(dx: -u.dy, dy: u.dx)
                let ts = points.map { $0.x * u.dx + $0.y * u.dy }
                let ns = points.map { $0.x * v.dx + $0.y * v.dy }
                guard let t0 = ts.min(), let t1 = ts.max(),
                      let n0 = ns.min(), let n1 = ns.max() else { return }
                let depth = max(0, n1 - n0 - 4)
                guard t1 - t0 > 2, depth > 1 else { return }
                let preferredNormal = n0 + (n1 - n0) * normalFraction
                let localPolygons = polygons.map { polygon in
                    polygon.map { CGPoint(x: $0.x * u.dx + $0.y * u.dy,
                                          y: $0.x * v.dx + $0.y * v.dy) }
                }
                let localBoundary = boundary?.map { CGPoint(x: $0.x * u.dx + $0.y * u.dy,
                                                            y: $0.x * v.dx + $0.y * v.dy) }
                let initialFont = min(maximumFont, depth * (normalFraction > 0.5 ? 0.2 : 0.3))
                // L-shaped groups, shared slots and walkways need a rectangle
                // INSIDE the occupied cells, rather than their bounding box.
                // Otherwise a name placed at the bounding centre is cut in half.
                func intervals(at y: CGFloat) -> [ClosedRange<CGFloat>] {
                    var spans: [ClosedRange<CGFloat>] = []
                    for polygon in localPolygons where polygon.count >= 3 {
                        var xs: [CGFloat] = []
                        for i in polygon.indices {
                            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
                            if (a.y <= y && b.y > y) || (b.y <= y && a.y > y) {
                                xs.append(a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y))
                            }
                        }
                        xs.sort()
                        for i in stride(from: 0, to: max(0, xs.count - 1), by: 2) {
                            spans.append(xs[i]...xs[i + 1])
                        }
                    }
                    spans.sort { $0.lowerBound < $1.lowerBound }
                    var merged: [ClosedRange<CGFloat>] = []
                    for span in spans {
                        if let last = merged.last, span.lowerBound <= last.upperBound + 0.25 {
                            merged[merged.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
                        } else { merged.append(span) }
                    }
                    if let boundary = localBoundary, boundary.count >= 3 {
                        var xs: [CGFloat] = []
                        for i in boundary.indices {
                            let a = boundary[i], b = boundary[(i + 1) % boundary.count]
                            if (a.y <= y && b.y > y) || (b.y <= y && a.y > y) {
                                xs.append(a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y))
                            }
                        }
                        xs.sort()
                        var boundarySpans: [ClosedRange<CGFloat>] = []
                        for i in stride(from: 0, to: max(0, xs.count - 1), by: 2) {
                            boundarySpans.append(xs[i]...xs[i + 1])
                        }
                        return merged.flatMap { a in boundarySpans.compactMap { b -> ClosedRange<CGFloat>? in
                            let lo = max(a.lowerBound, b.lowerBound), hi = min(a.upperBound, b.upperBound)
                            return hi > lo ? lo...hi : nil
                        } }
                    }
                    return merged
                }
                var best: CGRect?
                var bestScore: CGFloat = -.greatestFiniteMagnitude
                for heightFactor in [CGFloat(1.3), CGFloat(0.8)] {
                    let height = initialFont * heightFactor
                    for fraction in [normalFraction, 0.25, 0.375, 0.5, 0.625, 0.75] {
                        let nc = min(max(n0 + (n1 - n0) * fraction, n0 + height / 2 + 1), n1 - height / 2 - 1)
                        var safe = intervals(at: nc)
                        for level in [CGFloat(-0.5), CGFloat(-0.25), CGFloat(0.25), CGFloat(0.5)] {
                            let spans = intervals(at: nc + level * height)
                            safe = safe.flatMap { a in spans.compactMap { b -> ClosedRange<CGFloat>? in
                                let lo = max(a.lowerBound, b.lowerBound), hi = min(a.upperBound, b.upperBound)
                                return hi > lo ? lo...hi : nil
                            } }
                        }
                        for span in safe {
                            let width = span.upperBound - span.lowerBound - 6
                            let score = width * height - abs(nc - preferredNormal) * height * 0.1
                            if width > 1, score > bestScore {
                                bestScore = score
                                best = CGRect(x: span.lowerBound + 3, y: nc - height / 2, width: width, height: height)
                            }
                        }
                    }
                }
                guard let safeRect = best else { return }
                let center = CGPoint(x: safeRect.midX * u.dx + safeRect.midY * v.dx,
                                     y: safeRect.midX * u.dy + safeRect.midY * v.dy)
                // The safe rectangle already lies inside the occupied cells
                // and building. Draw text without transforming a polygon clip:
                // GraphicsContext text transforms otherwise crop the glyphs.
                var textContext = context
                textContext.opacity = sourceContext.opacity
                textContext.translateBy(x: center.x, y: center.y)
                textContext.rotate(by: .radians(Double(angle)))
                let font = min(initialFont, safeRect.height / 1.3)
                guard font > 0 else { return }
                let probe = textContext.resolve(Text(verbatim: label).font(.system(size: font, weight: .bold)))
                let measured = probe.measure(in: CGSize(width: 100000, height: 100000))
                let scale = min(1, safeRect.width / max(measured.width, 1), safeRect.height / max(measured.height, 1))
                // Fit the actual font, rather than scaling a clipped context.
                // Canvas.resolve requires Text; lineLimit returns some View.
                // The measured font already fits the full name on one line.
                let text: Text = Text(verbatim: label).font(.system(size: font * scale, weight: .bold))
                    .foregroundStyle(colour)
                textContext.draw(textContext.resolve(text), at: .zero, anchor: .center)
            }

            func facilityScreenTangent(_ geometry: FacilityGeometry, garage: Bool) -> CGVector {
                let center = FacilityGeometryHelper.center(of: geometry)
                let direction = building.flatMap { building in
                    FacilityGeometryHelper.ribbonTangent(building.geometry, near: center)
                        ?? FacilityGeometryHelper.localAxes(buildingPolygon: building.geometry.polygon,
                            pitLane: pitLanePoints)?.tangent
                } ?? CGVector(dx: cos(CGFloat(geometry.rotationRadians ?? 0)),
                              dy: sin(CGFloat(geometry.rotationRadians ?? 0)))
                let a = garage ? transformGarage(center) : transform(center)
                let next = CGPoint(x: center.x + direction.dx, y: center.y + direction.dy)
                let b = garage ? transformGarage(next) : transform(next)
                return CGVector(dx: b.x - a.x, dy: b.y - a.y)
            }

            // ====================================================
            // LAYER 5 : PITSTOP BOXES
            // ====================================================

            if pitstopOpacity > 0.001,
               zoomProgress > 0.98,
               let facilities = pitFacilities {
                for zone in facilities.pitstopZones {
                    guard let displayPolygon = FacilityGeometryHelper.pitstopDisplayPolygon(
                        zone: zone,
                        facilities: facilities,
                        pitLane: pitLanePoints,
                        buildingDisplayOffset: garageDisplayOffset,
                        pitLaneHalfWidthSource: pitLaneHalfWidthSource,
                        pitstopHalfStrokeSource: pitstopHalfStrokeSource,
                        safetySource: pitLaneSafetySource,
                        sideInsetSource: pitstopSideInsetSource
                    ) else {
                        continue
                    }

                    let path = polygonPath(displayPolygon)
                    let color = teamColor(zone.team)

                    var zoneContext = context
                    zoneContext.opacity = pitstopOpacity

                    zoneContext.fill(path, with: .color(color.opacity(0.76)))
                    zoneContext.stroke(
                        path,
                        with: .color(color),
                        style: StrokeStyle(
                            lineWidth: pitstopStrokeWidth,
                            lineCap: .round,
                            lineJoin: .round,
                            dash: [5, 3]
                        )
                    )

                    if let geometry = zone.geometry {
                        drawFacilityText(TeamNameHelper.displayName(zone.team),
                            polygons: [FacilityGeometryHelper.points(from: displayPolygon).map(transform)],
                            tangent: facilityScreenTangent(geometry, garage: false),
                            colour: textColor(for: zone.team), maximumFont: 10, on: zoneContext)
                    }
                }
            }

            // ====================================================
            // LAYER 6 : GARAGE GROUPS
            // ====================================================

            if garageOpacity > 0.001,
               let building,
               let facilities = pitFacilities {

                let buildingPath = polygonPath(
                    building.geometry.polygon,
                    garageGeometry: true
                )

                var garageContext = context
                garageContext.opacity = garageOpacity
                garageContext.clip(to: buildingPath)

                func screenGaragePoints(_ geometry: FacilityGeometry) -> [CGPoint] {
                    FacilityGeometryHelper
                        .points(from: geometry.polygon)
                        .map(transformGarage)
                }

                struct PendingGarageLabel {
                    let occupant: String
                    let polygons: [[CGPoint]]
                    let tangent: CGVector
                }
                var pendingGarageLabels: [PendingGarageLabel] = []

                // ----------------------------------------------------
                // PASS 1 : exact garage geometry
                // ----------------------------------------------------
                //
                // Every segment is painted first. This is important for
                // walkways/corridors: a non-team cell can sit between two
                // garage blocks belonging to the same team without changing
                // the team's label layer.
                // ----------------------------------------------------

                for group in garageGroups {
                    let color = teamColor(group.occupant)

                    var polygons: [[CGPoint]] = []
                    for garage in group.garages {
                        guard let geometry = garage.geometry else {
                            continue
                        }

                        let segmentPath = polygonPath(
                            geometry.polygon,
                            garageGeometry: true
                        )

                        garageContext.fill(
                            segmentPath,
                            with: .color(color)
                        )

                        // Normal garage boundaries remain dotted. When one
                        // physical slot is split in depth, the split boundary is
                        // drawn solid so the two occupants are immediately clear.
                        let borderStyle: StrokeStyle

                        if garage.isDepthSplit {
                            borderStyle = StrokeStyle(
                                lineWidth: 1,
                                lineCap: .round,
                                lineJoin: .round
                            )
                        } else {
                            borderStyle = StrokeStyle(
                                lineWidth: 1,
                                lineCap: .round,
                                lineJoin: .round,
                                dash: [3, 3]
                            )
                        }

                        garageContext.stroke(
                            segmentPath,
                            with: .color(Color.white.opacity(0.72)),
                            style: borderStyle
                        )

                        polygons.append(screenGaragePoints(geometry))
                    }
                    if let geometry = group.garages.compactMap(\.geometry).dropFirst(group.garages.count / 2).first
                        ?? group.garages.compactMap(\.geometry).first {
                        pendingGarageLabels.append(PendingGarageLabel(occupant: group.occupant,
                            polygons: polygons, tangent: facilityScreenTangent(geometry, garage: true)))
                    }
                }

                // Each name is measured in its local box axes and clipped
                // to its own cells, never to the entire building alone.
                for item in pendingGarageLabels {
                    drawFacilityText(TeamNameHelper.displayName(item.occupant),
                        polygons: item.polygons, tangent: item.tangent,
                        colour: textColor(for: item.occupant), maximumFont: 15,
                        boundary: screenGaragePoints(building.geometry), on: garageContext)
                }

                // Physical labels from JSON distinguish 1A / 1B; true depth
                // slices carrying the same label still receive one number.
                let labelledSegments = Dictionary(grouping: facilities.garageSegments.filter {
                    $0.geometry != nil && ($0.label != nil || $0.number != nil)
                }) { garage in
                    garage.label?.trimmingCharacters(in: .whitespacesAndNewlines)
                        ?? garage.number.map(String.init) ?? ""
                }
                for label in labelledSegments.keys.sorted() {
                    guard let segments = labelledSegments[label],
                          let geometry = segments.compactMap(\.geometry).first else { continue }
                    drawFacilityText(label, polygons: segments.compactMap(\.geometry).map(screenGaragePoints),
                        tangent: facilityScreenTangent(geometry, garage: true), colour: .white.opacity(0.94),
                        maximumFont: 10, normalFraction: 0.82,
                        boundary: screenGaragePoints(building.geometry), on: garageContext)
                }
            }

            var snapshot = CircuitSceneHitMap.Snapshot()
            snapshot.origin = CGPoint(x: sceneRect.minX + drawingOrigin.x,
                y: sceneRect.minY + drawingOrigin.y)
            snapshot.markers = markerHits
            snapshot.track = trackPath
            snapshot.pitLane = pitPath
            if let building { snapshot.garages = polygonPath(building.geometry.polygon, garageGeometry: true) }
            snapshot.trackWidth = trackLineWidth
            snapshot.pitWidth = pitLaneLineWidth
            // Caméra 2D exacte : la 3D en reprend le point de vue et ne fait que s'incliner.
            hitMap.updateCamera(sceneAffine, widths: CircuitStrokeWidths(track: trackLineWidth, pit: pitLaneLineWidth))
            hitMap.update(snapshot)
                }
                .equatable()
                ForEach(carMarkers) { marker in
                    let point = transform(marker.source)
                    CircuitCarNavigationDot(hex: marker.hex, firstInTeam: marker.firstInTeam,
                        radius: carRadius, reveal: marker.reveal, dataOpacity: marker.dataOpacity,
                        selected: marker.number == followedDriver)
                        .equatable()
                        .position(x: point.x + sceneRect.minX, y: point.y + sceneRect.minY)
                        .zIndex(marker.position == Int.max ? 1 : Double(1000 - marker.position))
                }
                // Parent camera animation is already sampled by this Animatable
                // view. Do not animate each dot's position for a second time.
                .transaction { $0.animation = nil }
            })
    }

    private func teamColor(_ name: String) -> Color {
        let key = TeamNameHelper.normalized(name)

        guard let hex = (teamColoursHex[key] ?? TeamNameHelper.defaultColoursHex[key]), !hex.isEmpty else {
            return Color(white: 0.34)
        }

        return Color(uiColor: UIColor(hex: hex))
    }

    private func textColor(for name: String) -> Color {
        let key = TeamNameHelper.normalized(name)

        guard let hex = (teamColoursHex[key] ?? TeamNameHelper.defaultColoursHex[key]), !hex.isEmpty else {
            return .white
        }

        let color = UIColor(hex: hex)

        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0

        guard color.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return .white
        }

        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        return luminance > 0.62 ? .black : .white
    }
}

// ============================================================
// MARK: - MAIN VIEW
// ============================================================


// ============================================================
// MARK: - LiveTiming locations and FIA calibration
