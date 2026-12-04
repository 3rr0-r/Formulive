//
//  M3DLiveRenderer+Occlusion.swift
//  Occlusion des bâtiments, révélation progressive et recouvrements du sol.
//

import SwiftUI
import RealityKit
import UIKit
import QuartzCore
import simd

extension M3DLiveRenderer.Coordinator {
        // Slab intersection against immutable world-space bounds. Re-evaluate
        // at 10Hz; opacity eases each frame, with no geometry rebuilding.
        func segmentInterval(from origin: SIMD3<Float>,to target: SIMD3<Float>,
                                     min lo: SIMD3<Float>,max hi: SIMD3<Float>) -> (Float,Float)? {
            let d = target-origin
            var enter: Float = 0, leave: Float = 0.99999
            for axis in 0..<3 {
                if abs(d[axis]) < 0.00001 {
                    if origin[axis] < lo[axis] || origin[axis] > hi[axis] { return nil }
                } else {
                    let a=(lo[axis]-origin[axis])/d[axis], b=(hi[axis]-origin[axis])/d[axis]
                    enter=max(enter,min(a,b)); leave=min(leave,max(a,b))
                    if enter > leave { return nil }
                }
            }
            return (enter,leave)
        }

        /// `stands` : points des stands zoomés à garder visibles ; tout bâtiment devant l'un d'eux s'efface.
        func updateOcclusion(camera eye: SIMD3<Float>,target: SIMD3<Float>?,stands: [SIMD3<Float>] = [],dt: Float) {
            occlusionElapsed += dt
            let focusChanged = (target == nil) != (lastOcclusionTarget == nil)
            let rayMoved: Bool
            if let target, let previous = lastOcclusionTarget, let previousEye = lastOcclusionEye {
                rayMoved = simd_length_squared(target-previous)>0.0001 || simd_length_squared(eye-previousEye)>0.0001
            } else { rayMoved = target != nil }
            let standsMoved = stands.isEmpty ? lastStandsEye != nil
                : lastStandsEye.map { simd_length_squared(eye-$0)>0.01 } ?? true
            if occlusionElapsed >= 0.1 && (occlusionDirty || focusChanged || rayMoved || standsMoved) {
                lastStandsEye = stands.isEmpty ? nil : eye
                occlusionElapsed = 0
                occlusionDirty = false; lastOcclusionEye = eye; lastOcclusionTarget = target
                for i in occluders.indices {
                    let item=occluders[i]
                    var desired = item.baseOpacity
                    if !item.terrain, stands.contains(where: { point in
                        segmentInterval(from: eye,to: point,min: item.min,max: item.max) != nil
                            && item.surface?.intersects(from: eye,to: point) == true
                    }) { desired=0 }
                    if let target {
                        // No halo and no inflated box. Only a real intersection
                        // between the camera and the selected driver hides a building.
                        if let (a,b)=segmentInterval(from: eye,to: target,min: item.min,max: item.max) {
                            if !item.terrain {
                                if item.surface?.intersects(from: eye,to: target) == true { desired=0 }
                            } else if options.terrain {
                                let d=target-eye
                                for j in 0...16 {
                                    let t=a+(b-a)*Float(j)/16,q=eye+d*t
                                    if simd_length(SIMD2(q.x-target.x,q.z-target.z)) < 2 { continue }
                                    if q.y < self.environment.terrain.height(east: q.x,north: -q.z) { desired=0;break }
                                }
                            }
                        }
                    }
                    occluders[i].targetOpacity=desired
                    if abs(occluders[i].opacity-desired)>0 { hasOcclusionFades = true }
                }
            }
            // No per-building opacity scan at display refresh once all values
            // have settled. A new target or new geometry wakes the scan again.
            guard hasOcclusionFades else { return }
            hasOcclusionFades = false
            let ease=1-exp(-dt*9)
            for i in occluders.indices {
                let old=occluders[i].opacity, desired=occluders[i].targetOpacity
                if old == desired { continue }
                let next=abs(old-desired)<0.008 ? desired : old+(desired-old)*ease
                if next != desired { hasOcclusionFades = true }
                occluders[i].opacity=next
                if let batch=occluders[i].batch { batch.setOpacity(next,part: occluders[i].batchPart) }
                else { occluders[i].entity.components.set(OpacityComponent(opacity: next)) }
            }
            for batch in preparedBatches { batch.commit() }
        }

