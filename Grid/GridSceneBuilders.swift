import ModelIO
import RealityKit
import SwiftUI
import simd

// MARK: - Lighting
@MainActor
func addLighting(
  to rig: Entity,
  length: Float,
  height: Float
) {
  let groundY =
    -height / 2
  let focusX =
    FocusZone
    .distance
    * length
  let focusPoint =
    SIMD3<Float>(
      focusX,
      groundY,
      0
    )
  // -------------------------------------------------
  // Key spot
  // -------------------------------------------------
  let keyPosition =
    SIMD3<Float>(
      focusX
        - 0.6 * length,
      groundY
        + 2.6 * length,
      0.8 * length
    )
  let keyDistance =
    simd_length(
      focusPoint
        - keyPosition
    )
  let innerRadius =
    FocusZone
    .depth
    * length
    / 2
  let outerRadius =
    innerRadius
    * FocusZone.softness
  let keyInner =
    atan2(
      innerRadius,
      keyDistance
    )
  let keyOuter =
    atan2(
      outerRadius,
      keyDistance
    )
  let key =
    SpotLight()
  key.light =
    SpotLightComponent(
      color:
        UIColor(
          red:
            1.0,
          green:
            0.94,
          blue:
            0.85,
          alpha:
            1.0
        ),
      intensity:
        spotLumens(
          illuminance:
            LightingSettings
            .keyIlluminance,
          coneAngle:
            keyOuter,
          distance:
            keyDistance
        ),
      innerAngleInDegrees:
        keyInner
        * 180
        / .pi,
      outerAngleInDegrees:
        keyOuter
        * 180
        / .pi,
      attenuationRadius:
        keyDistance
        * 3
    )
  key.shadow =
    SpotLightComponent
    .Shadow()
  rig.addChild(
    key
  )
  key.look(
    at:
      focusPoint,
    from:
      keyPosition,
    relativeTo:
      rig
  )
  // -------------------------------------------------
  // Spill
  // -------------------------------------------------
  let spillPosition =
    SIMD3<Float>(
      0,
      groundY
        + 1.6 * length,
      0
    )
  let spillTarget =
    SIMD3<Float>(
      focusX
        + 12 * length,
      groundY
        + 0.3 * height,
      0
    )
  let spillDistance =
    simd_length(
      spillTarget
        - spillPosition
    )
  let spillInnerDegrees: Float =
    1.0
  let spillOuterDegrees: Float =
    3.2
  let spill =
    SpotLight()
  spill.light =
    SpotLightComponent(
      color:
        UIColor(
          red:
            0.80,
          green:
            0.88,
          blue:
            1.0,
          alpha:
            1.0
        ),
      intensity:
        spotLumens(
          illuminance:
            LightingSettings
            .spillIlluminance,
          coneAngle:
            spillOuterDegrees
            * .pi
            / 180,
          distance:
            spillDistance
        ),
      innerAngleInDegrees:
        spillInnerDegrees,
      outerAngleInDegrees:
        spillOuterDegrees,
      attenuationRadius:
        spillDistance
        * 1.5
    )
  rig.addChild(
    spill
  )
  spill.look(
    at:
      spillTarget,
    from:
      spillPosition,
    relativeTo:
      rig
  )
  // -------------------------------------------------
  // Ambient
  // -------------------------------------------------
  let ambient =
    DirectionalLight()
  ambient.light.color =
    UIColor(
      red:
        0.75,
      green:
        0.85,
      blue:
        1.0,
      alpha:
        1.0
    )
  ambient.light.intensity =
    LightingSettings
    .ambientIntensity
  rig.addChild(
    ambient
  )
  ambient.look(
    at:
      .zero,
    from:
      SIMD3<Float>(
        0.3,
        1.0,
        -0.2
      ),
    relativeTo:
      rig
  )
}
// MARK: - Car Spotlight
@MainActor
func makeCarSpotlight(
  above carPosition:
    SIMD3<Float>,
  length:
    Float
) -> Entity {
  let spotHeight =
    3 * length
  let position =
    SIMD3<Float>(
      carPosition.x,
      carPosition.y
        + spotHeight,
      carPosition.z
    )
  let outerAngleDegrees: Float =
    24
  let outerAngleRadians =
    outerAngleDegrees
    * .pi
    / 180
  let spot =
    SpotLight()
  spot.light =
    SpotLightComponent(
      color:
        .white,
      intensity:
        spotLumens(
          illuminance:
            TopDownSettings
            .spotIlluminance,
          coneAngle:
            outerAngleRadians,
          distance:
            spotHeight
        ),
      innerAngleInDegrees:
        12,
      outerAngleInDegrees:
        outerAngleDegrees,
      attenuationRadius:
        spotHeight
        * 2.5
    )
  spot.shadow =
    SpotLightComponent
    .Shadow()
  spot.position =
    position
  spot.look(
    at:
      carPosition,
    from:
      position,
    relativeTo:
      nil
  )
  spot.isEnabled =
    false
  return spot
}
// MARK: - Spot Lumens
func spotLumens(
  illuminance:
    Float,
  coneAngle:
    Float,
  distance:
    Float
) -> Float {
  let solidAngle =
    2
    * Float.pi
    * (1
      - cos(
        coneAngle
      ))
  return
    illuminance
    * solidAngle
    * distance
    * distance
}
// MARK: - Grid Position
func gridPosition(
  position:
    Int,
  width:
    Float,
  length:
    Float
) -> SIMD3<Float> {
  guard position >= 1
  else {
    return .zero
  }
  let lateralSpacing =
    width * 2
  let longitudinalSpacing =
    length * 1.1
  let index =
    position - 2
  let row =
    index / 2
  let side =
    index % 2
  _ = row
  let z: Float
  let closeSpacing: Float
  if side == 0 {
    z =
      lateralSpacing / 2
    closeSpacing =
      0.65
  } else {
    z =
      -lateralSpacing / 2
    closeSpacing =
      0
  }
  let x =
    Float(position)
    * longitudinalSpacing
    - closeSpacing
    * length
  return SIMD3<Float>(
    x,
    0,
    z
  )
}
// MARK: - Make Car
@MainActor
func makeCar(
  from template:
    Entity,
  color:
    UIColor,
  center:
    SIMD3<Float>,
  imageBasedLight:
    Entity?
) -> Entity {
  let car =
    Entity()
  if let imageBasedLight {
    car.components.set(
      ImageBasedLightReceiverComponent(
        imageBasedLight:
          imageBasedLight
      )
    )
  }
  let body =
    template.clone(
      recursive:
        true
    )
  body.position =
    -center
  car.addChild(
    body
  )
  // -------------------------------------------------
  // Material
  // -------------------------------------------------
  var material =
    PhysicallyBasedMaterial()
  material.baseColor =
    .init(
      tint:
        color
    )
  material.metallic =
    0.25
  material.roughness =
    0.35
  material.clearcoat =
    1.0
  material.clearcoatRoughness =
    0.1
  material.faceCulling =
    .none
  // -------------------------------------------------
  // Application matériau
  // -------------------------------------------------
  body.forEachInHierarchy {
    node in
    guard
      var model =
        node.components[
          ModelComponent.self
        ]
    else {
      return
    }
    let count =
      max(
        model.mesh
          .expectedMaterialCount,
        1
      )
    model.materials =
      Array(
        repeating:
          material,
        count:
          count
      )
    node.components.set(
      model
    )
  }
  return car
}

@MainActor
func updateCarColor(car: Entity, color: UIColor) {

  car.forEachInHierarchy { node in

    guard var model = node.components[ModelComponent.self] else {
      return
    }

    model.materials = model.materials.map { material in

      guard var pbr = material as? PhysicallyBasedMaterial else {
        return material
      }

      pbr.baseColor = .init(tint: color)
      return pbr
    }

    node.components.set(model)
  }
}
