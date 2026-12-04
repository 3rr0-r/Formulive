//
//  M3DLiveRenderer+Lighting.swift
//  Matériaux éclairés, éclairage public, ciel solaire, soleil et ambiance de la grille.
//

import SwiftUI
import RealityKit
import UIKit
import QuartzCore
import simd

extension M3DLiveRenderer.Coordinator {
        static var moonLux: Float { 4800 }

        func refreshLightingMaterials() {
            litFade = 0; lastOverlayOpacity = -1; lastTwinOpacity = -1
            defer { updateGroundOverlays(dt: 0) } // appliqué dans la même image que le changement de matériaux : pas de clignotement
            if let texture = surfaceTexture {
                terrainBaseMaterial = groundMaterial(texture: texture)
                for key in Array(terrainTiles.keys) {
                    guard var tile = terrainTiles[key] else { continue }
                    tile.baseModel.materials = [groundMaterial(texture: texture)]
                    if var model = tile.model.model {
                        model.materials = [groundMaterial(texture: tile.detail ?? texture, area: tile.area)]
                        tile.model.model = model
                    }
                    terrainTiles[key] = tile
                }
            }
            if let area = trackArea ?? groundArea {
                for piece in trackPieces {
                    guard var model = piece.model.model, let material = M3DTrackGround.material(kind: piece.kind, area: area,
                        lit: usesLitSceneMaterials, state: groundState, floodlit: trackFloodlit) else { continue }
                    model.materials = [material]; piece.model.model = model
                }
            }
            applyBuildingMaterials()
            for (entity, color) in facilitySurfaces {
                if var model = entity.model {
                    model.materials = [entity.name == "fia_garage" ? garageMaterial(color: color)
                        : entity.name == "fia_garage_lamp" ? lampMaterial(color: color)
                        : M3DSolarMaterials.surface(color: color, solar: usesLitSceneMaterials)]
                    entity.model = model
                }
            }
        }

