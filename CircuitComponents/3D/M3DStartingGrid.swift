import Foundation
import RealityKit
import UIKit
import simd

/// Closed, metric polyline. In particular a grid crossing the spline seam must
/// continue *behind* the line, not jump forwards or use a straight world axis.
nonisolated struct M3DGridLoop {
    let points: [SIMD3<Float>]
    let distances: [Float]
    let length: Float
    init?(_ source: [SIMD3<Float>]) {
        var clean: [SIMD3<Float>] = []
        for var point in source {
            point.y = 0
            guard point.x.isFinite, point.z.isFinite else { continue }
            if let previous = clean.last, simd_distance(previous, point) < 0.001 { continue }
            clean.append(point)
        }
        guard clean.count > 2 else { return nil }
        if simd_distance(clean[0], clean[clean.count - 1]) > 0.001 { clean.append(clean[0]) }
        var accumulated: [Float] = [0]
        for index in 1..<clean.count {
            accumulated.append(accumulated[index - 1] + simd_distance(clean[index - 1], clean[index]))
        }
        guard let total = accumulated.last, total > 1 else { return nil }
        points = clean; distances = accumulated; length = total
    }
    func raceDirection(start: Float, corners: [Float]) -> Float {
        guard corners.count >= 3 else { return 1 }
        let markers = [start] + corners + [start]
        var positive: Float = 0, negative: Float = 0
        for index in 1..<markers.count {
            let delta = (markers[index]-markers[index-1]+length).truncatingRemainder(dividingBy: length)
            if delta > 0.5 && length-delta > 0.5 {
                positive += delta; negative += length-delta
            }
        }
        return positive <= negative ? 1 : -1
    }
    func nearestDistance(to point: SIMD3<Float>) -> Float {
        let flat = SIMD3<Float>(point.x, 0, point.z)
        var best = Float.greatestFiniteMagnitude, distance: Float = 0
        for index in 1..<points.count {
            let a = points[index - 1], delta = points[index] - a
            let t = min(1, max(0, simd_dot(flat - a, delta) / max(0.000001, simd_length_squared(delta))))
            let error = simd_length_squared(a + delta * t - flat)
            if error < best { best = error; distance = distances[index - 1] + t * simd_length(delta) }
        }
        return distance
    }
    func point(at value: Float) -> SIMD3<Float> {
        let wrapped = (value.truncatingRemainder(dividingBy: length) + length).truncatingRemainder(dividingBy: length)
        var low = 1, high = distances.count - 1
        while low < high {
            let middle = (low + high) / 2
            if distances[middle] < wrapped { low = middle + 1 } else { high = middle }
        }
        let t = (wrapped - distances[low - 1]) / max(0.000001, distances[low] - distances[low - 1])
        return points[low - 1] + (points[low] - points[low - 1]) * t
    }
    func tangent(at distance: Float) -> SIMD3<Float> {
        simd_normalize(point(at: distance + 1) - point(at: distance - 1))
    }
}

@MainActor
final class M3DStartingGrid {
    let root = Entity()
    private var bridge: CircuitLegacyGridBridge?
    private var environment: M3DEnvironment?
    private var loop: M3DGridLoop?
    private var start: Float = 0
    private var direction: Float = 1
    private var terrain = true
    private var sceneRevision: UUID?
    private var sourceRoot: Entity?
    private var cars: [(Int,Entity,Entity)] = []
    private var lights: [(Entity,Entity,DirectionalLightComponent?)] = []
    private var finish: (Entity,Entity)?
    private var carPoints: [Int:SIMD3<Float>] = [:]
    private var alpha: Float = 0
    private var approachTime: Float = 0
    private var approachFrom: CameraPose?
    private var approachDestination: CameraPose?
    private var dragging = false
    private var lastDrag: CGFloat = 0
    var isReady: Bool { bridge?.sourceRoot != nil }
    var ownsCamera: Bool { isReady }
    // The legacy rig supplies all car lighting in Grid, including overhead.
    var studioWeight: Float { isReady ? 1 : 0 }
    private(set) var focus: SIMD3<Float>?
    private(set) var fitDistance: Float = 200
    private(set) var initialYaw: Float = 0
    struct CameraPose {
        var transform: Transform
        var target: SIMD3<Float>
        var fieldOfView: Float
    }

