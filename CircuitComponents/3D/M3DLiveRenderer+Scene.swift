//
//  M3DLiveRenderer+Scene.swift
//  Construction de la scène : tracé, terrain, détails du sol, bâtiments, annotations.
//

import SwiftUI
import RealityKit
import UIKit
import QuartzCore
import simd

extension M3DLiveRenderer.Coordinator {
        func rebuild() {
            streetTask?.cancel(); streetTask = nil
            streetRoot = nil; streetOpacity = 0; streetIntensityBucket = -1; streetFailed = false
            buildTask?.cancel()
            detailTask?.cancel(); detailTask = nil
            groundOverlays = []; buildingTwins = []; lastTwinOpacity = -1
            litFade = usesLitSceneMaterials ? 1 : 0; lastOverlayOpacity = -1
            terrainTiles = [:]; refinedParents = [:]; refinedContainers = [:]; terrainBaseMaterial = nil
            detailLastAttempt = 0; detailPreparedForEntry = false; detailClock = 0
            let generation = UUID(); buildGeneration = generation
            geometryRevision = input.geometryRevision
            let snapshot = input, options = options
            flattenPitGround(snapshot: snapshot)
            sourceBounds = snapshot.trackPoints.reduce(CGRect.null) { $0.union(CGRect(origin: $1,size: CGSize(width: 0.001,height: 0.001))) }
            sceneReady = false; revealElapsed = 0; morphTime = 0; morphProgress = 0; elevationProgress = 0.000001
            strokeMeshes = []; flatHandoffRemaining = 0
            pendingReady = false; snapshotInFlight = false; didNotifyFlat = !input.wantsThreeD
            renderedPitch = Float.pi/2-0.0001; isCameraInitialized = false
            overviewDistance = nil; lockedFlatTarget = nil; cameraSettling = true
            annotations.forEach { $0.view.removeFromSuperview() }; annotations = []
            pieces = []; pieceOpacity = [:]; occluders = []
            occlusionDirty = true; hasOcclusionFades = false
            lastOcclusionEye = nil; lastOcclusionTarget = nil; occlusionElapsed = 1
            preparedBatches = []; buildingReveals = []; buildingRevealElapsed = nil; lastBuildingMorph = -1
            facilitySurfaces = []; garageRoofs = []; lastRoofOpacity = -1; startGantry = nil; lastPhysicalLighting = nil
            lastDecorBuildings = nil; lastDecorEstimated = nil; lastGarageShell = nil; lastDecorOpacity = -1
            decor.children.removeAll(); overlays.children.removeAll()
            driverRoot.children.removeAll();drivers=[:]
            status?.text = "Préparation du décor 3D…"; status?.isHidden = false
            hidingTrack = wantsHiddenTrack; windowGlow = 0; windowGlowBucket = 0
            if usesSolarMaterials { prepareStreetLighting() } // Pendant le décor : les lampadaires sont prêts avec lui.
            buildTask = Task { @MainActor [weak self] in
                guard let self else { return }
                let preparationStarted=CACurrentMediaTime()
                M3DStallWatch.shared.start("driverAssets"); defer { M3DStallWatch.shared.stop() }
                // Rend la main au thread principal dès qu'un tranche de travail dépasse ~6 ms :
                // un simple Task.yield() ne laisse pas passer le rendu SwiftUI/CoreAnimation.
                var sliceStart = CACurrentMediaTime()
                func pace() async throws {
                    guard CACurrentMediaTime() - sliceStart > 0.006 else { return }
                    try await Task.sleep(for: .milliseconds(10))
                    sliceStart = CACurrentMediaTime()
                }
                defer { CircuitPerformanceDiagnostics.shared.log("SCENE_PREPARE revision=ground-strokes-v1 seconds=\(String(format: "%.2f",CACurrentMediaTime()-preparationStarted)) batches=\(preparedBatches.count) terrainTiles=\(terrainTiles.count)") }
                do {
                    if driverAssets == nil {
                        let assets=try await M3DDriverAssets.make()
                        try Task.checkCancellation();guard buildGeneration == generation else { return }
                        driverAssets=assets
                    }
                    try Task.checkCancellation();guard buildGeneration == generation else { return }
                    M3DStallWatch.shared.phase="footprint"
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
                    // Le relief se calcule pendant la peinture du sol.
                    let boundary=environment.mapBoundary,terrain=environment.terrain,relief=options.terrain
                    let groundWorker=Task.detached(priority: .utility) {
                        try M3DTerrainSurface.keys(boundary: boundary,terrain: terrain).compactMap {
                            try M3DTerrainSurface.build($0,boundary: boundary,terrain: terrain,relief: relief)
                        }
                    }
                    M3DStallWatch.shared.phase="groundPaint"
                    if surfaceTexture == nil || surfaceShowsGreen != options.green {
                        let paint = CircuitTerrainPaint.snapshot(map: groundMap,mapping: environment.mapping,
                            boundary: environment.mapBoundary,showsGreen: options.green,hidden: pitClearance(snapshot: snapshot),paved: pitPaving(snapshot: snapshot))
                        let drawing = Task.detached(priority: .utility) { try CircuitTerrainPaint.draw(paint) }
                        let image = try await withTaskCancellationHandler {
                            try await drawing.value
                        } onCancel: { drawing.cancel() }
                        try Task.checkCancellation(); guard buildGeneration == generation else { return }
                        M3DStallWatch.shared.phase="groundTexture"
                        surfaceTexture = try TextureResource.generate(from: image,withName: "circuit-ground-\(UUID().uuidString)",options: .init(semantic: .color,compression: .none))
                        surfaceShowsGreen = options.green
                    }
                    guard let surfaceTexture else { throw URLError(.cannotDecodeContentData) }
                    if groundArea == nil {
                        M3DStallWatch.shared.phase="groundFields"
                        let area = try await makeGroundArea(environment.mapBoundary,pixelSize: M3DWaterField.resolution)
                        try Task.checkCancellation(); guard buildGeneration == generation else { return }
                        groundArea = area
                    }
                    let surfaceMaterial = groundMaterial(texture: surfaceTexture)
                    terrainBaseMaterial=surfaceMaterial
                    M3DStallWatch.shared.phase="terrainWorker"
                    let ground=try await withTaskCancellationHandler(operation: { try await groundWorker.value },onCancel: { groundWorker.cancel() })
                    try Task.checkCancellation(); guard buildGeneration == generation else { return }
                    let r=Double(boundary.radiusMeters),c=boundary.center
                    let covers=Double(c[0])-r>=terrain.x0 && Double(c[0])+r<=terrain.x0+Double(terrain.columns-1)*terrain.step
                        && Double(c[1])-r>=terrain.north0 && Double(c[1])+r<=terrain.north0+Double(terrain.rows-1)*terrain.step
                    CircuitPerformanceDiagnostics.shared.log("TERRAIN revision=ground-strokes-v1 tiles=\(ground.count) triangles=\(ground.reduce(0) { $0+$1.indices.count/3 }) demStep=\(terrain.step) demCoversMap=\(covers)")
                    for first in stride(from: 0,to: ground.count,by: 6) {
                        M3DStallWatch.shared.phase="terrainTile"
                        let making=ground[first..<min(first+6,ground.count)].map { tile in
                            (tile,Task { @MainActor in try await self.makeTerrainTile(tile,material: surfaceMaterial) })
                        }
                        for (tile,task) in making {
                            let model=try await task.value
                            try Task.checkCancellation(); guard buildGeneration == generation else { return }
                            decor.addChild(model)
                            addGroundOverlay(to: model)
                            terrainTiles[tile.key]=TerrainTile(model: model,baseModel: model.model!,geometry: tile.key.span == M3DTerrainSurface.detailCells ? tile : nil)
                            occluders.append(Occluder(entity: model,min: tile.minimum,max: tile.maximum,terrain: true))
                            occlusionDirty = true
                        }
                        try await pace()
                    }
                    M3DStallWatch.shared.phase="buildingMaterials"
                    let materials=buildingMaterials()
                    // MeshResource rend la main environ une image par lot : un groupe de lots en vol évite d'attendre 200 images à la suite.
                    // shortcut: groupe fixe de 6 (~15 ms de travail principal), à régler sur appareil si l'animation d'attente saccade.
                    let clearance=pitClearance(snapshot: snapshot)
                    let batches=clearance.isEmpty ? environment.preparedBuildings ?? [] : M3DLandmarks.removing([clearance],from: environment.preparedBuildings ?? [])
                    for first in stride(from: 0,to: batches.count,by: 6) {
                        try Task.checkCancellation()
                        let making=batches[first..<min(first+6,batches.count)].map { batch in
                            let isGarage = batch.name.hasPrefix("garage_")
                            let batchMaterials: [any RealityKit.Material] = isGarage
                                ? Array(repeating: garageMaterial(color: buildingColor()),count: M3DPreparedBuildingBatch.opacitySteps+1) : materials
                            let environment=environment
                            M3DStallWatch.shared.phase="buildingBatch(\(batch.name),\(batch.indices.count))"
                            return (batch,Task { @MainActor in try await M3DPreparedBuildingBatch.make(batch,environment: environment,
                                relief: relief,materials: batchMaterials,seeThrough: batch.onTrack && !isGarage && !hidingTrack) })
                        }
                        for (batch,task) in making {
                            let isGarage = batch.name.hasPrefix("garage_")
                            let built=try await task.value
                            try Task.checkCancellation();guard buildGeneration == generation else { return }
                            preparedBatches.append(built)
                            built.entity.components.set(ModelSortGroupComponent(group: sceneSort,
                                order: isGarage ? 110 : (batch.onTrack || hidingTrack ? trackBuildingOrder : 5)))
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
                                    let base: Float=batch.onTrack && !hidingTrack ? Circuit3DBuildingStyle.trackOpacity : 1
                                    occluders.append(Occluder(entity: built.entity,min: lo,max: hi,terrain: false,
                                        baseOpacity: base,surface: surface,opacity: base,targetOpacity: base,batch: built,batchPart: index))
                                }
                                occlusionDirty=true
                            }
                        }
                        try await pace()
                    }
                    M3DStallWatch.shared.phase="trackGround"
                    trackGround?.removeFromParent(); trackGround = nil; trackPieces = []; trackGroundHasPit = false
                    startingGrid.slots = []; trackArea = nil
                    var startLightsFeet: [Float]?
                    if let circuit = environment.circuitName, let origin = environment.originLonLat {
                        let loading = Task.detached(priority: .utility) { M3DTrackGround.load(circuit: circuit, origin: origin) }
                        if let file = await loading.value {
                            let meshes = try await M3DTrackGround.meshes(file, terrain: environment.terrain, relief: options.terrain)
                            if let region = file.region {
                                let area = try await makeGroundArea(region, pixelSize: M3DWaterField.resolution)
                                try Task.checkCancellation(); guard buildGeneration == generation else { return }
                                trackArea = area
                            }
                            try Task.checkCancellation(); guard buildGeneration == generation else { return }
                            addTrackGround(meshes, floodlit: file.floodlit == true)
                            startingGrid.slots = (file.grid ?? []).map { SIMD2($0[0], $0[1]) }
                            startLightsFeet = file.barriers?.first { $0.kind == "startlights" && $0.line.count == 4 }?.line
                        }
                    }
                    M3DStallWatch.shared.phase="lines"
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
                    M3DStallWatch.shared.phase="annotations"
                    if let m = snapshot.controlLineGeometry { addAnnotation(m,layer: "control") }
                    for m in snapshot.cornerGeometries { addAnnotation(m,layer: "corners") }
                    if let m = snapshot.speedTrapGeometry { addAnnotation(m,layer: "speed") }
                    for m in snapshot.overtakeGeometries { addAnnotation(m,layer: "overtake") }
                    let garagePolygons = (snapshot.pitFacilities?.garageSegments ?? []).compactMap { segment -> [[Double]]? in
                        guard let polygon = segment.geometry?.polygon,polygon.count>2 else { return nil }
                        return polygon
                    }
                    var facilities: [Task<Void,Error>]=[]
                    func facility(_ polygon: [[Double]],_ color: UIColor,_ height: Float,_ layer: String) {
                        facilities.append(Task { @MainActor in
                            try await self.addFacility(polygon,color: color,height: height,layer: layer,generation: generation)
                        })
                    }
                    // Garages ouverts (M3DPitComplex) ; à défaut de rectangles utilisables, les anciens blocs pleins.
                    let openGarages = try await addPitComplex(snapshot: snapshot,generation: generation)
                    if !openGarages {
                        if !garagePolygons.isEmpty {
                            for polygon in garagePolygons { facility(polygon,buildingColor(),5,"garages") }
                        } else if let polygon = snapshot.pitFacilities?.f1Garages?.geometry.polygon,polygon.count>2 {
                            facility(polygon,buildingColor(),5,"garages")
                        }
                    }
                    try await addStartGantry(snapshot: snapshot,feet: startLightsFeet,generation: generation)
                    // Comme en 2D : zoomées, les cellules prennent la couleur de leur écurie (grise si ce n'en est pas une).
                    for segment in snapshot.pitFacilities?.garageSegments ?? [] where !openGarages {
                        guard let polygon = segment.geometry?.polygon, polygon.count > 2 else { continue }
                        let team = TeamNameHelper.normalized(segment.occupant ?? "")
                        let hex = snapshot.teamColoursHex[team] ?? TeamNameHelper.defaultColoursHex[team] ?? "444444"
                        facility(polygon,color(hex),5.1,"garageColours")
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
                        facility(polygon,color(hex),0.04,"pitstops")
                    }
                    for task in facilities { try await task.value }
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

        func addLine(_ points: [CGPoint],color: UIColor,layer: String,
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
        func updateStrokeWidths() {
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

        func makeTerrainTile(_ tile: M3DTerrainSurface.Tile,material: any RealityKit.Material) async throws -> ModelEntity {
            var descriptor=MeshDescriptor(name: "heightfield-\(tile.key.x)-\(tile.key.y)-\(tile.key.span)-\(UUID().uuidString)")
            descriptor.positions=MeshBuffers.Positions(tile.positions)
            let normals = await Task.detached(priority: .utility) {
                M3DSolarMaterials.normals(positions: tile.positions, indices: tile.indices)
            }.value
            try Task.checkCancellation()
            descriptor.normals=MeshBuffers.Normals(normals)
            descriptor.textureCoordinates=MeshBuffers.TextureCoordinates(tile.uv)
            // Repère des rides de l'eau : est, nord.
            descriptor.tangents=MeshBuffers.Tangents(Array(repeating: SIMD3<Float>(1,0,0),count: tile.positions.count))
            descriptor.bitangents=MeshBuffers.Tangents(Array(repeating: SIMD3<Float>(0,0,-1),count: tile.positions.count))
            descriptor.primitives = .triangles(tile.indices)
            let mesh=try await MeshResource(from: [descriptor])
            let model=ModelEntity(mesh: mesh,materials: [material])
            model.name="heightfield_\(tile.key.x)_\(tile.key.y)_\(tile.key.span)"
            model.components.set(ModelSortGroupComponent(group: sceneSort,order: 0))
            return model
        }

        // Split a coarse tile into identical native cells, then commit the switch
        // atomically: the parent and its children are never drawn together.
        func refineTerrain(_ parent: M3DTerrainSurface.Key,generation: UUID) async throws {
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
                addGroundOverlay(to: model)
                terrainTiles[tile.key]=TerrainTile(model: model,baseModel: model.model!,geometry: tile.key.span == M3DTerrainSurface.detailCells ? tile : nil)
                occluders.append(Occluder(entity: model,min: tile.minimum,max: tile.maximum,terrain: true,
                    opacity: inherited,targetOpacity: inherited))
                occlusionDirty = true
            }
            refinedParents[parent]=ready.map { $0.0.key }
        }

        /// Tuiles détaillées autour de la visée : le carré de 3 × 3 couvre tout l'écran de près.
        static var detailTiles: Int { 9 }

        func updateGroundDetail(dt: Float) {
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
            let wanted=Array(nearby.prefix(Self.detailTiles))
            for key in wanted where terrainTiles[key]?.detail != nil {
                detailClock+=1;terrainTiles[key]?.used=detailClock
            }
            guard let key=wanted.first(where: { terrainTiles[$0]?.detail == nil }) else { return }
            detailLastAttempt=CACurrentMediaTime()
            let rect=M3DTerrainSurface.bounds(key,terrain: terrain)
            let boundary=M3DEnvironment.Boundary(center: [Float(rect.midX),Float(rect.midY)],radiusMeters: Float(rect.width/2))
            let paint=CircuitTerrainPaint.snapshot(map: groundMap,mapping: environment.mapping,
                boundary: boundary,showsGreen: options.green,pixelSize: 1024,hidden: pitClearance(snapshot: input),paved: pitPaving(snapshot: input))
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
                    let texture=try TextureResource.generate(from: image,withName: "circuit-detail-\(UUID().uuidString)",options: .init(semantic: .color,compression: .none))
                    let detailNormals = await Task.detached(priority: .utility) {
                        M3DSolarMaterials.normals(positions: geometry.positions, indices: geometry.indices)
                    }.value
                    try Task.checkCancellation()
                    // Bake local UVs into this small mesh. Do not transform
                    // the material's global UV channel or reuse its mesh at eviction.
                    var descriptor=MeshDescriptor(name: "terrain-detail-\(UUID().uuidString)")
                    descriptor.positions=MeshBuffers.Positions(geometry.positions)
                    descriptor.normals=MeshBuffers.Normals(detailNormals)
                    descriptor.tangents=MeshBuffers.Tangents(Array(repeating: SIMD3<Float>(1,0,0),count: geometry.positions.count))
                    descriptor.bitangents=MeshBuffers.Tangents(Array(repeating: SIMD3<Float>(0,0,-1),count: geometry.positions.count))
                    descriptor.primitives = .triangles(geometry.indices)
                    descriptor.textureCoordinates=MeshBuffers.TextureCoordinates(geometry.positions.map {
                        CircuitTerrainPaint.uv(east: $0.x,north: -$0.z,boundary: boundary)
                    })
                    let mesh=try await MeshResource(from: [descriptor])
                    try Task.checkCancellation();guard buildGeneration == generation else { return }
                    let area=try await makeGroundArea(.init(center: boundary.center,
                        radiusMeters: boundary.radiusMeters+M3DWaterField.detailMargin),
                        pixelSize: M3DWaterField.detailResolution)
                    try Task.checkCancellation();guard buildGeneration == generation else { return }
                    tile.model.model=ModelComponent(mesh: mesh,materials: [groundMaterial(texture: texture,area: area)])
                    addGroundOverlay(to: tile.model,texture: texture,area: area)
                    detailClock+=1;terrainTiles[key]?.detail=texture;terrainTiles[key]?.area=area
                    terrainTiles[key]?.used=detailClock
                    detailPreparedForEntry=true;detailLastAttempt=CACurrentMediaTime()
                    trimTerrainDetail(keeping: Set(wanted))
                } catch is CancellationError { }
                catch { detailPreparedForEntry=true;NSLog("[Circuit3D] Terrain detail: %@",error.localizedDescription) }
            }
        }

