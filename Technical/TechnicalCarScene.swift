import SwiftUI
import Combine
import UIKit
import Darwin
import CryptoKit
@preconcurrency import SceneKit

// Réglages de la vue 3D.
// Resource loading is independent of the retired prototype source file.
nonisolated enum TechnicalSceneLoadError: LocalizedError, Sendable {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let value): return value }
    }
}

nonisolated enum TechnicalSceneResources {
    static func url(_ name: String, extension fileExtension: String) throws -> URL {
        if let direct = Bundle.main.url(forResource: name, withExtension: fileExtension) { return direct }
        if let root = Bundle.main.resourceURL,
           let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) {
            let filename = name + "." + fileExtension
            var matches: [URL] = []
            for case let candidate as URL in enumerator where candidate.lastPathComponent == filename {
                matches.append(candidate)
            }
            if matches.count == 1 { return matches[0] }
        }
        throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: name + "." + fileExtension])
    }
}

@MainActor enum TechnicalCarSettings {
    // 0.10 = 10 % d’opacité, donc 90 % de transparence.
    static var unchangedPartsOpacity: CGFloat = 0.10
    // Number of nearest surface layers resolved per pixel; fixed during fades.
    static var transparencyLayers: Int = 12
    static var neighbourPartsOpacity: CGFloat = 0.01
    static var neighbourRadiusRatio: Float = 0.22
    static var focusFadeDuration: TimeInterval = 0.52
    static var teamTransitionDuration: TimeInterval = 0.50
    static var idleRotationDelay: TimeInterval = 10
    static var autoRotationSpeed: Float = 0.22 // radians par seconde
    static var autoRotationRamp: TimeInterval = 2.5
    static var rotationDamping: Float = 3.2 // Plus élevé = inertie plus courte.
    static var minimumZoom: Float = 0.35
    static var maximumZoom: Float = 2.5
}

// Constructed on one background task, then owned exclusively by the main actor.
// The package is never mutated while it crosses actor boundaries.
nonisolated final class TechnicalScenePackage: @unchecked Sendable {
    let scene: SCNScene
    let vehicle: SCNNode
    let geometryNodes: [(node: SCNNode, part: String)]
    let radius: Float
    init(scene: SCNScene, vehicle: SCNNode, geometryNodes: [(SCNNode, String)], radius: Float) {
        self.scene = scene; self.vehicle = vehicle
        self.geometryNodes = geometryNodes; self.radius = radius
    }
}

// Read OBJ records directly: general importers can merge all `o` records into one mesh.
// Global v/vn indices, negative indices and v//vn references are supported.
nonisolated struct TechnicalOBJVertexKey: Hashable {
    let position: Int
    let normal: Int
}

nonisolated final class TechnicalOBJMeshBuilder {
    let name: String
    private var vertices: [SCNVector3] = []
    private var normals: [SCNVector3] = []
    private var generatedNormals: [Bool] = []
    private var indices: [UInt32] = []
    private var lookup: [TechnicalOBJVertexKey: UInt32] = [:]

    init(name: String) { self.name = name }

    func addVertex(position: Int, normal: Int, point: SCNVector3, sourceNormal: SCNVector3?) throws -> UInt32 {
        let key = TechnicalOBJVertexKey(position: position, normal: normal)
        if let existing = lookup[key] { return existing }
        guard vertices.count < Int(UInt32.max) else {
            throw TechnicalSceneLoadError.message(TechnicalL10n.format("Too many vertices in part %@.", name))
        }
        let index = UInt32(vertices.count)
        vertices.append(point)
        normals.append(sourceNormal ?? SCNVector3Zero)
        generatedNormals.append(normal < 0)
        lookup[key] = index
        return index
    }

    func addTriangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
        indices.append(a); indices.append(b); indices.append(c)
        let ia = Int(a), ib = Int(b), ic = Int(c)
        if generatedNormals[ia] || generatedNormals[ib] || generatedNormals[ic] {
            let u = vertices[ib] - vertices[ia]
            let v = vertices[ic] - vertices[ia]
            let n = SCNVector3(u.y*v.z-u.z*v.y, u.z*v.x-u.x*v.z, u.x*v.y-u.y*v.x)
            for index in [ia, ib, ic] where generatedNormals[index] { normals[index] = normals[index] + n }
        }
    }

    func makeNode() -> SCNNode? {
        guard !indices.isEmpty else { return nil }
        for index in normals.indices {
            let n = normals[index]
            let magnitude = sqrt(n.x*n.x + n.y*n.y + n.z*n.z)
            normals[index] = magnitude > 0.000001 ? n * (1 / magnitude) : SCNVector3(0, 1, 0)
        }
        let vertexSource = SCNGeometrySource(vertices: vertices)
        let normalSource = SCNGeometrySource(normals: normals)
        let indexData: Data = indices.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return Data() }
            return Data(bytes: UnsafeRawPointer(base), count: buffer.count * MemoryLayout<UInt32>.stride)
        }
        let element = SCNGeometryElement(data: indexData, primitiveType: .triangles,
                                        primitiveCount: indices.count / 3, bytesPerIndex: MemoryLayout<UInt32>.stride)
        let geometry = SCNGeometry(sources: [vertexSource, normalSource], elements: [element])
        geometry.name = name
        let node = SCNNode(geometry: geometry)
        node.name = name
        return node
    }
}