        func addBuildingReveal(_ model: ModelEntity,to parent: Entity) {
            lastDecorBuildings = nil
            let container=Entity();container.name=model.name
            container.addChild(model);parent.addChild(container)
            // Jumeau « non éclairé » (même maillage, autres matériaux) : fondu de l'éclairage des bâtiments.
            if !model.name.hasPrefix("garage_") {
                let twin = model.clone(recursive: false)
                twin.name = model.name + "_flat"
                if var m = twin.model { m.materials = M3DPreparedBuildingBatch.materials(color: buildingColor(), solar: false, occluding: hidingTrack, colours: environment.landmarkColours ?? []); twin.model = m }
                twin.isEnabled = false
                container.addChild(twin)
                buildingTwins.append((lit: model, flat: twin))
            }
            container.components.set(OpacityComponent(opacity: 0))
            let bounds=model.visualBounds(relativeTo: decor),c=(bounds.min+bounds.max)*0.5
            let center=environment.mapBoundary.center
            let radius=max(1,environment.mapBoundary.radiusMeters)
            let distance=simd_length(SIMD2(c.x-center[0],-c.z-center[1]))
            buildingReveals.append(BuildingReveal(container: container,delay: min(1,distance/radius)*buildingWaveDuration))
        }
        func restartBuildingReveal() {
            buildingRevealElapsed=0
            for i in buildingReveals.indices {
                buildingReveals[i].opacity=0
                buildingReveals[i].container.components.set(OpacityComponent(opacity: 0))
            }
        }
        func updateBuildingReveal(dt: Float) {
            guard let elapsed=buildingRevealElapsed else { return }
            let next=elapsed+dt
            buildingRevealElapsed=next
            for i in buildingReveals.indices {
                let u=max(0,min(1,(next-buildingReveals[i].delay)/buildingFadeDuration))
                let alpha=u*u*(3-2*u)
                if abs(alpha-buildingReveals[i].opacity)>0.001 || (alpha==1 && buildingReveals[i].opacity<1) {
                    buildingReveals[i].opacity=alpha
                    buildingReveals[i].container.components.set(OpacityComponent(opacity: alpha))
                }
            }
            if next>=buildingWaveDuration+buildingFadeDuration { buildingRevealElapsed=nil }
        }

        func buildingColor() -> UIColor {
            var r: CGFloat=0,g: CGFloat=0,b: CGFloat=0,a: CGFloat=1
            UIColor(CIRCUIT_MAP_COLORS["building"] ?? Color(white: 0.075)).getRed(&r,green: &g,blue: &b,alpha: &a)
            let gain=Circuit3DBuildingStyle.brightness
            return UIColor(red: min(1,r*gain),green: min(1,g*gain),blue: min(1,b*gain),alpha: 1)
        }
        func groundMaterial(texture: TextureResource, area: M3DGroundArea? = nil) -> any RealityKit.Material {
            shaderMaterial(texture: texture, area: area, lit: usesLitSceneMaterials)
                ?? M3DSolarMaterials.surface(texture: texture, solar: usesLitSceneMaterials)
        }
        /// `area` : textures fines d'une tuile proche ; sinon celles de tout le circuit.
        func shaderMaterial(texture: TextureResource, area: M3DGroundArea?, lit: Bool) -> (any RealityKit.Material)? {
            guard let area = area ?? groundArea else { return nil }
            return M3DWaterMaterial.make(ground: texture, area: area, lit: lit, state: groundState)
        }
        /// Sol de piste réel : chaque surface a son matériau éclairé et, comme les tuiles, sa copie non éclairée.
        func addTrackGround(_ meshes: [(kind: Int, mesh: MeshResource)], floodlit: Bool) {
            guard let area = trackArea ?? groundArea else { return }
            trackFloodlit = floodlit
            let root = Entity(); root.name = "track_ground"
            for (kind, mesh) in meshes {
                guard let base = M3DTrackGround.material(kind: kind, area: area, lit: usesLitSceneMaterials, state: groundState, floodlit: floodlit),
                      let flat = M3DTrackGround.material(kind: kind, area: area, lit: false, state: groundState, floodlit: floodlit) else { return }
                let model = ModelEntity(mesh: mesh, materials: [base])
                model.components.set(DynamicLightShadowComponent(castsShadow: false))
                let overlay = ModelEntity(mesh: mesh, materials: [flat])
                overlay.name = "ground_flat_overlay"
                // Écart commun à toutes les copies : leur ordre d'empilement est conservé.
                overlay.position.y = 0.02
                overlay.components.set(ModelSortGroupComponent(group: sceneSort, order: 2))
                overlay.isEnabled = overlayOpacityNow > 0.002
                if overlayOpacityNow < 0.999 { overlay.components.set(OpacityComponent(opacity: overlayOpacityNow)) }
                model.addChild(overlay); root.addChild(model)
                groundOverlays.append(overlay)
                trackPieces.append((model, kind))
            }
            trackGroundHasPit = trackPieces.contains { M3DTrackGround.kinds[$0.kind].name == "pit" }
            root.components.set(OpacityComponent(opacity: morphProgress))
            decor.addChild(root); trackGround = root
            lastOverlayOpacity = -1
        }
        /// Routes et eau apparaissent avec le relief (à plat, la vue reste identique à la 2D) ;
        /// la lumière des lampadaires suit leur fondu.
        func updateGroundShader() {
            guard groundArea != nil else { return }
            let state = M3DWaterMaterial.state(strength: morphProgress,
                glow: usesSolarMaterials ? streetOpacity * streetOpacity : 0)
            guard state != groundState else { return }
            groundState = state
            func apply(_ model: inout ModelComponent) {
                model.materials = model.materials.map { M3DWaterMaterial.setting(state, on: $0) }
            }
            terrainBaseMaterial = terrainBaseMaterial.map { M3DWaterMaterial.setting(state, on: $0) }
            for key in Array(terrainTiles.keys) {
                guard var tile = terrainTiles[key] else { continue }
                apply(&tile.baseModel)
                if var model = tile.model.model { apply(&model); tile.model.model = model }
                terrainTiles[key] = tile
            }
            for overlay in groundOverlays {
                if var model = overlay.model { apply(&model); overlay.model = model }
            }
            for piece in trackPieces {
                if var model = piece.model.model { apply(&model); piece.model.model = model }
            }
        }