        func buildingMaterials() -> [any RealityKit.Material] {
            M3DPreparedBuildingBatch.materials(color: buildingColor(), solar: usesLitSceneMaterials,
                occluding: hidingTrack, glow: Float(windowGlowBucket)/Float(Self.windowGlowSteps),colours: environment.landmarkColours ?? [])
        }
        static var windowGlowSteps: Int { 10 }
        func applyBuildingMaterials() {
            let buildings = buildingMaterials()
            for batch in preparedBatches {
                if var model = batch.entity.model {
                    model.materials = batch.entity.name.hasPrefix("garage_")
                        ? Array(repeating: garageMaterial(color: buildingColor()),count: M3DPreparedBuildingBatch.opacitySteps+1) : buildings
                    batch.entity.model = model
                }
            }
        }
        var wantsHiddenTrack: Bool {
            options.buildingsHideTrack && input.followedDriver == nil && input.grid == nil
        }
        /// Vue d'ensemble : les bâtiments cachent la piste. En suivant un pilote, ceux posés sur le tracé restent translucides.
        func updateTrackOcclusion() {
            guard wantsHiddenTrack != hidingTrack else { return }
            hidingTrack = wantsHiddenTrack
            for batch in preparedBatches where !batch.entity.name.hasPrefix("garage_") {
                let order = ModelSortGroupComponent(group: sceneSort,
                    order: hidingTrack || batch.onTrack ? trackBuildingOrder : 5)
                batch.entity.components.set(order)
            }
            let flat = M3DPreparedBuildingBatch.materials(color: buildingColor(), solar: false, occluding: hidingTrack, colours: environment.landmarkColours ?? [])
            for pair in buildingTwins {
                if let order = pair.lit.components[ModelSortGroupComponent.self] { pair.flat.components.set(order) }
                if var model = pair.flat.model { model.materials = flat; pair.flat.model = model }
            }
            applyBuildingMaterials()
            for i in occluders.indices {
                guard let batch = occluders[i].batch, batch.onTrack else { continue }
                occluders[i].baseOpacity = hidingTrack ? 1 : Circuit3DBuildingStyle.trackOpacity
            }
            occlusionDirty = true
        }
        /// La nuit, les fenêtres s'allument au même rythme que les lampadaires.
        func updateWindowGlow(dt: Float) {
            let target: Float = usesSolarMaterials ? streetStrength * morphProgress : 0
            let step = dt / Self.lightFadeSeconds
            windowGlow += max(-step, min(step, target - windowGlow))
            let bucket = Int((windowGlow * Float(Self.windowGlowSteps)).rounded())
            guard bucket != windowGlowBucket else { return }
            windowGlowBucket = bucket
            if usesLitSceneMaterials { applyBuildingMaterials() }
        }
        static var lightFadeSeconds: Float { 1.6 }
        /// Face au soleil, on ne voit que des façades à l'ombre : une lumière douce, sans ombre, partie de la caméra
        /// les relève. Elle s'efface quand le soleil est derrière la caméra. Ce n'est pas physique, c'est un choix de lisibilité.
        func updateViewFill() {
            guard usesSolarMaterials, input.grid == nil else { return }
            let forward = camera.orientation.act(SIMD3<Float>(0,0,-1))
            let ahead = SIMD2(forward.x,forward.z), sunward = SIMD2(sunDirection.x,sunDirection.z)
            // 1 face au soleil, 0,5 de côté, 0 dos au soleil.
            let facing = simd_length(ahead) > 0.001 && simd_length(sunward) > 0.001
                ? (1 + simd_dot(simd_normalize(ahead),simd_normalize(sunward))) / 2 : 0
            skyFill.orientation = camera.orientation
            // 0,45 mesuré à Las Vegas : la vue face au soleil retrouve la luminosité de la vue dos au soleil.
            // La nuit, un quart du clair de lune suit la caméra : les façades à contre-lune restent lisibles.
            gridBaseFill = sunLux * 0.45 * facing + Self.moonLux * 0.25 * moonStrength
        }