nonisolated enum TechnicalOBJLoader {
    private static func readNodes(url: URL) throws -> [SCNNode] {
        var data = try Data(contentsOf: url, options: .mappedIfSafe)
        data.append(0) // Sentinel for strtof; no temporary String per coordinate or face.
        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) throws -> [SCNNode] in
            guard let base = raw.baseAddress else { return [] }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            let chars = base.assumingMemoryBound(to: CChar.self)
            let count = raw.count - 1
            var positions: [SCNVector3] = []; positions.reserveCapacity(count / 100)
            var sourceNormals: [SCNVector3] = []; sourceNormals.reserveCapacity(count / 100)
            var nodes: [SCNNode] = []; nodes.reserveCapacity(160)
            var builder = TechnicalOBJMeshBuilder(name: "OBJ_Unnamed")
            var explicitObjects = false
            var start = 0, lineNumber = 0

            func skipSpaces(_ cursor: inout Int, _ end: Int) {
                while cursor < end, bytes[cursor] == 32 || bytes[cursor] == 9 || bytes[cursor] == 13 { cursor += 1 }
            }
            func number(_ cursor: inout Int, _ end: Int) throws -> Float {
                skipSpaces(&cursor, end)
                guard cursor < end else { throw TechnicalSceneLoadError.message(TechnicalL10n.format("Missing OBJ coordinates at line %lld.", Int64(lineNumber))) }
                var next: UnsafeMutablePointer<CChar>?
                let value = strtof(chars.advanced(by: cursor), &next)
                guard let next else { throw TechnicalSceneLoadError.message(TechnicalL10n.string("Invalid OBJ coordinates.")) }
                let consumed = chars.distance(to: UnsafePointer(next))
                guard consumed > cursor, consumed <= end, value.isFinite else {
                    throw TechnicalSceneLoadError.message(TechnicalL10n.format("Invalid OBJ coordinates at line %lld.", Int64(lineNumber)))
                }
                cursor = consumed
                return value
            }
            func integer(_ cursor: inout Int, _ end: Int) throws -> Int {
                var negative = false
                if cursor < end, bytes[cursor] == 45 { negative = true; cursor += 1 }
                else if cursor < end, bytes[cursor] == 43 { cursor += 1 }
                let first = cursor
                var result = 0
                while cursor < end, bytes[cursor] >= 48, bytes[cursor] <= 57 {
                    let digit = Int(bytes[cursor] - 48)
                    guard result <= (Int.max - digit) / 10 else {
                        throw TechnicalSceneLoadError.message(TechnicalL10n.format("OBJ index too large at line %lld.", Int64(lineNumber)))
                    }
                    result = result * 10 + digit; cursor += 1
                }
                guard cursor > first, result != 0 else {
                    throw TechnicalSceneLoadError.message(TechnicalL10n.format("Invalid OBJ index at line %lld.", Int64(lineNumber)))
                }
                return negative ? -result : result
            }
            func resolve(_ value: Int, _ total: Int) throws -> Int {
                let index = value > 0 ? value - 1 : total + value
                guard index >= 0, index < total else {
                    throw TechnicalSceneLoadError.message(TechnicalL10n.format("OBJ index out of bounds at line %lld.", Int64(lineNumber)))
                }
                return index
            }
            while start < count {
                var end = start
                while end < count, bytes[end] != 10, bytes[end] != 35 { end += 1 }
                var nextLine = end
                while nextLine < count, bytes[nextLine] != 10 { nextLine += 1 }
                var cursor = start; start = nextLine + 1; lineNumber += 1
                skipSpaces(&cursor, end)
                guard cursor < end else { continue }
                let command = bytes[cursor]; cursor += 1
                if command == 118 { // v, vn; vt is deliberately ignored.
                    var isNormal = false
                    if cursor < end, bytes[cursor] == 110 { isNormal = true; cursor += 1 }
                    guard cursor < end, bytes[cursor] == 32 || bytes[cursor] == 9 else { continue }
                    let x = try number(&cursor, end), y = try number(&cursor, end), z = try number(&cursor, end)
                    if isNormal { sourceNormals.append(SCNVector3(x, y, z)) }
                    else { positions.append(SCNVector3(x, y, z)) }
                } else if command == 111 || command == 103 { // o, g
                    guard cursor == end || bytes[cursor] == 32 || bytes[cursor] == 9 else { continue }
                    if command == 103, explicitObjects { continue }
                    if command == 111 { explicitObjects = true }
                    if let node = builder.makeNode() { nodes.append(node) }
                    skipSpaces(&cursor, end)
                    var nameEnd = end
                    while nameEnd > cursor, bytes[nameEnd - 1] == 32 || bytes[nameEnd - 1] == 9 || bytes[nameEnd - 1] == 13 { nameEnd -= 1 }
                    let name = String(decoding: UnsafeBufferPointer(start: bytes.advanced(by: cursor), count: nameEnd - cursor), as: UTF8.self)
                    builder = TechnicalOBJMeshBuilder(name: name.isEmpty ? "OBJ_Unnamed" : name)
                } else if command == 102 { // f: triangulate as a fan without allocating a polygon array.
                    guard cursor < end, bytes[cursor] == 32 || bytes[cursor] == 9 else { continue }
                    var first: UInt32 = 0, previous: UInt32 = 0, vertexCount = 0
                    while true {
                        skipSpaces(&cursor, end)
                        if cursor >= end { break }
                        let position = try resolve(integer(&cursor, end), positions.count)
                        var normal = -1
                        if cursor < end, bytes[cursor] == 47 {
                            cursor += 1
                            // Texture coordinate index is unused, but preserve the second slash.
                            while cursor < end, bytes[cursor] != 47, bytes[cursor] != 32, bytes[cursor] != 9, bytes[cursor] != 13 { cursor += 1 }
                            if cursor < end, bytes[cursor] == 47 {
                                cursor += 1
                                if cursor < end, bytes[cursor] != 32, bytes[cursor] != 9, bytes[cursor] != 13 {
                                    normal = try resolve(integer(&cursor, end), sourceNormals.count)
                                }
                            }
                        }
                        guard cursor == end || bytes[cursor] == 32 || bytes[cursor] == 9 || bytes[cursor] == 13 else {
                            throw TechnicalSceneLoadError.message(TechnicalL10n.format("Invalid OBJ face at line %lld.", Int64(lineNumber)))
                        }
                        let index = try builder.addVertex(position: position, normal: normal,
                                                          point: positions[position],
                                                          sourceNormal: normal >= 0 ? sourceNormals[normal] : nil)
                        if vertexCount == 0 { first = index }
                        else if vertexCount >= 2 { builder.addTriangle(first, previous, index) }
                        previous = index; vertexCount += 1
                    }
                    guard vertexCount >= 3 else { throw TechnicalSceneLoadError.message(TechnicalL10n.format("Incomplete OBJ face at line %lld.", Int64(lineNumber))) }
                }
            }
            if let node = builder.makeNode() { nodes.append(node) }
            return nodes
        }
    }

    private static func cacheURL(for url: URL, expectedParts: [String]) -> URL? {
        guard let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let directory = folder.appendingPathComponent("TechnicalOBJCache", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let attributes = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let identity = "reader-v5-closed-tyres|\(url.lastPathComponent)|\(attributes.fileSize ?? 0)|\(attributes.contentModificationDate?.timeIntervalSince1970 ?? 0)|" + expectedParts.sorted().joined(separator: "|")
            let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
            return directory.appendingPathComponent(digest + ".scn")
        } catch { return nil } // A cache failure must never prevent OBJ loading.
    }

    static func load(url: URL, expectedParts: [String]) throws -> TechnicalScenePackage {
        let cache = cacheURL(for: url, expectedParts: expectedParts)
        var nodes: [SCNNode]?
        if let cache, let cached = try? SCNScene(url: cache, options: nil) {
            let candidates = cached.rootNode.childNodes
            let names = Set(candidates.compactMap(\.name))
            if !candidates.isEmpty, Set(expectedParts).isSubset(of: names),
               candidates.allSatisfy({ $0.geometry != nil }) {
                nodes = candidates
                for node in candidates { node.removeFromParentNode() }
            }
        }
        if nodes == nil {
            let parsed = try readNodes(url: url)
            nodes = parsed
            // Save before handing the scene to the main actor: no scene mutation races.
            if let cache {
                let stored = SCNScene()
                for node in parsed { stored.rootNode.addChildNode(node) }
                let temporary = cache.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".scn")
                if stored.write(to: temporary, options: nil, delegate: nil, progressHandler: nil) {
                    try? FileManager.default.removeItem(at: cache)
                    try? FileManager.default.moveItem(at: temporary, to: cache)
                }
                try? FileManager.default.removeItem(at: temporary)
                for node in parsed { node.removeFromParentNode() }
            }
        }
        let scene = SCNScene()
        let model = SCNNode()
        var meshes: [(SCNNode, String)] = []
        var found = Set<String>()
        for node in nodes ?? [] {
            model.addChildNode(node)
            if let name = node.name { found.insert(name); meshes.append((node, name)) }
        }
        let missing = Set(expectedParts).subtracting(found)
        guard missing.isEmpty, !meshes.isEmpty else {
            let examples = missing.sorted().prefix(3).joined(separator: ", ")
            throw TechnicalSceneLoadError.message(TechnicalL10n.format("%lld model parts found; %lld expected identifiers are missing: %@. Check that TechnicalCar.obj is the supplied model.", Int64(found.count), Int64(missing.count), examples))
        }
        let box = model.boundingBox
        let size = box.max - box.min
        let length = max(size.x, max(size.y, size.z))
        guard length.isFinite, length > 0 else {
            throw TechnicalSceneLoadError.message(TechnicalL10n.string("Invalid OBJ dimensions."))
        }
        model.position = -(box.min + box.max) * 0.5
        let pivot = SCNNode(); pivot.name = "TechnicalVehiclePivot"
        pivot.addChildNode(model); scene.rootNode.addChildNode(pivot)
        let radius = sqrt(size.x*size.x + size.y*size.y + size.z*size.z) * 0.5
        return TechnicalScenePackage(scene: scene, vehicle: pivot, geometryNodes: meshes, radius: radius)
    }
}