    func update(_ snapshot: CircuitGridSnapshot?,circuit: FIACircuit,points: [CGPoint],
                environment: M3DEnvironment,terrain: Bool,sortGroup: ModelSortGroup,
                failure: @escaping (String)->Void,ready: @escaping ()->Void) {
        guard let snapshot else { clear(); return }
        let changed = bridge !== snapshot.legacy || self.terrain != terrain
        bridge = snapshot.legacy; self.environment = environment; self.terrain = terrain
        if changed || loop == nil {
            detachScene()
            loop = M3DGridLoop(points.map { environment.world($0,relief: false) })
            guard let loop else { failure("Starting grid: circuit geometry unavailable."); return }
            let line = circuit.controlLine.position
            start = loop.nearestDistance(to: environment.world(CGPoint(x: line.x,y: line.y),relief: false))
            let corners = (circuit.corners ?? []).sorted { $0.number<$1.number }.map {
                loop.nearestDistance(to: environment.world(CGPoint(x: $0.position.x,y: $0.position.y),relief: false))
            }
            direction = loop.raceDirection(start: start,corners: corners)
        }
        // A source scene may arrive after the annual map. CADisplayLink also
        // calls syncScene, so loading it never depends on SwiftUI animation.
        syncScene(sortGroup: sortGroup)
    }
    private var sortGroup: ModelSortGroup?
    private func syncScene(sortGroup: ModelSortGroup? = nil) {
        if let sortGroup { self.sortGroup = sortGroup }
        guard let bridge, let source = bridge.sourceRoot, let group = self.sortGroup else { return }
        guard sceneRevision != bridge.sceneRevision else { return }
        detachScene()
        sceneRevision = bridge.sceneRevision; sourceRoot = source
        root.addChild(source)
        // Source graph sits far outside the map; cloned meshes share their
        // GPU resources, only world transforms differ. No second renderer.
        for (position,original) in bridge.sourceCars {
            let car = original.clone(recursive: true)
            car.forEachInHierarchy { node in
                guard var model = node.components[ModelComponent.self] else { return }
                model.materials = model.materials.map { value in
                    guard var paint = value as? PhysicallyBasedMaterial else { return value }
                    paint.blending = .transparent(opacity: .init(floatLiteral: 1))
                    paint.readsDepth = true; paint.writesDepth = true
                    return paint
                }
                node.components.set(model)
                node.components.set(ModelSortGroupComponent(group: group,order: 60))
            }
            root.addChild(car); cars.append((position,original,car))
        }
        for original in bridge.sourceLights {
            let copied = original.clone(recursive: false)
            let removed = bridge.removedDirectional.first { $0.0 === original }?.1
            if let removed { copied.components.set(removed) }
            root.addChild(copied); lights.append((original,copied,removed))
        }
        if let original = bridge.sourceFinishLine {
            let copied = original.clone(recursive: true)
            copied.components.set(ModelSortGroupComponent(group: group,order: 50))
            root.addChild(copied); finish = (original,copied)
        }
        focus = map(local: SIMD3<Float>(bridge.poleX,0,0),onGrid: true).translation
        alpha = 0; approachTime = 0; approachFrom = nil; approachDestination = nil
        CircuitPerformanceDiagnostics.shared.log("GRID revision=original-controller-v1 cars=\(cars.count) legacyCamera=true legacyCompare=true legacyCards=true")
    }
    private func detachScene() {
        sourceRoot?.removeFromParent(); sourceRoot = nil
        root.children.removeAll(); cars = []; lights = []; finish = nil; carPoints = [:]
        sceneRevision = nil; approachFrom = nil; approachDestination = nil
    }
    private func clear() {
        if bridge == nil && sourceRoot == nil { return }
        bridge?.allowsPlayback = false
        detachScene(); bridge = nil; loop = nil; focus = nil
    }
    func stop() { clear() }
    /// Hauteur des roues au-dessus du terrain : sur le ruban par défaut, posées sur le sol de piste réel sinon.
    var surfaceLift: Float = 0.68
    /// Places relevées sur la vraie piste (M3DTrackGround) ; vide : disposition d'origine.
    var slots: [SIMD2<Float>] = []
    /// Position en x de la scène d'origine, en longueurs de voiture, de la place k (0 = P1) : voir gridPosition().
    private static func sourceRow(_ k: Int) -> Float { Float(k + 1) * 1.1 - (k % 2 == 1 ? 0.65 : 0) }
    /// Mètres au-delà de la distance de départ pour une abscisse d'origine : interpolé entre les places réelles.
    static func ahead(_ u: Float, slots: [SIMD2<Float>]) -> Float {
        var k = 0
        while k < slots.count - 2 && u > sourceRow(k + 1) { k += 1 }
        var a = k, b = k + 1
        // Avant P1 et après la dernière place : la pente moyenne d'une rangée.
        if u < sourceRow(0) { a = 0; b = 2 } else if u > sourceRow(slots.count - 1) { a = slots.count - 3; b = slots.count - 1 }
        let t = (u - sourceRow(a)) / (sourceRow(b) - sourceRow(a))
        return slots[a].x + (slots[b].x - slots[a].x) * t
    }
    private var scale: Float { guard let bridge else { return 1 }; return bridge.physicalCarLength/max(0.001,bridge.carLength) }
    /// `onGrid` : voiture ou projecteur, rangé du côté réel de sa place. La caméra garde son côté.
    private func map(local p: SIMD3<Float>,smoothHeight: Bool = false,onGrid: Bool = false) -> Transform {
        guard let bridge, let loop, let environment else { return Transform() }
        let real = slots.count > 2
        let distance = real ? start+direction*Self.ahead(p.x/max(0.001,bridge.carLength),slots: slots)
            : start-direction*(8+(p.x-bridge.poleX)*scale)
        var point = loop.point(at: distance)
        var behind = -direction*(loop.point(at: distance+6)-loop.point(at: distance-6)); behind.y = 0
        let xAxis = simd_length_squared(behind)>0.00001 ? simd_normalize(behind) : SIMD3<Float>(1,0,0)
        let up = SIMD3<Float>(0,1,0), zAxis = simd_cross(xAxis,up)
        var lateral = p.z*scale
        // La scène d'origine met P1 à droite (z négatif) : chaque côté reçoit celui de sa place réelle.
        if real && onGrid && abs(lateral) > 0.5 { lateral = (p.z < 0 ? 1 : -1)*slots[0].y }
        point += zAxis*lateral
        var ground: Float = 0
        if terrain {
            if smoothHeight {
                var weight: Float = 0
                for index in -6...6 {
                    let q = loop.point(at: distance+Float(index)), w = Float(7-abs(index))
                    ground += environment.terrain.height(east: q.x,north: -q.z)*w; weight += w
                }
                ground /= weight
            } else { ground = environment.terrain.height(east: point.x,north: -point.z) }
        }
        point.y = ground+surfaceLift+(p.y+bridge.carHeight/2)*scale
        var result = Transform(); result.translation = point
        result.rotation = simd_quatf(simd_float3x3(columns: (xAxis,up,zAxis)))
        return result
    }
    private func enabled(_ entity: Entity) -> Bool {
        var node: Entity? = entity
        while let current = node, current !== sourceRoot {
            if !current.isEnabled { return false }
            node = current.parent
        }
        return true
    }
    private func projectSource(_ source: Entity) -> Transform {
        let local = Transform(matrix: source.transformMatrix(relativeTo: sourceRoot))
        var result = map(local: local.translation,onGrid: true)
        result.rotation = result.rotation*local.rotation
        result.scale = local.scale*SIMD3<Float>(repeating: scale)
        return result
    }
    func animate(dt: Float,morph: Float,elevation: Float,exitProgress: Float) {
        syncScene()
        root.isEnabled = isReady && morph>0.98
        guard root.isEnabled else { return }
        alpha = min(1,alpha+dt/0.5)
        // Source root retains opacity zero; rendered copies inherit this fade.
        root.components.set(OpacityComponent(opacity: alpha*exitProgress))
        carPoints = [:]
        for (position,source,copy) in cars {
            copy.transform = projectSource(source)
            copy.isEnabled = enabled(source)
            if let opacity = source.components[OpacityComponent.self] { copy.components.set(opacity) }
            if let number = bridge?.grid.first(where: { $0.position==position })?.driverNumber {
                carPoints[number] = copy.position
            }
        }
        if let (source,copy) = finish {
            copy.transform = projectSource(source); copy.isEnabled = enabled(source)
            if let opacity = source.components[OpacityComponent.self] { copy.components.set(opacity) }
        }
    }
    func updateLights(realistic: Bool,visible: Bool) {
        syncScene()
        for (source,copy,removed) in lights {
            copy.transform = projectSource(source)
            copy.isEnabled = visible && enabled(source)
            if var component = source.components[SpotLightComponent.self] {
                // SpotLight attenuation is in scene units; scale the range and
                // flux to preserve the ORIGINAL illuminance in physical metres.
                component.attenuationRadius *= scale
                component.intensity *= scale*scale
                copy.components.set(component)
            } else if var component = removed {
                if let sibling = source.parent?.children.first(where: { $0.components[SpotLightComponent.self] != nil }),
                   let base = bridge?.originalIntensities[ObjectIdentifier(sibling)], base>0,
                   let current = sibling.components[SpotLightComponent.self]?.intensity {
                    component.intensity *= min(1,max(0,current/base))
                }
                copy.components.set(component)
            }
        }
    }
    func cameraPose(dt: Float,from transform: Transform,target: SIMD3<Float>,fieldOfView: Float) -> CameraPose? {
        syncScene()
        guard let bridge, let source = bridge.sourceCamera else { return nil }
        let local = Transform(matrix: source.transformMatrix(relativeTo: sourceRoot))
        var mapped = map(local: local.translation,smoothHeight: true)
        mapped.rotation = mapped.rotation*local.rotation
        let range = max(bridge.carLength*5,local.translation.y+bridge.carHeight/2)*scale
        let destination = CameraPose(transform: mapped,target: mapped.translation+mapped.rotation.act(SIMD3<Float>(0,0,-range)),fieldOfView: 68)
        if !bridge.allowsPlayback {
            if approachFrom == nil {
                approachFrom = CameraPose(transform: transform,target: target,fieldOfView: fieldOfView)
                approachDestination = destination; approachTime = 0
            }
            approachTime += dt
            let u = min(1,approachTime/2.4), t = u*u*u*(u*(u*6-15)+10)
            let origin = approachFrom ?? destination, end = approachDestination ?? destination
            let look = origin.target+(end.target-origin.target)*t
            let a = max(0.1,simd_distance(origin.transform.translation,origin.target))
            let b = max(0.1,simd_distance(end.transform.translation,end.target))
            var blended = origin.transform
            blended.rotation = simd_slerp(origin.transform.rotation,end.transform.rotation,t)
            blended.translation = look+blended.rotation.act(SIMD3<Float>(0,0,exp(log(a)*(1-t)+log(b)*t)))
            if u>=1 { bridge.allowsPlayback = true }
            return CameraPose(transform: blended,target: look,fieldOfView: origin.fieldOfView+(68-origin.fieldOfView)*t)
        }
        return destination
    }
    func beginRowScroll() -> Bool { dragging = bridge?.topDown == true; lastDrag = 0; return dragging }
    func dragRows(translationY: CGFloat) { if dragging { lastDrag = translationY; bridge?.dragChanged?(translationY) } }
    func endRowScroll(translationY: CGFloat,predictedTranslationY: CGFloat? = nil,cancelled: Bool = false) {
        if dragging {
            let value = cancelled ? lastDrag : translationY
            bridge?.dragEnded?(value,predictedTranslationY ?? value)
        }
        dragging = false
    }
    func interruptTour() -> Int? { bridge?.backgroundTapped?(); return nil }
    func nearestDriver(at point: CGPoint,project: (SIMD3<Float>)->CGPoint?) -> Int? {
        carPoints.compactMap { number,position -> (Int,CGFloat)? in
            guard let screen = project(position) else { return nil }
            let distance = hypot(screen.x-point.x,screen.y-point.y)
            return distance<35 ? (number,distance) : nil
        }.min { $0.1<$1.1 }?.0
    }
}
