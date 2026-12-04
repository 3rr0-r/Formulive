import Foundation
import Dispatch
import UIKit
import MetalKit
import simd
@preconcurrency import SceneKit

// Fixed, per-pixel depth peeling. SceneKit remains responsible for the scene,
// camera, gestures and hit testing; it no longer composites the visible car.
// No object-centre sorting, opacity threshold or transparent/opaque queue switch.
@MainActor final class TechnicalDepthPeelRenderer: NSObject, MTKViewDelegate {
    let metalView: MTKView
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let peelPipeline: MTLRenderPipelineState
    private let accumulatePipeline: MTLRenderPipelineState
    private let presentPipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let package: TechnicalScenePackage
    private let camera: SCNNode
    var inventory: TechnicalPUInventoryState?
    private var meshes: [Mesh] = []
    private var vehicleLength: Float = 1
    private var componentBounds: [TechnicalPUInventoryCategory: Bounds] = [:]
    private var depths: [MTLTexture] = []
    private var layerColor: MTLTexture?
    private var accumulatedColor: MTLTexture?
    private var targetSize = SIMD2<Int>(0, 0)
    private let inFlight = DispatchSemaphore(value: 2)
    private var redrawPending = false

    private struct Vertex {
        var position: SIMD3<Float>
        var normal: SIMD3<Float>
    }
    private struct Uniforms {
        var model: simd_float4x4
        var viewProjection: simd_float4x4
        var colorOpacity: SIMD4<Float>
        var cameraPosition: SIMD4<Float>
        var lightPosition: SIMD4<Float>
        var lightDirection: SIMD4<Float>
        var screenClip: SIMD4<Float>
        var parameters: SIMD4<Float>
    }
    private struct Mesh {
        let node: SCNNode
        let vertices: MTLBuffer
        let indices: MTLBuffer
        let indexCount: Int
        let rubber: Bool
        let category: TechnicalPUInventoryCategory?
    }
    private enum Failure: LocalizedError {
        case message(String)
        nonisolated var errorDescription: String? {
            switch self { case .message(let message): return message }
        }
    }