@MainActor final class TechnicalSceneState: ObservableObject {
    @Published private(set) var package: TechnicalScenePackage?
    @Published private(set) var isLoading = false
    @Published private(set) var error: String?
    private var generation = UUID()

    func loadIfNeeded(document: TechnicalFIAUpdatesDocument) async {
        await loadResource(name: document.modelResource, parts: document.modelParts)
    }
    private func loadResource(name: String, parts: [String]) async {
        guard package == nil, !isLoading else { return }
        isLoading = true; error = nil
        let ticket = UUID(); generation = ticket
        do {
            let url = try TechnicalSceneResources.url(name, extension: "obj")
            let prepared = try await Task.detached(priority: .userInitiated) {
                try TechnicalOBJLoader.load(url: url, expectedParts: parts)
            }.value
            guard generation == ticket else { return }
            package = prepared
        } catch { self.error = error.localizedDescription }
        isLoading = false
    }
}

@MainActor final class TechnicalSceneView: SCNView {
    var layoutChanged: ((CGSize) -> Void)?
    var interactionChanged: ((Bool) -> Void)?
    private(set) var hasActiveTouches = false
    private var surfaceRenderer: TechnicalDepthPeelRenderer?
    private var renderErrorLabel: UILabel?

    func installSurface(package: TechnicalScenePackage, camera: SCNNode) {
        stopSurface()
        do {
            let renderer = try TechnicalDepthPeelRenderer(package: package, camera: camera, frame: bounds)
            surfaceRenderer = renderer
            addSubview(renderer.metalView)
            renderer.requestRender()
        } catch {
            // Never silently fall back to the previous, incorrect transparency path.
            let label = UILabel(frame: bounds)
            label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            label.backgroundColor = .black; label.textColor = .white
            label.font = .preferredFont(forTextStyle: .caption1)
            label.textAlignment = .center; label.numberOfLines = 0
            label.text = "Rendu 3D : \(error.localizedDescription)"
            renderErrorLabel = label; addSubview(label)
            appLog("[TechnicalRenderer] initialization failed: \(error.localizedDescription)")
        }
    }
    func setPowerUnitInventory(_ inventory: TechnicalPUInventoryState?) {
        surfaceRenderer?.inventory = inventory
    }
    func requestRender() { surfaceRenderer?.requestRender() }
    func stopSurface() {
        surfaceRenderer?.stop(); surfaceRenderer = nil
        renderErrorLabel?.removeFromSuperview(); renderErrorLabel = nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        hasActiveTouches = true
        interactionChanged?(true)
        super.touchesBegan(touches, with: event)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        interactionChanged?(true)
        super.touchesMoved(touches, with: event)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        hasActiveTouches = event?.allTouches?.contains { $0.phase == .began || $0.phase == .moved || $0.phase == .stationary } ?? false
        interactionChanged?(false)
        super.touchesEnded(touches, with: event)
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        hasActiveTouches = false
        interactionChanged?(false)
        super.touchesCancelled(touches, with: event)
    }
    override func layoutSubviews() {
        super.layoutSubviews(); layoutChanged?(bounds.size)
    }
}

