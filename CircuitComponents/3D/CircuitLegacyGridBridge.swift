import SwiftUI
import RealityKit
import Observation

/// F1ModelView owns ALL original behaviour. This bridge only exposes its
/// animated local scene to the circuit renderer, without a second RealityView.
@MainActor @Observable
final class CircuitLegacyGridBridge {
    var dataRevision = UUID()
    var sessionKey = 0
    var grid: [StartingGrid] = []
    var drivers: [Driver] = []
    var trackLengthKm: Double = 5
    var sceneRevision = UUID()
    var sourceRoot: Entity?
    var sourceCamera: Entity?
    var sourceCars: [Int: Entity] = [:]
    var sourceLights: [Entity] = []
    var sourceFinishLine: Entity?
    var removedDirectional: [(Entity, DirectionalLightComponent)] = []
    var originalIntensities: [ObjectIdentifier:Float] = [:]
    var carLength: Float = 1
    var carHeight: Float = 1
    var physicalCarLength: Float = 5.5
    var poleX: Float = 0
    var allowsPlayback = false
    var topDown = false
    var dragChanged: ((CGFloat) -> Void)?
    var dragEnded: ((CGFloat, CGFloat) -> Void)?
    var carTapped: ((Int) -> Void)?
    var backgroundTapped: (() -> Void)?
    var modelReady: (() -> Void)?

    func configure(session: Int, grid: [StartingGrid], drivers: [Driver], lengthKm: Double) {
        clear()
        sessionKey = session; self.grid = grid; self.drivers = drivers
        trackLengthKm = lengthKm; dataRevision = UUID()
    }
    func publish(root: Entity, camera: Entity?, cars: [Int: Entity], lights: [Entity],
                 finish: Entity?, length: Float, height: Float, poleX: Float, physicalLength: Float) {
        sourceRoot?.removeFromParent()
        sourceRoot = root; sourceCamera = camera; sourceCars = cars
        sourceLights = lights; sourceFinishLine = finish
        carLength = length; carHeight = height; self.poleX = poleX; physicalCarLength = physicalLength
        allowsPlayback = false; topDown = false
        // Keep the original graph in the same Scene so RealityKit's own move()
        // animations advance. It is never rendered and has no active camera.
        root.position = SIMD3<Float>(50000,0,50000)
        root.components.set(OpacityComponent(opacity: 0))
        camera?.components.remove(PerspectiveCameraComponent.self)
        removedDirectional = []; originalIntensities = [:]
        for light in lights {
            if let component = light.components[SpotLightComponent.self] {
                originalIntensities[ObjectIdentifier(light)] = component.intensity
            }
            if let component = light.components[DirectionalLightComponent.self] {
                removedDirectional.append((light,component))
                light.components.remove(DirectionalLightComponent.self)
            }
        }
        sceneRevision = UUID()
        modelReady?()
    }
    func waitForPresentation() async {
        while !Task.isCancelled && !allowsPlayback {
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
        }
    }
    func tapDriver(_ number: Int) {
        guard let position = grid.first(where: { $0.driverNumber == number })?.position else { return }
        carTapped?(position)
    }
    func clear() {
        sourceRoot?.removeFromParent()
        sourceRoot = nil; sourceCamera = nil; sourceCars = [:]; sourceLights = []
        sourceFinishLine = nil; removedDirectional = []; originalIntensities = [:]
        dragChanged = nil; dragEnded = nil; carTapped = nil; backgroundTapped = nil
        modelReady = nil
        allowsPlayback = false; topDown = false
        grid = []; drivers = []; sceneRevision = UUID()
    }
}