        /// Textures de distances (eau et routes) d'une zone du sol.
        func makeGroundArea(_ region: M3DEnvironment.Boundary,pixelSize: Int) async throws -> M3DGroundArea {
            let water=M3DWaterField.snapshot(map: groundMap,mapping: environment.mapping,boundary: region,pixelSize: pixelSize)
            let roads=M3DRoadField.snapshot(map: groundMap,mapping: environment.mapping,boundary: region,pixelSize: pixelSize,
                raceway: !M3DTrackGround.isAvailable(circuit: environment.circuitName))
            let drawing=Task.detached(priority: .utility) {
                (try M3DWaterField.image(water),try M3DRoadField.image(roads))
            }
            let images=try await withTaskCancellationHandler { try await drawing.value } onCancel: { drawing.cancel() }
            func texture(_ image: CGImage,_ name: String) throws -> TextureResource {
                try TextureResource.generate(from: image,withName: "circuit-\(name)-\(UUID().uuidString)",
                    options: .init(semantic: .raw,compression: .none,mipmapsMode: .none))
            }
            let wet=try images.0.map { try texture($0,"water") } ?? M3DWaterMaterial.dryTexture()
            return M3DGroundArea(water: wet,roads: try texture(images.1,"roads"),boundary: region)
        }

        func trimTerrainDetail(keeping wanted: Set<M3DTerrainSurface.Key>) {
            var detailed=terrainTiles.filter { $0.value.detail != nil }.sorted { $0.value.used<$1.value.used }
            while detailed.count>Self.detailTiles {
                let i=detailed.firstIndex(where: { !wanted.contains($0.key) }) ?? 0
                let old=detailed.remove(at: i).key
                if let tile=terrainTiles[old] { tile.model.model=tile.baseModel }
                terrainTiles[old]?.detail=nil;terrainTiles[old]?.area=nil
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

        func makeMesh(_ positions: [SIMD3<Float>], indices: [UInt32], color: UIColor) async throws -> ModelEntity {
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

        func addFacility(_ polygon: [[Double]], color: UIColor, height: Float, layer: String, generation: UUID) async throws {
            let source = polygon.filter { $0.count >= 2 }.map { CGPoint(x: $0[0],y: $0[1]) }
            guard source.count > 2 else { return }
            // Les zones d'arrêt restent à ras du sol : le matériel d'arrêt (M3DPitComplex) pose dessus.
            let pad: Float = layer == "pitstops" ? 0.45 : 1
            var points = source.map { world($0,lift: pad) }
            // Le relief peut bomber entre deux sommets : le dessus passe au-dessus du point le plus haut,
            // les côtés descendent sous le plus bas.
            var heights = points.map(\.y)
            let centre = source.reduce(CGPoint.zero) { CGPoint(x: $0.x+$1.x/CGFloat(source.count),y: $0.y+$1.y/CGFloat(source.count)) }
            for (i,a) in source.enumerated() {
                let b = source[(i+1)%source.count]
                for k in 1...8 {
                    let f = CGFloat(k)/8
                    let edge = CGPoint(x: a.x+(b.x-a.x)*f,y: a.y+(b.y-a.y)*f)
                    heights.append(world(edge,lift: pad).y)
                    heights.append(world(CGPoint(x: (edge.x+centre.x)/2,y: (edge.y+centre.y)/2),lift: pad).y)
                }
            }
            heights.append(world(centre,lift: pad).y)
            let base = heights.max() ?? 0, floor = (heights.min() ?? 0) - 1.5
            points = points.map { SIMD3<Float>($0.x,base + height,$0.z) }
            var indices: [UInt32] = []
            for i in 1..<(points.count-1) { indices += [0,UInt32(i+1),UInt32(i)] }
            let topCount = points.count
            for i in 0..<topCount {
                let j = (i+1)%topCount, k = UInt32(points.count)
                points += [points[i],points[j],SIMD3(points[i].x,floor,points[i].z),SIMD3(points[j].x,floor,points[j].z)]
                indices += [k,k+2,k+1,k+1,k+2,k+3]
            }
            let model = try await makeMesh(points,indices: indices,color: color)
            try Task.checkCancellation(); guard buildGeneration == generation else { return }
            facilitySurfaces.append((model, color))
            model.components.set(ModelSortGroupComponent(group: sceneSort,
                order: layer == "pitstops" ? 45 : layer == "garageColours" ? 111 : 5))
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

        func addAnnotation(_ marker: MarkerOverlayGeometry, layer: String) {
            addLabel(source: marker.source,label: marker.label,layer: layer)
        }

        func addLabel(source: CGPoint, label text: String, layer: String) {
            guard let view else { return }
            let label = UILabel(); label.text = text
            label.font = .systemFont(ofSize: 10,weight: .semibold); label.textColor = .white
            label.backgroundColor = UIColor.black.withAlphaComponent(0.55)
            label.layer.cornerRadius = 4; label.clipsToBounds = true
            if layer == "garageLabels" {
                label.font = .systemFont(ofSize: 9,weight: .medium)
                label.textColor = UIColor(white: 0.1,alpha: 1) // toits blancs du bâtiment des stands
                label.backgroundColor = .clear
                label.layer.cornerRadius = 0
            }
            label.textAlignment = .center; label.sizeToFit()
            label.bounds.size.width += 8; label.bounds.size.height += 6
            label.isUserInteractionEnabled = false; view.addSubview(label)
            annotations.append(Annotation(source: source,label: text,layer: layer,view: label))
        }

        func progress(_ layer: String) -> Double {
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
            case "pitstops": return input.pitstopOpacity * (input.wantsThreeD ? 0.12 : 1) // en 3D : les arrêts au stand sont modélisés, la dalle de couleur ne reste qu'en trace
            case "garageLabels","garageColours": return input.garageOpacity
            default: return 1
            }
        }
}