@MainActor struct TechnicalCarScene: UIViewRepresentable {
    let package: TechnicalScenePackage
    let team: any TechnicalCarTeamAppearance
    let isActive: Bool
    var translucentOpacity: CGFloat = TechnicalCarSettings.unchangedPartsOpacity
    var entranceProgress: Float = 1
    var entranceInProgress = false
    var powerUnitInventory: TechnicalPUInventoryState? = nil
    var selectedPart: String? = nil
    var selectionToken: UUID? = nil
    var selectionFocused = false
    var onAnchorChanged: ((CGPoint?) -> Void)? = nil
    let onTap: (String?, CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onTap: onTap) }

    func makeUIView(context: Context) -> TechnicalSceneView {
        let view = TechnicalSceneView(frame: .zero, options: [SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue])
        view.backgroundColor = .black
        view.isOpaque = true
        view.allowsCameraControl = false   // No SceneKit panning, translation, or default gestures.
        view.autoenablesDefaultLighting = false
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 60
        view.rendersContinuously = false
        let coordinator = context.coordinator
        coordinator.onAnchorChanged = onAnchorChanged
        coordinator.install(package, in: view)
        view.layoutChanged = { [weak coordinator] size in coordinator?.frameCamera(size) }
        view.interactionChanged = { [weak coordinator] stopMotion in coordinator?.registerInteraction(stopMotion: stopMotion) }
        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.rotate(_:)))
        pan.minimumNumberOfTouches = 1; pan.maximumNumberOfTouches = 1
        pan.delegate = coordinator
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tap(_:)))
        tap.require(toFail: pan)
        let pinch = UIPinchGestureRecognizer(target: coordinator, action: #selector(Coordinator.zoom(_:)))
        pinch.delegate = coordinator
        tap.require(toFail: pinch)
        view.addGestureRecognizer(pan); view.addGestureRecognizer(tap)
        view.addGestureRecognizer(pinch)
        coordinator.update(team: team, active: isActive, opacity: translucentOpacity)
        coordinator.setEntrance(progress: entranceProgress, isRunning: entranceInProgress)
        coordinator.setPowerUnitInventory(powerUnitInventory)
        return view
    }

    func updateUIView(_ view: TechnicalSceneView, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onAnchorChanged = onAnchorChanged
        context.coordinator.update(team: team, active: isActive, opacity: translucentOpacity)
        context.coordinator.setEntrance(progress: entranceProgress, isRunning: entranceInProgress)
        context.coordinator.syncSelection(selectedPart, token: selectionToken)
        context.coordinator.setFocus(selectionFocused)
        context.coordinator.setPowerUnitInventory(powerUnitInventory)
    }

    static func dismantleUIView(_ uiView: TechnicalSceneView, coordinator: Coordinator) {
        coordinator.stopIdleTimer()
        coordinator.restoreEntranceBasePose()
        coordinator.setPowerUnitInventory(nil)
        uiView.interactionChanged = nil
        uiView.layoutChanged = nil; uiView.isPlaying = false
        uiView.stopSurface()
        uiView.rendersContinuously = false; uiView.scene = nil
        coordinator.view = nil
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var view: TechnicalSceneView?
        var package: TechnicalScenePackage?
        var onTap: (String?, CGPoint) -> Void
        var onAnchorChanged: ((CGPoint?) -> Void)?
        private var focusStrength: Float = 0
        private var focusTarget: Float = 0
        private var neighbourWeights: [ObjectIdentifier: CGFloat] = [:]
        private var pendingHit: (part: String, node: SCNNode, localPoint: SCNVector3)?
        private var appliedSelectionToken: UUID?
        private var selectedNode: SCNNode?
        private var selectedLocalPoint = SCNVector3Zero
        private var selectedPartID: String?
        private var lastAnchor: CGPoint?
        private var angularVelocity = SIMD2<Float>.zero
        private var isDragging = false
        private var lastDragMovement: TimeInterval = 0
        private var camera = SCNNode()
        private var powerUnitInventory: TechnicalPUInventoryState?
        private var teamID: String?
        private var appearanceRevision: String?
        private var active = false
        private var yaw: Float = 0
        private var pitch: Float = 0
        private var zoomFactor: Float = 1
        private var entranceIsRunning = false
        private var entranceBaseScale = SCNVector3(1, 1, 1)
        private var idleTimer: Timer?
        private var lastInteraction = ProcessInfo.processInfo.systemUptime
        private var lastTick = ProcessInfo.processInfo.systemUptime
        private var appliedOpacity: CGFloat?
        private var displayedTeamColor: UIColor?
        private var transitionStartColor: UIColor?
        private var transitionTargetColor: UIColor?
        private var transitionElapsed: TimeInterval = 0.5
        private var transitionStarts: [ObjectIdentifier: CGFloat] = [:]
        private var transitionTargets: [ObjectIdentifier: CGFloat] = [:]
        private var renderedBaseOpacities: [ObjectIdentifier: CGFloat] = [:]
        private var teamMaterial: SCNMaterial?
        private var tyreMaterial: SCNMaterial?
        private let tyreParts: Set<String> = [
            "08_FrontWheels__Tyre_L", "08_FrontWheels__Tyre_R",
            "15_RearWheels__Tyre_L", "15_RearWheels__Tyre_R"
        ]
        private func isBlackWheelPart(_ part: String) -> Bool {
            // Only rubber. Rims, hubs and covers retain the team's colour.
            tyreParts.contains(part)
        }
        private var partHighlights = Set<String>()
        private var partNamesByNode: [ObjectIdentifier: String] = [:]

        init(onTap: @escaping (String?, CGPoint) -> Void) { self.onTap = onTap }

        func install(_ package: TechnicalScenePackage, in view: TechnicalSceneView) {
            self.package = package; self.view = view
            partNamesByNode.removeAll(keepingCapacity: true)
            for entry in package.geometryNodes {
                partNamesByNode[ObjectIdentifier(entry.node)] = entry.part
            }
            let scene = package.scene
            for name in ["TechnicalCamera", "TechnicalOverheadSpot", "TechnicalSoftFill"] {
                scene.rootNode.childNode(withName: name, recursively: false)?.removeFromParentNode()
            }
            camera.name = "TechnicalCamera"; camera.camera = SCNCamera()
            camera.camera?.fieldOfView = 42
            camera.camera?.projectionDirection = .vertical
            camera.camera?.automaticallyAdjustsZRange = false
            camera.camera?.wantsHDR = false
            camera.camera?.wantsExposureAdaptation = false
            scene.rootNode.addChildNode(camera)
            let spot = SCNNode(); spot.name = "TechnicalOverheadSpot"
            spot.light = SCNLight(); spot.light?.type = .spot
            spot.light?.intensity = 2200
            spot.light?.spotInnerAngle = 45; spot.light?.spotOuterAngle = 82
            spot.light?.attenuationStartDistance = 0
            spot.light?.attenuationEndDistance = CGFloat(package.radius * 6)
            spot.position = SCNVector3(0, package.radius * 2.1, 0)
            spot.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
            scene.rootNode.addChildNode(spot)
            let fill = SCNNode(); fill.name = "TechnicalSoftFill"
            fill.light = SCNLight(); fill.light?.type = .ambient; fill.light?.intensity = 350
            scene.rootNode.addChildNode(fill)
            scene.background.contents = UIColor.black
            view.scene = scene; view.pointOfView = camera
            yaw = package.vehicle.eulerAngles.y
            pitch = package.vehicle.eulerAngles.x
            frameCamera(view.bounds.size)
            view.installSurface(package: package, camera: camera)
        }

        func frameCamera(_ size: CGSize) {
            guard let package, size.width > 0, size.height > 0 else { return }
            let aspect = Float(size.width / size.height)
            let vertical = Float(42.0 * Double.pi / 180.0)
            let horizontal = 2 * atan(tan(vertical / 2) * aspect)
            let distance = package.radius / sin(min(vertical, horizontal) / 2) * 1.08 * zoomFactor
            camera.position = SCNVector3(-distance * 0.53, distance * 0.28, distance * 0.80)
            camera.look(at: SCNVector3Zero)
            // Fit the depth range to the car instead of wasting precision from 0.05 to 300.
            let actualDistance = sqrt(camera.position.x * camera.position.x
                                      + camera.position.y * camera.position.y
                                      + camera.position.z * camera.position.z)
            camera.camera?.zNear = Double(max(0.02, actualDistance - package.radius * 1.1))
            camera.camera?.zFar = Double(actualDistance + package.radius * 1.5)
            refreshSelectionAnchor()
            view?.requestRender()
        }

        func setEntrance(progress: Float, isRunning: Bool) {
            guard let package else { return }
            view?.isUserInteractionEnabled = !isRunning
            if isRunning {
                if !entranceIsRunning { entranceBaseScale = package.vehicle.scale }
                entranceIsRunning = true
                let p = min(1, max(0, progress))
                // Un scale nul rendrait la matrice inverse singulière dans Metal.
                // Au premier instant la vue est totalement transparente.
                let scale = max(0.0001, p)
                SCNTransaction.begin()
                SCNTransaction.disableActions = true
                package.vehicle.scale = SCNVector3(
                    entranceBaseScale.x * scale,
                    entranceBaseScale.y * scale,
                    entranceBaseScale.z * scale)
                package.vehicle.eulerAngles = SCNVector3(pitch, yaw + 2 * .pi * p, 0)
                SCNTransaction.commit()
                registerInteraction()
                view?.requestRender()
            } else if entranceIsRunning {
                restoreEntranceBasePose()
                registerInteraction()
                view?.requestRender()
            }
        }

        func restoreEntranceBasePose() {
            guard entranceIsRunning, let package else { return }
            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            package.vehicle.scale = entranceBaseScale
            package.vehicle.eulerAngles = SCNVector3(pitch, yaw, 0)
            SCNTransaction.commit()
            entranceIsRunning = false
        }

        func update(team: any TechnicalCarTeamAppearance, active: Bool, opacity requestedOpacity: CGFloat) {
            if self.active != active {
                self.active = active
                if active { startIdleTimer() } else { stopIdleTimer() }
            }
            view?.isPlaying = false
            let opacity = min(1, max(0, requestedOpacity))
            let highlights = team.highlightedParts
            guard teamID != team.id || appliedOpacity != opacity || partHighlights != highlights
                    || appearanceRevision != team.appearanceRevision, let package else { return }
            if teamID == team.id && partHighlights == highlights && appearanceRevision == team.appearanceRevision {
                // Follow the slider immediately without rebuilding materials, resetting
                // the current selection, or restarting the team colour transition.
                appliedOpacity = opacity
                for (node, part) in package.geometryNodes where !partHighlights.contains(part) {
                    let key = ObjectIdentifier(node)
                    renderedBaseOpacities[key] = opacity
                    transitionStarts[key] = opacity
                    transitionTargets[key] = opacity
                }
                registerInteraction()
                applyFocusOpacity()
                view?.requestRender()
                return
            }
            let hadAppearance = teamID != nil
            let destination = UIColor(technicalHex: team.colorHex)
            let startingColor = displayedTeamColor ?? destination
            transitionStartColor = startingColor
            transitionTargetColor = destination
            transitionElapsed = hadAppearance ? 0 : max(0.01, TechnicalCarSettings.teamTransitionDuration)
            displayedTeamColor = startingColor
            transitionStarts.removeAll(keepingCapacity: true)
            transitionTargets.removeAll(keepingCapacity: true)
            renderedBaseOpacities.removeAll(keepingCapacity: true)
            for (node, part) in package.geometryNodes {
                let key = ObjectIdentifier(node)
                let target: CGFloat = highlights.contains(part) ? 1 : opacity
                // Capture the actual rendered alpha, including any local focus fade.
                // A second team change can safely interrupt a transition in progress.
                let start = hadAppearance ? node.opacity : target
                transitionStarts[key] = start
                transitionTargets[key] = target
                renderedBaseOpacities[key] = start
            }
            teamID = team.id; appliedOpacity = opacity
            appearanceRevision = team.appearanceRevision
            partHighlights = highlights
            focusStrength = 0; focusTarget = 0
            neighbourWeights.removeAll(keepingCapacity: true)
            registerInteraction()

            func material(name: String, color: UIColor, rubber: Bool = false) -> SCNMaterial {
                let result = SCNMaterial()
                result.name = name; result.diffuse.contents = color
                result.lightingModel = .blinn
                result.specular.contents = UIColor(white: rubber ? 0.025 : 0.15, alpha: 1)
                result.shininess = rubber ? 0.08 : 0.35
                // These materials carry appearance data for Metal. Surface ordering
                // and compositing are performed per pixel by depth peeling.
                result.transparency = 1
                return result
            }
            // Reuse material instances across teams. Only RGB and node alpha animate.
            if teamMaterial == nil {
                teamMaterial = material(name: "TechnicalTeam", color: startingColor)
            }
            teamMaterial?.diffuse.contents = startingColor
            if tyreMaterial == nil {
                tyreMaterial = material(name: "TechnicalTyreBlack",
                                        color: UIColor(white: 0.018, alpha: 1), rubber: true)
            }
            for (node, part) in package.geometryNodes {
                node.categoryBitMask = partHighlights.contains(part) ? 3 : 1
                node.castsShadow = false
            }
            applyFocusOpacity()
            view?.requestRender()
        }

        private func advanceTeamTransition(_ elapsed: TimeInterval) {
            let duration = max(0.01, TechnicalCarSettings.teamTransitionDuration)
            guard transitionElapsed < duration,
                  let start = transitionStartColor, let target = transitionTargetColor else { return }
            transitionElapsed = min(duration, transitionElapsed + elapsed)
            let progress = CGFloat(transitionElapsed / duration)
            let blend = progress * progress * (3 - 2 * progress)
            var sr: CGFloat = 0, sg: CGFloat = 0, sb: CGFloat = 0, sa: CGFloat = 1
            var tr: CGFloat = 0, tg: CGFloat = 0, tb: CGFloat = 0, ta: CGFloat = 1
            start.getRed(&sr, green: &sg, blue: &sb, alpha: &sa)
            target.getRed(&tr, green: &tg, blue: &tb, alpha: &ta)
            let color = UIColor(red: sr + (tr-sr)*blend, green: sg + (tg-sg)*blend,
                                blue: sb + (tb-sb)*blend, alpha: 1)
            SCNTransaction.begin(); SCNTransaction.disableActions = true
            displayedTeamColor = color
            teamMaterial?.diffuse.contents = color
            for (key, targetAlpha) in transitionTargets {
                let from = transitionStarts[key] ?? targetAlpha
                renderedBaseOpacities[key] = from + (targetAlpha-from)*blend
            }
            applyFocusOpacity()
            SCNTransaction.commit()
            view?.requestRender()
        }

        private func refreshAppearanceRouting() {
            guard let package, let teamMaterial, let tyreMaterial else { return }
            for (node, part) in package.geometryNodes {
                let material = isBlackWheelPart(part) ? tyreMaterial : teamMaterial
                if node.geometry?.firstMaterial !== material { node.geometry?.materials = [material] }
                // Retained for SceneKit hit testing; visible ordering is per pixel.
                node.renderingOrder = 0
            }
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            (gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UIPinchGestureRecognizer)
                || (gestureRecognizer is UIPinchGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer)
        }

        func setPowerUnitInventory(_ inventory: TechnicalPUInventoryState?) {
            if powerUnitInventory !== inventory { powerUnitInventory?.renderRequested = nil }
            powerUnitInventory = inventory
            view?.setPowerUnitInventory(inventory)
            inventory?.renderRequested = { [weak self] in
                guard let self else { return }
                if self.powerUnitInventory?.isVisible == true { self.registerInteraction() }
                self.view?.requestRender()
            }
            if inventory?.isVisible == true { registerInteraction() }
            view?.requestRender()
        }

        func registerInteraction(stopMotion: Bool = true) {
            lastInteraction = ProcessInfo.processInfo.systemUptime
            if stopMotion { angularVelocity = .zero }
        }

        private func startIdleTimer() {
            stopIdleTimer()
            registerInteraction()
            lastTick = lastInteraction
            let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.advanceIdleRotation() }
            }
            idleTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        }

        func stopIdleTimer() {
            idleTimer?.invalidate()
            idleTimer = nil
            angularVelocity = .zero
            isDragging = false
        }

        private func advanceIdleRotation() {
            let now = ProcessInfo.processInfo.systemUptime
            let gap = now - lastTick
            let elapsed = min(0.1, max(0, gap))
            lastTick = now
            if gap > 1 { registerInteraction() } // Resume with a fresh delay after suspension.
            guard active, let package, let view else { return }
            // Appearance transitions also progress while the car is stationary or held.
            advanceTeamTransition(elapsed)
            advanceFocusFade(elapsed)
            // L'introduction possède la rotation jusqu'à la fin des deux tours.
            if entranceIsRunning { return }
            if let inventory = powerUnitInventory, inventory.isVisible {
                if view.window != nil, UIApplication.shared.applicationState != .background {
                    inventory.advanceRotation(elapsed)
                    view.requestRender()
                }
                return
            }
            // An unmoving finger also suspends automatic rotation.
            let gestureInProgress = view.gestureRecognizers?.contains {
                $0.state == .began || $0.state == .changed
            } ?? false
            guard !view.hasActiveTouches, !gestureInProgress,
                  view.window != nil,
                  UIApplication.shared.applicationState != .background else {
                registerInteraction()
                return
            }
            var moved = false
            if !isDragging, abs(angularVelocity.x) + abs(angularVelocity.y) > 0.001 {
                let damping = max(0.01, TechnicalCarSettings.rotationDamping)
                let decay = exp(-damping * Float(elapsed))
                let integral = (1 - decay) / damping
                yaw += angularVelocity.x * integral
                let proposedPitch = pitch + angularVelocity.y * integral
                pitch = min(1.15, max(-1.0, proposedPitch))
                if pitch != proposedPitch { angularVelocity.y = 0 }
                angularVelocity *= decay
                moved = true
            } else { angularVelocity = .zero }
            let idle = now - lastInteraction - TechnicalCarSettings.idleRotationDelay
            if idle > 0 {
                let duration = max(0.01, TechnicalCarSettings.autoRotationRamp)
                let progress = Float(min(1, idle / duration))
                let ramp = progress * progress * (3 - 2 * progress)
                yaw += Float(elapsed) * TechnicalCarSettings.autoRotationSpeed * ramp
                moved = true
            }
            if moved {
                yaw = yaw.truncatingRemainder(dividingBy: 2 * Float.pi)
                package.vehicle.eulerAngles = SCNVector3(pitch, yaw, 0)
                refreshSelectionAnchor()
                view.requestRender()
            }
        }

        @objc func zoom(_ gesture: UIPinchGestureRecognizer) {
            guard active, powerUnitInventory?.isVisible != true, let view else { return }
            registerInteraction()
            guard gesture.scale.isFinite, gesture.scale > 0 else { return }
            zoomFactor = min(TechnicalCarSettings.maximumZoom,
                             max(TechnicalCarSettings.minimumZoom, zoomFactor / Float(gesture.scale)))
            gesture.scale = 1
            frameCamera(view.bounds.size)
        }

        @objc func rotate(_ gesture: UIPanGestureRecognizer) {
            guard active, powerUnitInventory?.isVisible != true, let package, let view else { return }
            registerInteraction()
            switch gesture.state {
            case .began:
                isDragging = true
            case .changed:
                let movement = gesture.translation(in: view)
                yaw += Float(movement.x) * 0.008
                pitch = min(1.15, max(-1.0, pitch + Float(movement.y) * 0.008))
                lastDragMovement = ProcessInfo.processInfo.systemUptime
            case .ended:
                isDragging = false
                if ProcessInfo.processInfo.systemUptime - lastDragMovement < 0.12 {
                    let velocity = gesture.velocity(in: view)
                    angularVelocity = SIMD2(min(4, max(-4, Float(velocity.x) * 0.008)),
                                            min(2.5, max(-2.5, Float(velocity.y) * 0.008)))
                }
            case .cancelled, .failed:
                isDragging = false
            default: break
            }
            package.vehicle.eulerAngles = SCNVector3(pitch, yaw, 0)
            gesture.setTranslation(.zero, in: view)
            refreshSelectionAnchor()
            view.requestRender()
        }

        func syncSelection(_ part: String?, token: UUID?) {
            guard part != selectedPartID || token != appliedSelectionToken else { return }
            appliedSelectionToken = token
            if let part, let hit = pendingHit, hit.part == part {
                selectedNode = hit.node; selectedLocalPoint = hit.localPoint
                selectedPartID = part; lastAnchor = nil; pendingHit = nil
                rebuildNeighbourWeights()
                // Publish the latest projection after UIViewRepresentable has updated.
                Task { @MainActor [weak self] in self?.refreshSelectionAnchor() }
            } else {
                if part == nil { pendingHit = nil }
                selectedNode = nil; selectedPartID = nil; lastAnchor = nil
                neighbourWeights.removeAll(keepingCapacity: true)
                focusTarget = 0; focusStrength = 0
                applyFocusOpacity()
            }
        }

        func setFocus(_ focused: Bool) {
            focusTarget = focused && selectedNode != nil ? 1 : 0
        }

        private func rebuildNeighbourWeights() {
            guard let selectedNode, let package else { return }
            let world = selectedNode.convertPosition(selectedLocalPoint, to: nil)
            let radius = max(0.001, package.radius * TechnicalCarSettings.neighbourRadiusRatio)
            neighbourWeights.removeAll(keepingCapacity: true)
            for (node, part) in package.geometryNodes where !partHighlights.contains(part) {
                let point = node.convertPosition(world, from: nil)
                let box = node.boundingBox
                // Distance to the surface bounding box, not only the object's centre:
                // long bodywork and floor parts can also surround the selected piece.
                let dx = max(box.min.x - point.x, max(0, point.x - box.max.x))
                let dy = max(box.min.y - point.y, max(0, point.y - box.max.y))
                let dz = max(box.min.z - point.z, max(0, point.z - box.max.z))
                let distance = sqrt(dx*dx + dy*dy + dz*dz)
                if distance < radius {
                    neighbourWeights[ObjectIdentifier(node)] = 1
                }
            }
        }

        private func advanceFocusFade(_ elapsed: TimeInterval) {
            guard focusStrength != focusTarget else { return }
            let step = Float(elapsed / max(0.01, TechnicalCarSettings.focusFadeDuration))
            if focusStrength < focusTarget { focusStrength = min(focusTarget, focusStrength + step) }
            else { focusStrength = max(focusTarget, focusStrength - step) }
            applyFocusOpacity()
            view?.requestRender()
        }

        private func applyFocusOpacity() {
            guard let package else { return }
            let base = appliedOpacity ?? min(1, max(0, TechnicalCarSettings.unchangedPartsOpacity))
            let nearby = min(base, max(0, TechnicalCarSettings.neighbourPartsOpacity))
            let t = CGFloat(focusStrength)
            let eased = t * t * (3 - 2 * t)
            SCNTransaction.begin(); SCNTransaction.disableActions = true
            for (node, part) in package.geometryNodes {
                let key = ObjectIdentifier(node)
                let baseline = renderedBaseOpacities[key] ?? (partHighlights.contains(part) ? 1 : base)
                if partHighlights.contains(part) {
                    node.opacity = baseline // Team fade only; other modified parts ignore local focus.
                } else {
                    let weight = neighbourWeights[key] ?? 0
                    let focused = min(baseline, nearby)
                    node.opacity = baseline + (focused - baseline) * eased * weight
                }
            }
            refreshAppearanceRouting()
            SCNTransaction.commit()
        }

        private func refreshSelectionAnchor() {
            guard let node = selectedNode, let view else { return }
            let world = node.convertPosition(selectedLocalPoint, to: nil)
            let projected = view.projectPoint(world)
            let point = CGPoint(x: CGFloat(projected.x), y: CGFloat(projected.y))
            let visible = projected.z >= 0 && projected.z <= 1
                && view.bounds.insetBy(dx: -8, dy: -8).contains(point)
            if !visible {
                if lastAnchor != nil { lastAnchor = nil; onAnchorChanged?(nil) }
            } else if lastAnchor == nil || hypot(point.x - lastAnchor!.x, point.y - lastAnchor!.y) > 0.5 {
                lastAnchor = point
                onAnchorChanged?(point)
            }
        }

        @objc func tap(_ gesture: UITapGestureRecognizer) {
            guard powerUnitInventory?.isVisible != true else { return }
            guard active, powerUnitInventory?.isVisible != true, let view else { return }
            registerInteraction()
            let point = gesture.location(in: view)
            let options: [SCNHitTestOption: Any] = [
                SCNHitTestOption.categoryBitMask: NSNumber(value: 2),
                SCNHitTestOption.searchMode: NSNumber(value: SCNHitTestSearchMode.all.rawValue),
                SCNHitTestOption.ignoreHiddenNodes: NSNumber(value: true),
                SCNHitTestOption.backFaceCulling: NSNumber(value: false)
            ]
            let hits: [SCNHitTestResult] = view.hitTest(point, options: options)
            for hit in hits {
                guard let part = mappedPart(for: hit.node) else { continue }
                guard partHighlights.contains(part) else { continue }
                // Defer retargeting until the old callout has finished closing.
                // The existing dot remains attached to the old piece in the meantime.
                pendingHit = (part, hit.node, hit.localCoordinates)
                onTap(part, point)
                return
            }
            pendingHit = nil
            // Retain the tracked point while SwiftUI plays the dismissal sequence.
            // syncSelection(nil) releases it once the dot has disappeared.
            onTap(nil, point)
        }

        private func mappedPart(for hitNode: SCNNode) -> String? {
            var current: SCNNode? = hitNode
            while let node = current {
                if let part = partNamesByNode[ObjectIdentifier(node)] { return part }
                current = node.parent
            }
            return nil
        }
    }
}

private extension SCNVector3 {
    nonisolated static func + (a: SCNVector3, b: SCNVector3) -> SCNVector3 { SCNVector3(a.x+b.x, a.y+b.y, a.z+b.z) }
    nonisolated static prefix func - (a: SCNVector3) -> SCNVector3 { SCNVector3(-a.x, -a.y, -a.z) }
    nonisolated static func - (a: SCNVector3, b: SCNVector3) -> SCNVector3 { SCNVector3(a.x-b.x, a.y-b.y, a.z-b.z) }
    nonisolated static func * (a: SCNVector3, b: Float) -> SCNVector3 { SCNVector3(a.x*b, a.y*b, a.z*b) }
}

extension UIColor {
    convenience init(technicalHex: String) {
        let text = technicalHex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let value = UInt64(text, radix: 16) ?? 0x40BCD8
        self.init(red: CGFloat((value >> 16) & 255)/255,
                  green: CGFloat((value >> 8) & 255)/255,
                  blue: CGFloat(value & 255)/255, alpha: 1)
    }
}