    init(package: TechnicalScenePackage, camera: SCNNode, frame: CGRect) throws {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else {
            throw Failure.message(TechnicalL10n.string("Metal is unavailable on this device."))
        }
        self.device = device; self.queue = queue
        self.package = package; self.camera = camera
        let surface = MTKView(frame: frame, device: device)
        surface.colorPixelFormat = .bgra8Unorm
        surface.depthStencilPixelFormat = .invalid
        surface.isOpaque = true; surface.backgroundColor = .black
        surface.clearColor = MTLClearColorMake(0, 0, 0, 1)
        surface.isUserInteractionEnabled = false
        surface.isPaused = true; surface.enableSetNeedsDisplay = true
        surface.preferredFramesPerSecond = 60
        surface.framebufferOnly = true
        // Keep the full model; bound offscreen pixel work on high-density screens.
        surface.contentScaleFactor = min(2, surface.traitCollection.displayScale)
        surface.autoresizingMask = [.flexibleWidth, .flexibleHeight]

        self.metalView = surface

        let library = try device.makeLibrary(source: Self.shaders, options: nil)
        func pipeline(vertex: String, fragment: String, format: MTLPixelFormat,
                      peeling: Bool = false, accumulate: Bool = false) throws -> MTLRenderPipelineState {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.label = fragment
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = library.makeFunction(name: fragment)
            descriptor.colorAttachments[0].pixelFormat = format
            if peeling { descriptor.depthAttachmentPixelFormat = .depth32Float }
            if accumulate {
                let color = descriptor.colorAttachments[0]!
                color.isBlendingEnabled = true
                color.rgbBlendOperation = .add; color.alphaBlendOperation = .add
                // Front-to-back premultiplied alpha: C += (1-A) * nextLayer.
                color.sourceRGBBlendFactor = .oneMinusDestinationAlpha
                color.destinationRGBBlendFactor = .one
                color.sourceAlphaBlendFactor = .oneMinusDestinationAlpha
                color.destinationAlphaBlendFactor = .one
            }
            return try device.makeRenderPipelineState(descriptor: descriptor)
        }
        peelPipeline = try pipeline(vertex: "technicalVertex", fragment: "technicalPeel",
                                    format: .rgba16Float, peeling: true)
        accumulatePipeline = try pipeline(vertex: "technicalQuad", fragment: "technicalAccumulate",
                                          format: .rgba16Float, accumulate: true)
        presentPipeline = try pipeline(vertex: "technicalQuad", fragment: "technicalPresent",
                                       format: .bgra8Unorm)
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .less; depth.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: depth) else {
            throw Failure.message(TechnicalL10n.string("Could not create the Metal depth buffer."))
        }
        self.depthState = depthState
        super.init()
        try prepareMeshes()
        let box = package.vehicle.boundingBox
        vehicleLength = max(0.01, box.max.x - box.min.x)
        metalView.delegate = self
        appLog("[TechnicalRenderer] depth-peeling v2 PU · \(meshes.count) meshes · \(TechnicalCarSettings.transparencyLayers) layers")
    }

    func requestRender() { metalView.setNeedsDisplay() }
    func stop() { metalView.delegate = nil; metalView.isPaused = true; metalView.removeFromSuperview() }

    nonisolated func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
    nonisolated func draw(in view: MTKView) {
        // Paused MTKView is redrawn by UIKit on the main thread only.
        MainActor.assumeIsolated { render(in: view) }
    }

    private func prepareMeshes() throws {
        for (node, part) in package.geometryNodes {
            guard let geometry = node.geometry,
                  let positions = geometry.sources(for: .vertex).first,
                  let normals = geometry.sources(for: .normal).first,
                  positions.usesFloatComponents, positions.bytesPerComponent == 4,
                  normals.usesFloatComponents, normals.bytesPerComponent == 4,
                  normals.vectorCount == positions.vectorCount,
                  positions.vectorCount > 0, positions.componentsPerVector >= 3,
                  normals.componentsPerVector >= 3,
                  positions.dataOffset >= 0, normals.dataOffset >= 0,
                  positions.dataStride >= 12, normals.dataStride >= 12,
                  positions.data.count >= positions.dataOffset + (positions.vectorCount - 1) * positions.dataStride + 12,
                  normals.data.count >= normals.dataOffset + (normals.vectorCount - 1) * normals.dataStride + 12 else {
                throw Failure.message(TechnicalL10n.format("Incompatible Metal geometry: %@", part))
            }
            var vertices: [Vertex] = []; vertices.reserveCapacity(positions.vectorCount)
            positions.data.withUnsafeBytes { (p: UnsafeRawBufferPointer) in
                normals.data.withUnsafeBytes { (n: UnsafeRawBufferPointer) in
                    for index in 0..<positions.vectorCount {
                        let po = positions.dataOffset + index * positions.dataStride
                        let no = normals.dataOffset + index * normals.dataStride
                        func vector(_ data: UnsafeRawBufferPointer, _ offset: Int) -> SIMD3<Float> {
                            SIMD3(data.loadUnaligned(fromByteOffset: offset, as: Float.self),
                                  data.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
                                  data.loadUnaligned(fromByteOffset: offset + 8, as: Float.self))
                        }
                        vertices.append(Vertex(position: vector(p, po), normal: vector(n, no)))
                    }
                }
            }
            var indices: [UInt32] = []
            for element in geometry.elements {
                guard element.primitiveType == .triangles,
                      [1, 2, 4].contains(element.bytesPerIndex) else {
                    throw Failure.message(TechnicalL10n.format("Incompatible Metal indices: %@", part))
                }
                let data = element.data
                let count = element.primitiveCount * 3
                guard data.count >= count * element.bytesPerIndex else {
                    throw Failure.message(TechnicalL10n.format("Incomplete indices: %@", part))
                }
                data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
                    for i in 0..<count {
                        let offset = i * element.bytesPerIndex
                        switch element.bytesPerIndex {
                        case 1: indices.append(UInt32(raw.loadUnaligned(fromByteOffset: offset, as: UInt8.self)))
                        case 2: indices.append(UInt32(raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self)))
                        default: indices.append(raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                        }
                    }
                }
            }
            guard !indices.isEmpty, indices.allSatisfy({ Int($0) < vertices.count }) else {
                throw Failure.message(TechnicalL10n.format("Empty or invalid mesh: %@", part))
            }
            let vertexBuffer = vertices.withUnsafeBufferPointer { buffer -> MTLBuffer? in
                guard let pointer = buffer.baseAddress else { return nil }
                return device.makeBuffer(bytes: pointer, length: buffer.count * MemoryLayout<Vertex>.stride,
                                         options: .storageModeShared)
            }
            let indexBuffer = indices.withUnsafeBufferPointer { buffer -> MTLBuffer? in
                guard let pointer = buffer.baseAddress else { return nil }
                return device.makeBuffer(bytes: pointer, length: buffer.count * MemoryLayout<UInt32>.stride,
                                         options: .storageModeShared)
            }
            guard let vertexBuffer, let indexBuffer else {
                throw Failure.message(TechnicalL10n.format("Insufficient Metal memory: %@", part))
            }
            meshes.append(Mesh(node: node, vertices: vertexBuffer, indices: indexBuffer,
                               indexCount: indices.count, rubber: part.contains("__Tyre_"), category: TechnicalPUInventoryCategory.forPart(part)))
            if let category = TechnicalPUInventoryCategory.forPart(part) {
                let relative = simd_inverse(package.vehicle.simdWorldTransform) * node.simdWorldTransform
                for vertex in vertices {
                    let point = (relative * SIMD4(vertex.position, 1)).xyz
                    if var bounds = componentBounds[category] {
                        bounds.minimum = simd_min(bounds.minimum, point); bounds.maximum = simd_max(bounds.maximum, point)
                        componentBounds[category] = bounds
                    } else { componentBounds[category] = Bounds(minimum: point, maximum: point) }
                }
            }
        }
    }

    private func prepareTargets(width: Int, height: Int) -> Bool {
        if targetSize == SIMD2(width, height) { return true }
        func texture(_ format: MTLPixelFormat, _ label: String) -> MTLTexture? {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format,
                              width: width, height: height, mipmapped: false)
            descriptor.usage = [.renderTarget, .shaderRead]; descriptor.storageMode = .private
            let texture = device.makeTexture(descriptor: descriptor); texture?.label = label
            return texture
        }
        guard let a = texture(.depth32Float, "TechnicalDepthA"),
              let b = texture(.depth32Float, "TechnicalDepthB"),
              let layer = texture(.rgba16Float, "TechnicalLayer"),
              let accumulated = texture(.rgba16Float, "TechnicalAccumulation") else { return false }
        depths = [a, b]; layerColor = layer; accumulatedColor = accumulated
        targetSize = SIMD2(width, height)
        return true
    }

    private struct Bounds {
        var minimum: SIMD3<Float>
        var maximum: SIMD3<Float>
        var centre: SIMD3<Float> { (minimum + maximum) * 0.5 }
        var size: SIMD3<Float> { maximum - minimum }
    }
    private struct Draw {
        let mesh: Int
        var uniforms: Uniforms
    }
    private func pose(position: SIMD3<Float>, rotation: simd_quatf, scale: Float) -> simd_float4x4 {
        var result = simd_float4x4(rotation)
        result.columns.0 *= scale; result.columns.1 *= scale; result.columns.2 *= scale
        result.columns.3 = SIMD4(position, 1)
        return result
    }
    private func translation(_ point: SIMD3<Float>) -> simd_float4x4 {
        var matrix = matrix_identity_float4x4; matrix.columns.3 = SIMD4(point, 1); return matrix
    }
    private func smooth(_ value: Float) -> Float {
        let t = min(1, max(0, value)); return t*t*(3-2*t)
    }
    private func makeDraws(viewProjection: simd_float4x4, cameraPosition: SIMD3<Float>,
                           light: SIMD3<Float>, width: Int, height: Int) -> [Draw] {
        let state = inventory
        let p = min(1, max(0, state?.progress ?? 0))
        let size = metalView.bounds.size
        guard size.width > 0, size.height > 0 else { return [] }
        let originalPose = package.vehicle.simdWorldTransform
        let inversePose = simd_inverse(originalPose)
        let sourceRotation = simd_quatf(originalPose)
        let cameraWorld = camera.simdWorldTransform
        let cameraRotation = simd_quatf(cameraWorld)
        let cameraUp = cameraRotation.act(SIMD3<Float>(0, 1, 0))
        let cameraForward = cameraRotation.act(SIMD3<Float>(0, 0, 1))
        let depth = max(0.1, simd_length(cameraPosition))
        let unitsPerPoint = 2 * depth * tan(Float(42 * Double.pi / 180) / 2) / Float(size.height)
        func world(_ point: CGPoint) -> SIMD3<Float> {
            let position = SIMD4((Float(point.x) - Float(size.width)*0.5)*unitsPerPoint,
                                 (Float(size.height)*0.5 - Float(point.y))*unitsPerPoint, -depth, 1)
            return (cameraWorld * position).xyz
        }
        let carHeight = TechnicalPUInventoryLayout.carHeight(size: size, isDuo: state?.usesDuoLayout == true)
        let carPosition = world(CGPoint(x: size.width * 0.5, y: size.height - carHeight * 0.34 - TechnicalPUInventoryLayout.bottomPadding))
        let carRotation = cameraRotation // Strict camera-aligned side view; no pitch or roll.
        let carScale = Float(size.width * TechnicalPUInventoryLayout.carWidthFraction(isDuo: state?.usesDuoLayout == true)) * unitsPerPoint / vehicleLength
        let sourcePosition = originalPose.columns.3.xyz
        let carPose = pose(position: simd_mix(sourcePosition, carPosition, SIMD3(repeating: p)),
                           rotation: simd_slerp(sourceRotation, carRotation, p), scale: 1 + (carScale-1)*p)
        let carLight = carPosition + cameraUp * package.radius * 1.5 + cameraForward * package.radius * 0.35
        let fullClip = SIMD4<Float>(-1, -1, Float(width)+1, Float(height)+1)
        let scaleX = Float(width) / Float(size.width), scaleY = Float(height) / Float(size.height)
        let slots = state?.renderSlots ?? []
        let layoutReady = state?.driver != nil && (state?.viewport.width ?? 0) > 0 && !(state?.slotRects.isEmpty ?? true)
        var draws: [Draw] = []; draws.reserveCapacity(meshes.count * 3)
        for (index, mesh) in meshes.enumerated() {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
            (mesh.node.geometry?.firstMaterial?.diffuse.contents as? UIColor)?.getRed(&r, green: &g, blue: &b, alpha: &a)
            let baseColor = SIMD3(Float(r), Float(g), Float(b))
            let baseAlpha = Float(mesh.node.opacity)
            let local = inversePose * mesh.node.simdWorldTransform
            func uniform(model: simd_float4x4, color: SIMD3<Float>, alpha: Float,
                         lighting: SIMD3<Float>, direction: SIMD3<Float>, metallic: Float,
                         clip: SIMD4<Float>) -> Uniforms {
                Uniforms(model: model, viewProjection: viewProjection,
                    colorOpacity: SIMD4(color, alpha), cameraPosition: SIMD4(cameraPosition, 1),
                    lightPosition: SIMD4(lighting, 1), lightDirection: SIMD4(direction, 0), screenClip: clip,
                    parameters: SIMD4(package.radius, metallic, metallic > 0.3 ? 95 : (mesh.rubber ? 10 : 45), 0))
            }
            if p > 0, layoutReady, let state, let category = mesh.category,
               let bounds = componentBounds[category] {
                let sourceCentre = (originalPose * SIMD4(bounds.centre, 1)).xyz
                for slot in slots where slot.category == category {
                    guard let rect = state.renderedRect(for: slot.id), rect.width > 0, rect.height > 0 else { continue }
                    let visual = state.visual(for: slot)
                    let columnViewport = state.slotRects["__viewport-" + category.rawValue] ?? state.viewport
                    if p > 0.98, !rect.intersects(state.viewport.intersection(columnViewport)) { continue }
                    let t = slot.number == 1 ? smooth(p) : smooth((p - 0.20) / 0.80)
                    if slot.number > 1 && t <= 0 { continue }
                    let destination = world(CGPoint(x: rect.midX, y: rect.midY))
                    // Each whole quota assembly spins around its own centre.
                    // Golden-angle spacing avoids aligned copies within a column.
                    let categoryIndex = TechnicalPUInventoryCategory.allCases.firstIndex(of: category) ?? 0
                    let phase = Double(categoryIndex) * 1.173 + Double(slot.number - 1) * 2.3999632297
                    let speed = 0.22 + Double((categoryIndex + slot.number) % 4) * 0.035
                    let angle = Float((phase + state.rotationTime * speed).truncatingRemainder(dividingBy: 2 * Double.pi))
                    let rotation = cameraRotation * simd_quatf(angle: angle, axis: SIMD3<Float>(0, 1, 0)) *
                        simd_quatf(angle: 0.18, axis: SIMD3<Float>(1, 0, 0))
                    let targetScale = Float(min(rect.width, rect.height) * 0.95) * unitsPerPoint / max(0.001, simd_length(bounds.size))
                    let arc = cameraUp * (sin(t * Float.pi) * package.radius * 0.20)
                    let centre = simd_mix(sourceCentre, destination, SIMD3(repeating: t)) + arc
                    let prefix = pose(position: centre, rotation: simd_slerp(sourceRotation, rotation, t),
                                      scale: max(0.00001, 1 + (targetScale*visual.unitScale-1)*t)) * translation(-bounds.centre)
                    let destinationColor = baseColor*visual.teamColorWeight + visual.tint*(1-visual.teamColorWeight)
                    let color = simd_mix(baseColor, destinationColor, SIMD3(repeating: t))
                    let opacity = slot.number == 1 ? baseAlpha + (visual.opacity-baseAlpha)*t : visual.opacity*t
                    let destinationLight = destination + cameraUp * package.radius * 0.9 + cameraForward * package.radius * 0.55
                    let lightPosition = simd_mix(light, destinationLight, SIMD3(repeating: t))
                    let direction = simd_normalize(simd_mix(SIMD3<Float>(0,-1,0), simd_normalize(destination-destinationLight), SIMD3(repeating: t)))
                    let view = state.viewport.intersection(columnViewport).intersection(rect.insetBy(dx: -3, dy: -3))
                    let clip = p > 0.98 ? SIMD4(Float(view.minX)*scaleX, Float(view.minY)*scaleY,
                                               Float(view.maxX)*scaleX, Float(view.maxY)*scaleY) : fullClip
                    let metallic = visual.metallic
                    draws.append(Draw(mesh: index, uniforms: uniform(model: prefix * local, color: color,
                        alpha: opacity, lighting: lightPosition, direction: direction, metallic: 0.15+(metallic-0.15)*t, clip: clip)))
                }
            } else {
                let lighting = simd_mix(light, carLight, SIMD3(repeating: p))
                let direction = simd_normalize(simd_mix(SIMD3<Float>(0,-1,0), simd_normalize(carPosition-carLight), SIMD3(repeating: p)))
                draws.append(Draw(mesh: index, uniforms: uniform(model: p <= 0 ? mesh.node.simdWorldTransform : carPose * local, color: baseColor,
                    alpha: baseAlpha+(1-baseAlpha)*p, lighting: lighting, direction: direction,
                    metallic: mesh.rubber ? 0.025 : 0.15, clip: fullClip)))
            }
        }
        return draws
    }

    private func render(in view: MTKView) {
        guard view.window != nil, view.drawableSize.width > 0, view.drawableSize.height > 0 else { return }
        // Drop work instead of queuing stale rotations behind a busy GPU.
        guard inFlight.wait(timeout: .now()) == .success else { redrawPending = true; return }
        var submitted = false
        defer { if !submitted { inFlight.signal() } }
        guard let drawable = view.currentDrawable,
              prepareTargets(width: drawable.texture.width, height: drawable.texture.height),
              let layerColor, let accumulatedColor, let command = queue.makeCommandBuffer() else { return }
        let semaphore = inFlight
        command.addCompletedHandler { [weak self] buffer in
            semaphore.signal()
            Task { @MainActor [weak self] in
                if let self, self.redrawPending {
                    self.redrawPending = false
                    self.requestRender()
                }
            }
            if let error = buffer.error { appLog("[TechnicalRenderer] Metal error: \(error.localizedDescription)") }
        }
        let aspect = Float(drawable.texture.width) / Float(drawable.texture.height)
        let near = Float(camera.camera?.zNear ?? 0.1), far = Float(camera.camera?.zFar ?? 100)
        let f = 1 / tan(Float(42 * Double.pi / 180) / 2)
        let projection = simd_float4x4(columns: (
            SIMD4(f / aspect, 0, 0, 0), SIMD4(0, f, 0, 0),
            SIMD4(0, 0, far / (near - far), -1), SIMD4(0, 0, near * far / (near - far), 0)))
        let viewProjection = projection * simd_inverse(camera.simdWorldTransform)
        let cameraPosition = camera.simdWorldPosition
        let light = package.scene.rootNode.childNode(withName: "TechnicalOverheadSpot", recursively: false)?.simdWorldPosition
            ?? SIMD3<Float>(0, package.radius * 2.1, 0)
        // Snapshot the whole exploded scene once for all depth layers.
        let draws = makeDraws(viewProjection: viewProjection, cameraPosition: cameraPosition,
                              light: light, width: drawable.texture.width, height: drawable.texture.height)
        let layers = min(24, max(2, TechnicalCarSettings.transparencyLayers))
        for layer in 0..<layers {
            let descriptor = MTLRenderPassDescriptor()
            descriptor.colorAttachments[0].texture = layerColor
            descriptor.colorAttachments[0].loadAction = .clear
            descriptor.colorAttachments[0].storeAction = .store
            descriptor.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            descriptor.depthAttachment.texture = depths[layer % 2]
            descriptor.depthAttachment.loadAction = .clear; descriptor.depthAttachment.storeAction = .store
            descriptor.depthAttachment.clearDepth = 1
            guard let encoder = command.makeRenderCommandEncoder(descriptor: descriptor) else { return }
            encoder.label = "Technical surface layer \(layer)"
            encoder.setRenderPipelineState(peelPipeline); encoder.setDepthStencilState(depthState)
            encoder.setCullMode(.none)
            encoder.setFragmentTexture(depths[(layer + 1) % 2], index: 0)
            var first: UInt32 = layer == 0 ? 1 : 0
            encoder.setFragmentBytes(&first, length: MemoryLayout<UInt32>.size, index: 0)
            for draw in draws where draw.uniforms.colorOpacity.w > 0 {
                let mesh = meshes[draw.mesh]
                var values = draw.uniforms
                encoder.setVertexBuffer(mesh.vertices, offset: 0, index: 0)
                encoder.setVertexBytes(&values, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.setFragmentBytes(&values, length: MemoryLayout<Uniforms>.stride, index: 1)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.indexCount, indexType: .uint32,
                                              indexBuffer: mesh.indices, indexBufferOffset: 0)
            }
            encoder.endEncoding()
            let accumulation = MTLRenderPassDescriptor()
            accumulation.colorAttachments[0].texture = accumulatedColor
            accumulation.colorAttachments[0].loadAction = layer == 0 ? .clear : .load
            accumulation.colorAttachments[0].storeAction = .store
            accumulation.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
            guard let blend = command.makeRenderCommandEncoder(descriptor: accumulation) else { return }
            blend.setRenderPipelineState(accumulatePipeline)
            blend.setFragmentTexture(layerColor, index: 0)
            blend.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            blend.endEncoding()
        }
        let output = MTLRenderPassDescriptor()
        output.colorAttachments[0].texture = drawable.texture
        output.colorAttachments[0].loadAction = .dontCare; output.colorAttachments[0].storeAction = .store
        guard let encoder = command.makeRenderCommandEncoder(descriptor: output) else { return }
        encoder.setRenderPipelineState(presentPipeline)
        encoder.setFragmentTexture(accumulatedColor, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        command.present(drawable); submitted = true; command.commit()
    }

    private static let shaders = """
    #include <metal_stdlib>
    using namespace metal;
    struct TechnicalVertex { float3 position; float3 normal; };
    struct TechnicalUniforms {
        float4x4 model; float4x4 viewProjection;
        float4 colorOpacity; float4 cameraPosition; float4 lightPosition;
        float4 lightDirection; float4 screenClip; float4 parameters;
    };
    struct TechnicalRaster {
        float4 position [[position]];
        float3 worldPosition;
        float3 normal;
    };
    vertex TechnicalRaster technicalVertex(uint index [[vertex_id]],
        const device TechnicalVertex *vertices [[buffer(0)]],
        constant TechnicalUniforms &u [[buffer(1)]]) {
        TechnicalRaster out;
        float4 world = u.model * float4(vertices[index].position, 1.0);
        out.position = u.viewProjection * world;
        out.worldPosition = world.xyz;
        out.normal = normalize((u.model * float4(vertices[index].normal, 0.0)).xyz);
        return out;
    }
    fragment half4 technicalPeel(TechnicalRaster in [[stage_in]],
        depth2d<float> previousDepth [[texture(0)]],
        constant uint &firstLayer [[buffer(0)]],
        constant TechnicalUniforms &u [[buffer(1)]]) {
        if (in.position.x < u.screenClip.x || in.position.y < u.screenClip.y ||
            in.position.x >= u.screenClip.z || in.position.y >= u.screenClip.w) discard_fragment();
        float alpha = clamp(u.colorOpacity.a, 0.0, 1.0);
        if (alpha <= 0.0) discard_fragment();
        if (firstLayer == 0) {
            float previous = previousDepth.read(uint2(in.position.xy));
            if (in.position.z <= previous + 0.0000001) discard_fragment();
        }
        float3 v = normalize(u.cameraPosition.xyz - in.worldPosition);
        float3 n = normalize(in.normal);
        if (dot(n, v) < 0.0) n = -n;
        float3 delta = u.lightPosition.xyz - in.worldPosition;
        float distance = length(delta);
        float3 l = delta / max(distance, 0.0001);
        float cone = smoothstep(0.75471, 0.92388, dot(-l, normalize(u.lightDirection.xyz)));
        float attenuation = 1.0 - smoothstep(0.0, u.parameters.x * 6.0, distance);
        float diffuse = max(0.0, dot(n, l)) * cone * attenuation;
        float3 h = normalize(l + v);
        float specular = pow(max(0.0, dot(n, h)), u.parameters.z) * u.parameters.y * cone;
        float3 color = clamp(u.colorOpacity.rgb * (0.35 + 1.45 * diffuse) + specular, 0.0, 1.0);
        return half4(half3(color * alpha), half(alpha));
    }
    struct TechnicalQuad { float4 position [[position]]; };
    vertex TechnicalQuad technicalQuad(uint index [[vertex_id]]) {
        const float2 positions[3] = {float2(-1.0,-1.0), float2(3.0,-1.0), float2(-1.0,3.0)};
        TechnicalQuad out; out.position = float4(positions[index], 0.0, 1.0); return out;
    }
    fragment half4 technicalAccumulate(TechnicalQuad in [[stage_in]],
        texture2d<half, access::read> source [[texture(0)]]) {
        return source.read(uint2(in.position.xy));
    }
    fragment half4 technicalPresent(TechnicalQuad in [[stage_in]],
        texture2d<half, access::read> source [[texture(0)]]) {
        half4 color = source.read(uint2(in.position.xy));
        return half4(color.rgb, 1.0h); // Black background, always opaque UIView.
    }
    """
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}
