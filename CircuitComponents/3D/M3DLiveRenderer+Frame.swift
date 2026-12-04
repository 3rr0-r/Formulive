//
//  M3DLiveRenderer+Frame.swift
//  Boucle d'image (tick), projection, limites de caméra et gestes.
//

import SwiftUI
import RealityKit
import UIKit
import QuartzCore
import simd

extension M3DLiveRenderer.Coordinator {
        func tick(_ link: CADisplayLink) {
            guard let view, view.bounds.width > 0, view.bounds.height > 0 else { return }
            let dt = Float(min(0.1,max(0.001,link.timestamp-(lastTimestamp ?? (link.timestamp-1/60)))))
            lastTimestamp = link.timestamp
            guard sceneReady else { return }
            updateSunlight()
            updateStreetLighting(dt: dt)
            updateTrackOcclusion()
            updateWindowGlow(dt: dt)
            if input.canMorph || !input.wantsThreeD { revealElapsed += dt }
            // One clock drives position, distance, yaw, pitch AND relief in both directions.
            // No second camera easing can lag behind this progress.
            let previousMorph = morphTime
            if input.wantsThreeD {
                if input.canMorph && !pendingReady {
                    // Fondu 2D→3D à plat d'abord (la 3D plate est identique à la 2D), puis inclinaison.
                    if flatHandoffRemaining > 0 {
                        flatHandoffRemaining = max(0,flatHandoffRemaining-dt)
                        if flatHandoffRemaining == 0 { input.onSceneReady() }
                    } else { morphTime = min(morphDuration,morphTime+dt) }
                }
            } else { morphTime = max(0,morphTime-dt) }
            if morphTime <= 0 && !isOrbitDragging { yaw = flatYaw }
            let u = morphTime/morphDuration
            morphProgress = u*u*u*(u*(6*u-15)+10) // smootherstep : départ et arrivée plus doux
            elevationProgress = 0.000001 + 0.999999*morphProgress
            updateGroundOverlays(dt: dt)
            let isMorphing = morphTime != previousMorph
            // Vue 3D immobile (aucune session, météo, geste ni transition) : 30 Hz suffisent, ce qui divise le CPU au repos.
            let isIdle = input.wantsThreeD && !isMorphing && morphProgress >= 0.999 && !isOrbitDragging
                && orbitVelocity == .zero && panVelocity == .zero && input.replay == nil && input.solarClock.weather.layer == .none
                && input.grid == nil && gridCameraBlend == 0 && buildingRevealElapsed == nil
                && gridCameraReturn == nil && input.followedDriver == nil && !cameraSettling && abs(panelBlend-(input.pushedUp ? 1 : 0)) < 0.01
            if isIdle != lowRate, let link = displayLink {
                lowRate = isIdle
                let maximum = Float(CIRCUIT_TARGET_FPS)
                link.preferredFrameRateRange = isIdle
                    ? CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
                    : CAFrameRateRange(minimum: min(60,maximum), maximum: maximum, preferred: min(Float(CIRCUIT_TARGET_FPS),maximum))
                CircuitPerformanceDiagnostics.shared.log("RENDER_RATE idle=\(isIdle)")
            }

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
                if panVelocity != .zero {
                    translateMap(panVelocity*dt)
                    panVelocity *= decay
                    if simd_length(panVelocity) < 8 { panVelocity = .zero }
                }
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
            // Le sol réel remplace le ruban blanc à mesure que le relief monte ; à plat, la 3D reste identique à la 2D.
            if isMorphing { trackGround?.components.set(OpacityComponent(opacity: morphProgress)) }
            for piece in pieces {
                let p = progress(piece.layer)
                piece.entity.isEnabled = p > piece.from + 0.001
                if piece.entity.isEnabled {
                    let trimmed = ["track","pit","sectors","straight"].contains(piece.layer)
                    var alpha: Float = trimmed ? 1 : Float(min(1,max(0,(p-piece.from)/max(0.001,piece.to-piece.from))))
                    if (piece.layer == "track" && trackGround != nil) || (piece.layer == "pit" && trackGroundHasPit) {
                        alpha = 1 - morphProgress
                    }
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
                }
                let gridWanted: Float = input.grid != nil && startingGrid.isReady && startingGrid.focus != nil
                    && input.wantsThreeD && morphProgress > 0.999 ? 1 : 0
                gridCameraBlend += (gridWanted-gridCameraBlend)*(1-exp(-dt*3.5))
                if gridCameraBlend < 0.0001 { gridCameraBlend = 0 }
                if gridCameraBlend > 0.9999 { gridCameraBlend = 1 }
                if let gridTarget = startingGrid.focus { target += (gridTarget-target)*gridCameraBlend }
                let fit = Float(view.bounds.height/max(200,input.sceneRect.height))
                // Cadrage par l'étendue réelle du tracé (diagonale, indépendante de l'orientation) :
                // le circuit reste entièrement visible quelle que soit sa taille ou la hauteur de l'écran.
                var normalDistance = min(10000,max(90,2500*zoom*fit/magnification))
                if !sourceBounds.isNull, input.focusProgress < 0.01, input.followedDriver == nil {
                    let m = environment.mapping.matrix
                    let metres = Float(hypot(sourceBounds.width,sourceBounds.height))*Float(hypot(m[0][0],m[0][1]))
                    let aspect = Float(view.bounds.width/max(1,view.bounds.height))
                    let overview = metres*1.15/(2*tan(24*Float.pi/180)*min(1,aspect))
                    normalDistance = min(10000,max(90,overview*zoom/magnification))
                }
                // Account for tall phones and the card strip when framing the grid.
                let aspectFit = max(1, Float(view.bounds.height/max(1,view.bounds.width))*0.65)
                let gridDistance = max(12,startingGrid.fitDistance*aspectFit*zoom)
                var orbitDistance = normalDistance+(gridDistance-normalDistance)*gridCameraBlend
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
                        if morphProgress < 0.999 { overviewDistance = flatDistance }
                        if morphProgress < 0.001 { CircuitPerformanceDiagnostics.shared.log("VIEW_FIT flat=\(flatDistance) orbit=\(orbitDistance) zoom=\(zoom)") }
                        if morphProgress < 0.999 { lockedFlatTarget = flatTarget }
                        // Même point visé qu'en 2D pendant toute l'inclinaison : aucune dérive latérale.
                        if let lockedFlatTarget, input.followedDriver == nil, input.focusProgress < 0.01, gridCameraBlend == 0 {
                            target = lockedFlatTarget
                        } else { target = flatTarget*(1-morphProgress)+target*morphProgress }
                    }
                }
                // Même point de vue qu'en 2D : seule l'inclinaison change (zoom 3D utilisateur conservé).
                if let overviewDistance, input.followedDriver == nil, input.focusProgress < 0.01, gridCameraBlend == 0 {
                    orbitDistance = min(10000,max(90,overviewDistance*zoom/magnification))
                }
                let reverse = input.wantsThreeD ? nil : reverseCamera
                let returnBlend = min(1,morphProgress/max(0.000001,reverse?.start ?? 1))
                var cameraYaw = reverse.map { flatYaw+atan2(sin($0.yaw-flatYaw),cos($0.yaw-flatYaw))*returnBlend }
                    ?? (flatYaw+atan2(sin(yaw-flatYaw),cos(yaw-flatYaw))*morphProgress)
                renderedYaw = cameraYaw
                target.y *= elevationProgress
                target += pan*morphProgress
                var distance = reverse.map { flatDistance*(1-returnBlend)+$0.distance*returnBlend }
                    ?? (flatDistance*(1-morphProgress)+orbitDistance*morphProgress)
                let framingPitch = (Float.pi/2-0.0001)*(1-morphProgress)+pitch*morphProgress
                let up = SIMD3<Float>(-sin(cameraYaw)*sin(framingPitch),cos(framingPitch),-cos(cameraYaw)*sin(framingPitch))
                // Panneau ouvert et caméra par défaut (ni suivi, ni déplacement) : le circuit remonte.
                let panelWanted: Float = input.pushedUp && input.wantsThreeD && input.followedDriver == nil
                    && input.grid == nil && pan == .zero ? 1 : 0
                panelBlend += (panelWanted-panelBlend)*(1-exp(-dt*7))
                let screenShift = Float((input.sceneRect.midY-view.bounds.midY)/view.bounds.height)-0.22*panelBlend
                target += up*screenShift*distance*0.89*morphProgress
                if let reverse { target = flatAnchor*(1-returnBlend)+reverse.target*returnBlend }
                let held = clampCameraTarget(target)
                // Un déplacement arrêté au bord de la carte ne s'accumule pas : le retour répond tout de suite.
                if morphProgress >= 0.999 && reverse == nil && pan != .zero {
                    pan.x -= target.x-held.x; pan.z -= target.z-held.z
                }
                target = target*(1-morphProgress)+held*morphProgress
                // Zoom sur les stands : cadrage propre (rangée horizontale en haut de l'écran), quel que soit l'orbite.
                var paddockBlend: Float = 0
                if input.zoomProgress > 0.001, reverse == nil, input.followedDriver == nil, input.focusProgress < 0.01,
                   gridCameraBlend == 0, let paddock = paddockCamera(viewHeight: Float(view.bounds.height),viewMidY: view.bounds.midY) {
                    paddockBlend = Float(min(1,input.zoomProgress))*morphProgress
                    // Caméra libre (débogage) : l'orbite de l'utilisateur s'ajoute au cadrage des stands.
                    let free = freeCamera
                    let wantedYaw = free ? paddock.yaw+(yaw-flatYaw) : paddock.yaw
                    cameraYaw += atan2(sin(wantedYaw-cameraYaw),cos(wantedYaw-cameraYaw))*paddockBlend
                    renderedYaw = cameraYaw
                    let wantedTarget = free ? paddock.target+pan : paddock.target
                    target = target*(1-paddockBlend)+wantedTarget*paddockBlend
                    let wantedDistance = free ? paddock.distance*zoom : paddock.distance
                    distance = pow(max(1,distance),1-paddockBlend)*pow(wantedDistance,paddockBlend)
                }
                let factor: Float = isCameraInitialized && !isMorphing ? 1-exp(-dt*6) : 1
                // Sous le doigt (et dans son élan), la carte suit sans retard.
                smoothedTarget += (target-smoothedTarget)*(isOrbitDragging || panVelocity != .zero ? 1 : factor)
                smoothedTarget = smoothedTarget*(1-morphProgress)+clampCameraTarget(smoothedTarget)*morphProgress
                cameraSettling = simd_distance(target,smoothedTarget) > 0.05 || abs(distance-smoothedDistance) > 0.05
                smoothedDistance += (distance-smoothedDistance)*factor
                isCameraInitialized = true
                let required=safePitch(target: smoothedTarget,distance: smoothedDistance,yaw: cameraYaw)
                lowerPitchLimit = required
                let elastic = softPitch(pitch,low: minimumPitch,high: maximumPitch)
                let overhead = Float.pi/2-0.0001
                let desired = reverse.map { overhead*(1-returnBlend)+$0.pitch*returnBlend }
                    ?? (overhead*(1-morphProgress)+elastic*morphProgress)
                let paddockPitch = freeCamera ? Self.paddockPitch+freePitchOffset : Self.paddockPitch
                let framed = desired*(1-paddockBlend)+paddockPitch*paddockBlend
                if isMorphing || !isCameraInitialized { renderedPitch = framed }
                else { renderedPitch += (framed-renderedPitch)*(1-exp(-dt*8)) }
                // The analytic disk constraint is a hard floor even while easing.
                renderedPitch=max(freeCamera && paddockBlend > 0.5 ? 0.02 : required,min(Float.pi/2-0.0001,renderedPitch))
                let direction = SIMD3<Float>(sin(cameraYaw)*cos(renderedPitch),sin(renderedPitch),cos(cameraYaw)*cos(renderedPitch))
                var eye=smoothedTarget+direction*smoothedDistance
                let ground=options.terrain ? self.environment.terrain.height(east: eye.x,north: -eye.z) : 0
                let closeClearance: Float = freeCamera && input.zoomProgress > 0.5 ? 1.5 : 35 - 32*gridCameraBlend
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
            updateViewFill()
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
            updateGarageRoofs()
            startGantry?.update(dt: dt,running: input.grid != nil && input.wantsThreeD && morphProgress > 0.98)
            updateGroundDetail(dt: dt)
            let followedPoint: SIMD3<Float>? = input.grid != nil ? nil
                : input.followedDriver.flatMap { sourcePositions[$0] }.map { world($0,lift: 2) }
            startingGrid.animate(dt: dt, morph: morphProgress, elevation: elevationProgress,
                exitProgress: input.isCircuitSwitchExit ? Float(max(0,input.trackProgress)) : 1)
            let unscaledEye=SIMD3(camera.position.x,camera.position.y/max(0.000001,elevationProgress),camera.position.z)
            updateOcclusion(camera: unscaledEye,target: morphProgress > 0.99 ? followedPoint : nil,
                stands: morphProgress > 0.99 && input.zoomProgress > 0.5 && input.grid == nil ? standPoints() : [],dt: dt)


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
        func confirmRenderedFrame() {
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

        func project(_ point: SIMD3<Float>) -> CGPoint? {
            var point=point;point.y*=elevationProgress
            return projectRendered(point)
        }
        func projectRendered(_ point: SIMD3<Float>) -> CGPoint? {
            guard let view else { return nil }
            let backward=camera.transform.matrix.columns.2
            let forward = -SIMD3<Float>(backward.x,backward.y,backward.z)
            guard simd_dot(point-camera.position,forward)>0,let p=view.project(point),
                  view.bounds.insetBy(dx: -50,dy: -50).contains(p) else { return nil }
            return p
        }

        func projectedPath(_ points: [CGPoint], closed: Bool, stride step: Int) -> Path {
            var path = Path(), hasPoint = false
            for (i,source) in points.enumerated() where i % step == 0 || i == points.count-1 {
                guard let p = project(world(source,lift: 1)) else { continue }
                if hasPoint { path.addLine(to: p) } else { path.move(to: p); hasPoint = true }
            }
            if closed { path.closeSubpath() }; return path
        }

        func clampCameraTarget(_ point: SIMD3<Float>) -> SIMD3<Float> {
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
        func safePitch(target: SIMD3<Float>,distance: Float,yaw: Float) -> Float {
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
        func softPitch(_ value: Float,low: Float,high: Float) -> Float {
            let margin: Float = min(0.10,(high-low)/3)
            guard margin > 0 else { return low }
            if value < low+margin { return low+margin*exp((value-low-margin)/margin) }
            if value > high-margin { return high-margin*exp((high-margin-value)/margin) }
            return value
        }
        func resistedPitch(_ value: Float) -> Float {
            let limit = min(maximumPitch,max(lowerPitchLimit,value))
            let delta = value-limit
            return limit + delta/(1+abs(delta)/0.12)
        }
        /// Une vingtaine de points répartis sur les garages et les emplacements d'arrêt.
        func standPoints() -> [SIMD3<Float>] {
            let centres = (input.pitFacilities?.garageSegments.compactMap { $0.geometry?.center } ?? [])
                .map { CGPoint(x: $0.x,y: $0.y) }
            let stops = (input.pitFacilities?.pitstopZones ?? []).compactMap { zone -> CGPoint? in
                guard let polygon = zone.geometry?.polygon.filter({ $0.count >= 2 }), !polygon.isEmpty else { return nil }
                return CGPoint(x: polygon.map { $0[0] }.reduce(0,+)/Double(polygon.count),
                               y: polygon.map { $0[1] }.reduce(0,+)/Double(polygon.count))
            }
            return stride(from: 0,to: centres.count,by: max(1,centres.count/12)).map { world(centres[$0],lift: 6) }
                + stops.map { world($0,lift: 1.5) }
        }
        static var paddockPitch: Float { 0.96 }
        /// Caméra du zoom sur les stands, aux mêmes échelle et orientation que la vue 2D : le glissement garde ses butées.
        func paddockCamera(viewHeight: Float,viewMidY: CGFloat) -> (target: SIMD3<Float>,yaw: Float,distance: Float)? {
            let size = input.sceneRect.size
            guard let facilities = input.pitFacilities, let building = facilities.f1Garages,
                  let base = TrackDisplayTransform(referencePoints: input.trackPoints,size: size),
                  let metrics = PaddockZoomMetrics.make(trackPoints: input.trackPoints,pitLanePoints: input.pitLanePoints,
                    building: building,garageCount: facilities.physicalGarageCount,size: size,
                    buildingDisplayOffset: input.garageDisplayOffset) else { return nil }
            let centre = FacilityGeometryHelper.center(of: building.geometry)
            let origin = base.convert(centre)
            let x = base.convert(CGPoint(x: centre.x+1,y: centre.y)), y = base.convert(CGPoint(x: centre.x,y: centre.y+1))
            let ax = x.x-origin.x, ay = x.y-origin.y, bx = y.x-origin.x, by = y.y-origin.y
            let determinant = ax*by-bx*ay
            guard abs(determinant) > 1e-12 else { return nil }
            // Droite de l'écran (avant la rotation 2D) ramenée dans le repère du plan FIA.
            let right = CGVector(dx: cos(metrics.targetRotation),dy: -sin(metrics.targetRotation))
            let source = SIMD2<Double>(Double((right.dx*by-bx*right.dy)/determinant),Double((ax*right.dy-right.dx*ay)/determinant))
            let m = environment.mapping.matrix
            let yaw = Float(atan2(source.x*m[0][1]+source.y*m[1][1],source.x*m[0][0]+source.y*m[1][0]))
            let metresPerPoint = Float(hypot(m[0][0],m[0][1]))/Float(max(0.000001,base.scale*metrics.targetScale))
            let distance = viewHeight*metresPerPoint/(2*tan(24*Float.pi/180))
            // La 2D place la rangée à 27 % de la hauteur de la scène : la caméra vise donc plus bas qu'elle.
            let above = Float(viewMidY-(input.sceneRect.minY+0.27*size.height))
            let ground = above*metresPerPoint/sin(Self.paddockPitch)
            let target = world(centre,lift: 2) + SIMD3(sin(yaw),0,cos(yaw))*ground
                - SIMD3(cos(yaw),0,-sin(yaw))*Float(input.panX)*metresPerPoint
            return (target,yaw,distance)
        }
        @objc func move(_ gesture: UIPanGestureRecognizer) {
            guard sceneReady, morphProgress > 0.99 else { return }
            // Sur les stands zoomés, le doigt fait défiler la rangée au lieu de déplacer la carte.
            if input.zoomProgress > 0.5 && input.grid == nil && !freeCamera {
                orbitVelocity = .zero; panVelocity = .zero; isOrbitDragging = false
                let moved = gesture.translation(in: view).x, ended = gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed
                input.onPaddockPan(moved,ended ? moved+gesture.velocity(in: view).x*0.18 : moved,ended)
                return
            }
            if input.grid != nil {
                orbitVelocity = .zero; panVelocity = .zero; isOrbitDragging = false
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
                beginCameraGesture()
            case .changed:
                let delta = gesture.translation(in: view); gesture.setTranslation(.zero,in: view)
                // Un second doigt posé en route laisse la main à la rotation et au zoom.
                guard gesture.numberOfTouches == 1 else { panVelocity = .zero; return }
                translateMap(SIMD2(Float(delta.x),Float(delta.y)))
                let v = gesture.velocity(in: view)
                panVelocity = simd_clamp(SIMD2(Float(v.x),Float(v.y)),SIMD2(repeating: -3000),SIMD2(repeating: 3000))
                lastOrbitMovement=CACurrentMediaTime()
            case .ended,.cancelled,.failed:
                endCameraGesture(gesture.state)
            default: break
            }
        }
        /// Rotation, inclinaison et zoom : seulement dans la vue 3D libre.
        var canSteerCamera: Bool { sceneReady && morphProgress > 0.99 && (input.zoomProgress < 0.5 || freeCamera) && input.grid == nil }
        func beginCameraGesture() {
            gridOrientationTarget = nil
            isOrbitDragging=true; orbitVelocity = .zero; panVelocity = .zero
            lastOrbitMovement=CACurrentMediaTime()
        }
        /// L'élan ne continue que si le doigt bougeait encore au moment de se lever.
        func endCameraGesture(_ state: UIGestureRecognizer.State) {
            isOrbitDragging=false
            if state != .ended || CACurrentMediaTime()-lastOrbitMovement>0.10 { orbitVelocity = .zero; panVelocity = .zero }
        }
        /// Déplace la carte avec le doigt : `delta` en points d'écran.
        func translateMap(_ delta: SIMD2<Float>) {
            let right = SIMD3<Float>(cos(yaw),0,-sin(yaw)), forward = SIMD3<Float>(sin(yaw),0,cos(yaw))
            // Mètres par point à la distance visée (champ vertical de 48°) ; incliné, un point vertical couvre plus de sol.
            let metres = smoothedDistance*2*tan(24*Float.pi/180)/Float(max(1,view?.bounds.height ?? 800))
            pan += (-right*delta.x-forward*delta.y/max(0.35,sin(pitch)))*metres
            pan.x = min(5000,max(-5000,pan.x)); pan.z = min(5000,max(-5000,pan.z))
        }
        @objc func rotate(_ gesture: UIRotationGestureRecognizer) {
            guard canSteerCamera else { return }
            switch gesture.state {
            case .began:
                beginCameraGesture()
            case .changed:
                yaw += Float(gesture.rotation); gesture.rotation = 0
                orbitVelocity.x = min(4,max(-4,Float(gesture.velocity)))
                lastOrbitMovement=CACurrentMediaTime()
            case .ended,.cancelled,.failed:
                endCameraGesture(gesture.state)
            default: break
            }
        }
        /// Deux doigts qui glissent ensemble vers le haut ou le bas : inclinaison.
        @objc func tilt(_ gesture: UIPanGestureRecognizer) {
            guard canSteerCamera else { return }
            switch gesture.state {
            case .began:
                beginCameraGesture()
            case .changed:
                let delta = gesture.translation(in: view); gesture.setTranslation(.zero,in: view)
                if freeCamera && input.zoomProgress > 0.5 {
                    freePitchOffset = min(0.6,max(-0.93,freePitchOffset+Float(delta.y)*orbitSensitivity))
                    return
                }
                pitch=resistedPitch(pitch+Float(delta.y)*orbitSensitivity)
                orbitVelocity.y = min(2.5,max(-2.5,Float(gesture.velocity(in: view).y)*orbitSensitivity))
                lastOrbitMovement=CACurrentMediaTime()
            case .ended,.cancelled,.failed:
                endCameraGesture(gesture.state)
            default: break
            }
        }
        @objc func pinch(_ gesture: UIPinchGestureRecognizer) {
            guard morphProgress > 0.99, input.zoomProgress < 0.5 || freeCamera else { return }
            guard input.grid == nil else { return }
            orbitVelocity = .zero; panVelocity = .zero
            zoom = min(2.5,max(0.15,zoom/Float(gesture.scale))); gesture.scale = 1
        }
        @objc func tap(_ gesture: UITapGestureRecognizer) {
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

extension M3DLiveRenderer.Coordinator: UIGestureRecognizerDelegate {
    private func isTilt(_ gesture: UIGestureRecognizer) -> Bool {
        (gesture as? UIPanGestureRecognizer)?.minimumNumberOfTouches == 2
    }

    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard isTilt(gesture), let tilt = gesture as? UIPanGestureRecognizer, tilt.numberOfTouches == 2 else { return true }
        // Comme dans Plans : deux doigts côte à côte qui glissent verticalement.
        let first = tilt.location(ofTouch: 0,in: view), second = tilt.location(ofTouch: 1,in: view)
        let moved = tilt.translation(in: view)
        return abs(moved.y) > abs(moved.x)*1.5 && abs(first.y-second.y) < abs(first.x-second.x)
    }

    /// Rotation et zoom vont ensemble ; l'inclinaison et le toucher restent seuls.
    func gestureRecognizer(_ gesture: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        !isTilt(gesture) && !isTilt(other) && !(gesture is UITapGestureRecognizer) && !(other is UITapGestureRecognizer)
    }
}