        func prepareStreetLighting() {
            guard M3DStreetLightStyle.enabled, streetRoot == nil, streetTask == nil, !streetFailed else { return }
            // Snapshot only road centre lines, not filled road polygons, paths,
            // waterways or the FIA racing line. No new HTTP request is needed.
            let roads = groundMap.shapes.compactMap { shape -> M3DStreetLightGeometry.Road? in
                guard shape.category == "road", !shape.filled, shape.roadKind != .path else { return nil }
                return .init(path: shape.path.cgPath)
            }
            let environment = environment, relief = options.terrain, generation = buildGeneration
            streetTask = Task { @MainActor [weak self] in
                let started = CACurrentMediaTime()
                let worker = Task.detached(priority: .userInitiated) {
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
                    self.streetWarmup = 0.6
                    self.streetRoot = container
                    self.streetOpacity = 0
                    self.streetIntensityBucket = 0
                    self.decor.addChild(container)
                    self.streetTask = nil
                    NSLog("[Circuit3D][street-additive-v2] roads=%d lamps=%d batches=%d draws=%d spacing=%dm build=%.2fs nativeLights=0",
                          roads.count, geometry.count, geometry.batches.count, geometry.batches.count*2, Int(M3DStreetLightStyle.spacingMeters),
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

        func updateStreetLighting(dt: Float) {
            let target: Float = M3DStreetLightStyle.enabled && usesSolarMaterials
                ? streetStrength * morphProgress : 0
            // Built as soon as sunlight is on, not at nightfall: the lamps take seconds to prepare.
            if usesSolarMaterials { prepareStreetLighting() }
            guard let streetRoot else { return }
            // Drawn black first: the first draw of the additive shader stalls, and would swallow the fade.
            if streetWarmup > 0 { streetWarmup -= dt; return }
            if streetOpacity == 0 && target == 0 { streetRoot.isEnabled = false }
            if streetOpacity != target {
                // A steady fade: easing from zero looked like the lamps popping on.
                let step = dt / Self.lightFadeSeconds
                streetOpacity += max(-step, min(step, target - streetOpacity))
                // Alpha is deliberately ignored by additive blending. Fade
                // the emitted RGB instead, without rebuilding meshes/textures.
                let bucket = min(64,max(0,Int((streetOpacity*64).rounded())))
                if bucket != streetIntensityBucket {
                    streetIntensityBucket = bucket
                    // Squared: equal steps then look equal to the eye.
                    M3DStreetLighting.setIntensity(pow(Float(bucket)/64, 2), on: streetRoot)
                }
                streetRoot.isEnabled = bucket > 0
            }
        }

        func prepareSolarSky() {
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

        func updateSunlight(force: Bool = false) {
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
                moonStrength = 0; moon.light.intensity = 0; moon.isEnabled = false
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
            // Warm only near the horizon. These are sRGB values, much stronger once linear.
            let neutral = M3DSolarAtmosphere.smooth(0,15,altitude)
            let lightColor = UIColor(red: 1, green: CGFloat(0.55 + 0.41 * neutral),
                                     blue: CGFloat(0.30 + 0.62 * neutral), alpha: 1)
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
            // The second light is the camera fill (updateViewFill); only the sun casts shadows.
            if skyFill.parent == nil { root.addChild(skyFill) }
            skyFill.isEnabled = true; skyFill.shadow = nil; skyFill.light.color = .white
            skyFill.light.intensity = 0 // baseline: the grid studio keeps no fill
            // Fixed high moon (not astronomical): a cool, shadowless light that rises as the afterglow fades.
            moonStrength = Float(1 - M3DSolarAtmosphere.smooth(-8,-1,altitude))
            if moon.parent == nil { root.addChild(moon) }
            moon.look(at: .zero, from: SIMD3<Float>(-700,1100,600), relativeTo: nil)
            moon.components.set(DirectionalLightComponent(color: UIColor(red: 0.62, green: 0.73, blue: 1, alpha: 1),
                intensity: Self.moonLux * moonStrength, isRealWorldProxy: false))
            moon.isEnabled = moonStrength > 0
            sunDirection = toSun; sunLux = directLux
            captureGridAmbientBaseline()
            updateViewFill()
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
        func captureGridAmbientBaseline() {
            gridBaseSun = sun.light.intensity; gridBaseFill = skyFill.light.intensity
            gridBaseMoon = moonStrength * Self.moonLux
            gridBaseEnvironment = view?.environment.lighting.intensityExponent ?? originalEnvironmentExponent
            applyGridAmbient()
        }
        func applyGridAmbient() {
            let direct = 1-gridMood
            sun.light.intensity = gridBaseSun*direct
            skyFill.light.intensity = gridBaseFill*direct
            moon.light.intensity = gridBaseMoon*direct
            // The studio look ends at the same low ambient whatever the sky was.
            view?.environment.lighting.intensityExponent = gridBaseEnvironment+(-9-gridBaseEnvironment)*gridMood
        }
        func updateGridAmbient(dt: Float) {
            let target: Float = input.grid != nil && input.wantsThreeD && morphProgress > 0.98
                ? startingGrid.studioWeight : 0
            gridMood += (target-gridMood)*(1-exp(-dt*5))
            if gridMood < 0.0001 { gridMood = 0 }
            applyGridAmbient()
        }
        func garageMaterial(color: UIColor) -> any RealityKit.Material {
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

        func updateStartingGrid() {
            startingGrid.surfaceLift = trackGround == nil ? 0.68 : 0.47
            startingGrid.update(input.grid, circuit: input.circuit, points: input.trackPoints,
                environment: environment, terrain: options.terrain, sortGroup: sceneSort,
                failure: input.onGridFailure, ready: input.onGridReady)
        }
}