        func addGroundOverlay(to tile: ModelEntity, texture detail: TextureResource? = nil, area: M3DGroundArea? = nil) {
            guard let texture = detail ?? surfaceTexture, let mesh = tile.model?.mesh else { return }
            // Les tuiles affinées (détail) remplacent les tuiles grossières : elles ont leur propre copie non éclairée.
            tile.children.filter { $0.name == "ground_flat_overlay" }.forEach { $0.removeFromParent() }
            groundOverlays.removeAll { $0.parent == nil }
            var material = UnlitMaterial(color: .white, applyPostProcessToneMap: false)
            material.color = .init(tint: .white, texture: .init(texture))
            let overlay = ModelEntity(mesh: mesh,
                materials: [shaderMaterial(texture: texture, area: area, lit: false) ?? material])
            overlay.name = "ground_flat_overlay"
            overlay.position.y = 0.25
            overlay.components.set(ModelSortGroupComponent(group: sceneSort, order: 1))
            // État courant dès la création : une copie neuve ne doit jamais couvrir le sol éclairé pendant une image.
            overlay.isEnabled = overlayOpacityNow > 0.002
            if overlayOpacityNow < 0.999 { overlay.components.set(OpacityComponent(opacity: overlayOpacityNow)) }
            tile.addChild(overlay)
            groundOverlays.append(overlay)
            lastOverlayOpacity = -1
        }
        func updateGroundOverlays(dt: Float) {
            updateGroundShader()
            let wantsLit = options.realisticSunlight && input.solarLocation != nil && input.grid == nil
            if !wantsLit, lastPhysicalLighting == true, !lightingHeld, litFade > 0.001 { lightingHeld = true }
            litFade += max(-dt / 0.9, min(dt / 1.2, (wantsLit ? 1 : 0) - litFade))
            if lightingHeld, litFade <= 0.001 { lightingHeld = false; litFade = 0; updateSunlight(force: true) }
            let twinOpacity: Float = usesLitSceneMaterials ? max(0, 1 - litFade) : 0
            if abs(twinOpacity - lastTwinOpacity) > 0.004 || (twinOpacity == 0) != (lastTwinOpacity == 0)
                || (twinOpacity >= 0.999) != (lastTwinOpacity >= 0.999) {
                lastTwinOpacity = twinOpacity
                for pair in buildingTwins {
                    pair.flat.isEnabled = twinOpacity > 0.002
                    pair.lit.isEnabled = twinOpacity < 0.999 // jamais deux surfaces confondues : pas de scintillement aux extrémités
                    if twinOpacity >= 0.999 { pair.flat.components.remove(OpacityComponent.self) }
                    else { pair.flat.components.set(OpacityComponent(opacity: twinOpacity)) }
                }
            }
            let opacity: Float = usesLitSceneMaterials ? max(0, 1 - litFade * morphProgress) : 0
            overlayOpacityNow = opacity
            guard abs(opacity - lastOverlayOpacity) > 0.004 || (opacity == 0) != (lastOverlayOpacity == 0)
                || (opacity >= 0.999) != (lastOverlayOpacity >= 0.999) else { return }
            lastOverlayOpacity = opacity
            for overlay in groundOverlays {
                overlay.isEnabled = opacity > 0.002
                // Opaque = aucune composition transparente (évite les carrés clair/sombre aux extrémités du fondu).
                if opacity >= 0.999 { overlay.components.remove(OpacityComponent.self) }
                else { overlay.components.set(OpacityComponent(opacity: opacity)) }
            }
        }
}
