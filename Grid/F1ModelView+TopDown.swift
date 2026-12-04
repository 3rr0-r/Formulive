//
//  F1ModelView+TopDown.swift
//  Transition de la grille vers la vue de dessus (animation, easing, rotation au toucher).
//

import ModelIO
import RealityKit
import SwiftUI
import simd

extension F1ModelView {
  @MainActor
  func transitionToTopDown(
    camera: Entity,
    root: Entity,
    height: Float,
    targetPosition: Int? = nil,
    currentTravelX: Float? = nil,
    currentTravelSpeed: Float? = nil
  ) async {

    guard !topDownRows.isEmpty else {
      return
    }

    let isTapTransition = targetPosition != nil

    // -------------------------------------------------
    // Détermine la rangée cible
    // -------------------------------------------------

    var targetRowIndex = 0
    var targetCarX: Float? = nil

    if let targetPosition,
      let targetCar = gridCarPositions.first(
        where: { $0.position == targetPosition }
      )
    {
      targetCarX = targetCar.x

      if let rowIndex = topDownRows.firstIndex(
        where: { $0.positions.contains(targetPosition) }
      ) {
        targetRowIndex = rowIndex
      }
    }

    if !topDownRows.indices.contains(targetRowIndex) {
      targetRowIndex = 0
    }

    // Le point final est toujours le centre de la rangée.
    let finalX =
      topDownRows[targetRowIndex].centerX

    // =================================================
    // TAP PENDANT LE TRAVELLING
    // =================================================

    if isTapTransition {

      let startX =
        currentTravelX ?? camera.transform.translation.x

      let inheritedSpeed =
        max(
          currentTravelSpeed ?? cameraTravelSpeed,
          0.001
        )

      // -------------------------------------------------
      // 1. CHECKPOINT LINÉAIRE
      // -------------------------------------------------
      //
      // Le travelling continue dans la même direction (-X), à vitesse
      // constante, jusqu'au prochain emplacement de grille.
      //
      // On utilise les positions réelles des voitures plutôt qu'un
      // espacement arbitraire afin que le raccord tombe exactement sur
      // une position connue de la grille.

      var checkpointPosition =
        targetCarX ?? finalX

      if checkpointPosition >= startX - 0.001 {

        if let nextCar = gridCarPositions
          .filter({ $0.x < startX - 0.001 })
          .min(by: {
            abs($0.x - startX)
              < abs($1.x - startX)
          })
        {
          checkpointPosition = nextCar.x

          if let rowIndex = topDownRows.firstIndex(
            where: {
              $0.positions.contains(
                nextCar.position
              )
            }
          ) {
            targetRowIndex = rowIndex
          }
        } else {
          checkpointPosition = startX
        }
      }

      let checkpointDistance =
        abs(
          checkpointPosition - startX
        )

      let checkpointDuration =
        checkpointDistance
        / inheritedSpeed

      if checkpointDuration > 0.0001 {

        var checkpointTransform =
          camera.transform

        checkpointTransform.translation.x =
          checkpointPosition

        let checkpointController =
          camera.move(
            to:
              checkpointTransform,
            relativeTo:
              root,
            duration:
              TimeInterval(
                checkpointDuration
              ),
            timingFunction:
              .linear
          )

        var lightController:
          AnimationPlaybackController? = nil

        if let lightRig {

          var lightTransform =
            lightRig.transform

          lightTransform.translation.x =
            checkpointPosition

          lightController =
            lightRig.move(
              to:
                lightTransform,
              relativeTo:
                root,
              duration:
                TimeInterval(
                  checkpointDuration
                ),
              timingFunction:
                .linear
            )
        }

        try? await Task.sleep(
          nanoseconds:
            UInt64(
              checkpointDuration
              * 1_000_000_000
            )
        )

        guard !Task.isCancelled else {
          checkpointController.stop()
          lightController?.stop()
          return
        }

        // Handoff exact : le point de départ de la parabole est
        // exactement le point d'arrivée de la translation.
        checkpointController.stop()

        var exactCheckpoint =
          camera.transform

        exactCheckpoint.translation.x =
          checkpointPosition

        camera.transform =
          exactCheckpoint

        if let lightRig {

          lightController?.stop()

          var exactLight =
            lightRig.transform

          exactLight.translation.x =
            checkpointPosition

          lightRig.transform =
            exactLight
        }

      } else {

        var exactCheckpoint =
          camera.transform

        exactCheckpoint.translation.x =
          checkpointPosition

        camera.transform =
          exactCheckpoint
      }

      // -------------------------------------------------
      // 2. TRAJECTOIRE PARABOLIQUE
      // -------------------------------------------------
      //
      // On utilise une Bézier quadratique :
      //
      //   P(t) = (1-t)^2 P0
      //        + 2(1-t)t P1
      //        + t^2 P2
      //
      // P0 = checkpoint
      // P2 = centre de la rangée cible
      //
      // Le point de contrôle P1 est placé dans la direction du travelling
      // (-X). La tangente initiale de la parabole est donc exactement la
      // même que celle du travelling.

      let startPosition =
        SIMD2<Float>(
          checkpointPosition,
          camera.transform.translation.y
        )

      let endPosition =
        SIMD2<Float>(
          topDownRows[targetRowIndex].centerX,
          height
        )

      let rotationDuration =
        TopDownSettings.transitionDuration

      // Pour que la vitesse initiale de la parabole soit celle héritée
      // du travelling : |B'(0)| / duration = inheritedSpeed.
      // Pour une Bézier quadratique, B'(0) = 2(P1-P0).
      let tangentLength =
        max(
          inheritedSpeed
          * Float(rotationDuration)
          / 2.0,
          0.01
        )

      let controlPosition =
        SIMD2<Float>(
          startPosition.x
            - tangentLength,
          startPosition.y
        )

      appLog(
        "🎥 Transition parabolique → "
          + "checkpoint=\(checkpointPosition), "
          + "final=\(endPosition.x), "
          + "vitesse=\(inheritedSpeed), "
          + "durée=\(rotationDuration), "
          + "tangente=\(tangentLength)"
      )

      // -------------------------------------------------
      // 3. LUMIÈRES
      // -------------------------------------------------

      lightingTask?.cancel()

      let currentLightRig =
        lightRig

      var travelingLights:
        [(entity: Entity, intensity: Float)] = []

      currentLightRig?.forEachInHierarchy {
        entity in

        if let light =
          entity.components[
            SpotLightComponent.self
          ]
        {
          travelingLights.append(
            (
              entity: entity,
              intensity: light.intensity
            )
          )
        }

        if let light =
          entity.components[
            DirectionalLightComponent.self
          ]
        {
          travelingLights.append(
            (
              entity: entity,
              intensity: light.intensity
            )
          )
        }
      }
        
        // -------------------------------------------------
        // Orientations de départ et d'arrivée
        // -------------------------------------------------
        //
        // On interpole directement entre les deux orientations plutôt
        // que de recalculer un "look at" à chaque frame : ce dernier
        // devient instable quand la direction de vue passe par la
        // verticale (cas dégénéré classique avec un vecteur "up" fixe),
        // ce qui provoquait les rotations à 180°.

        let startRotation = camera.transform.rotation

        let endRotation =
          simd_quatf(angle: -.pi / 2, axis: SIMD3<Float>(1, 0, 0))
          * simd_quatf(angle: -.pi / 2, axis: SIMD3<Float>(0, 0, 1))

      // -------------------------------------------------
      // 4. ANIMATION PARABOLIQUE
      // -------------------------------------------------

      let animationStart =
        ContinuousClock.now

      while true {

        let elapsed =
          animationStart.duration(
            to: .now
          )

        let components =
          elapsed.components

        let elapsedSeconds =
          Double(
            components.seconds
          )
          +
          Double(
            components.attoseconds
          )
          / 1_000_000_000_000_000_000.0

        let linearProgress =
          Float(
            min(
              1.0,
              max(
                0.0,
                elapsedSeconds
                  / rotationDuration
              )
            )
          )

        // Même profil que précédemment : pas d'accélération artificielle
        // au démarrage de la rotation et décélération douce à l'arrivée.
        let progress =
          tapRotationProgress(
            linearProgress
          )

        let oneMinusProgress =
          1.0 - progress

        // -------------------------------------------------
        // Position Bézier
        // -------------------------------------------------

        let position2D =
          oneMinusProgress
            * oneMinusProgress
            * startPosition
          +
          2.0
            * oneMinusProgress
            * progress
            * controlPosition
          +
          progress
            * progress
            * endPosition

        let position =
          SIMD3<Float>(
            position2D.x,
            position2D.y,
            0
          )

          camera.transform.translation = position
          camera.transform.rotation =
            simd_slerp(startRotation, endRotation, progress)

        // -------------------------------------------------
        // Lumières synchronisées
        // -------------------------------------------------

        let smoothProgress =
          linearProgress
            * linearProgress
            * (
              3.0
                - 2.0 * linearProgress
            )

        let travelingFactor =
          1.0 - smoothProgress

        for lightData in travelingLights {

          let entity =
            lightData.entity

          let initialIntensity =
            lightData.intensity

          if var light =
            entity.components[
              SpotLightComponent.self
            ]
          {
            light.intensity =
              initialIntensity
              * travelingFactor

            entity.components.set(
              light
            )
          }

          if var light =
            entity.components[
              DirectionalLightComponent.self
            ]
          {
            light.intensity =
              initialIntensity
              * travelingFactor

            entity.components.set(
              light
            )
          }
        }

        updateTopDownLighting(
          cameraX:
            position.x
        )

        if linearProgress >= 1.0 {
          break
        }

        try? await Task.sleep(
          nanoseconds:
            8_000_000
        )

        guard !Task.isCancelled else {
          return
        }
      }

      // -------------------------------------------------
      // 5. ÉTAT FINAL EXACT
      // -------------------------------------------------

      let finalX =
        topDownRows[targetRowIndex].centerX

      var finalTransform =
        camera.transform

      finalTransform.translation =
        SIMD3<Float>(
          finalX,
          height,
          0
        )

        finalTransform.rotation = endRotation

      camera.transform =
        finalTransform

      for lightData in travelingLights {

        let entity =
          lightData.entity

        if var light =
          entity.components[
            SpotLightComponent.self
          ]
        {
          light.intensity = 0
          entity.components.set(
            light
          )
        }

        if var light =
          entity.components[
            DirectionalLightComponent.self
          ]
        {
          light.intensity = 0
          entity.components.set(
            light
          )
        }
      }

      currentLightRig?.isEnabled =
        false

      updateTopDownLighting(
        cameraX:
          finalX
      )

      isTopDownActive = true
      currentRowIndex =
        targetRowIndex

      updateTopDownLighting(
        cameraX:
          finalX
      )

      if let targetPosition {
        appLog(
          "🏁 TopDown sur P\(targetPosition), "
            + "rangée \(targetRowIndex)"
        )
      }

      return
    }

    // =================================================
    // TRANSITION AUTOMATIQUE NORMALE
    // =================================================
    //
    // Le comportement original est conservé intégralement :
    // le travelling garde son easeInOut et la rotation aussi.

    isTraveling = false

    camera.stopAllAnimations()
    lightRig?.stopAllAnimations()

    let targetX =
      topDownRows[targetRowIndex].centerX

    var rotationTarget = camera.transform

    rotationTarget.translation =
      SIMD3<Float>(
        targetX,
        height,
        0
      )

    rotationTarget.rotation =
      simd_quatf(
        angle: -.pi / 2,
        axis: SIMD3<Float>(1, 0, 0)
      )
      * simd_quatf(
        angle: -.pi / 2,
        axis: SIMD3<Float>(0, 0, 1)
      )

    let duration =
      TopDownSettings.transitionDuration

    camera.move(
      to: rotationTarget,
      relativeTo: root,
      duration: duration,
      timingFunction: .easeInOut
    )

    lightingTask?.cancel()

    let currentLightRig = lightRig

    var travelingLights:
      [(entity: Entity, intensity: Float)] = []

    currentLightRig?.forEachInHierarchy { entity in

      if let light =
        entity.components[SpotLightComponent.self]
      {
        travelingLights.append(
          (
            entity: entity,
            intensity: light.intensity
          )
        )
      }

      if let light =
        entity.components[DirectionalLightComponent.self]
      {
        travelingLights.append(
          (
            entity: entity,
            intensity: light.intensity
          )
        )
      }
    }

    lightingTask =
      Task { @MainActor in

        let startTime = ContinuousClock.now

        while !Task.isCancelled {

          let elapsed =
            startTime.duration(to: .now)

          let components = elapsed.components

          let elapsedSeconds =
            Double(components.seconds)
            + Double(components.attoseconds)
              / 1_000_000_000_000_000_000.0

          let progress =
            Float(
              min(
                1.0,
                max(
                  0.0,
                  elapsedSeconds / duration
                )
              )
            )

          let smoothProgress =
            progress
            * progress
            * (3.0 - 2.0 * progress)

          let travelingFactor =
            1.0 - smoothProgress

          for lightData in travelingLights {

            let entity = lightData.entity
            let initialIntensity = lightData.intensity

            if var light =
              entity.components[SpotLightComponent.self]
            {
              light.intensity =
                initialIntensity * travelingFactor
              entity.components.set(light)
            }

            if var light =
              entity.components[DirectionalLightComponent.self]
            {
              light.intensity =
                initialIntensity * travelingFactor
              entity.components.set(light)
            }
          }

          updateTopDownLighting(
            cameraX: camera.transform.translation.x
          )

          if progress >= 1.0 {
            break
          }

          try? await Task.sleep(
            nanoseconds: 16_000_000
          )
        }

        guard !Task.isCancelled else {
          return
        }

        for lightData in travelingLights {

          let entity = lightData.entity

          if var light =
            entity.components[SpotLightComponent.self]
          {
            light.intensity = 0
            entity.components.set(light)
          }

          if var light =
            entity.components[DirectionalLightComponent.self]
          {
            light.intensity = 0
            entity.components.set(light)
          }
        }

        updateTopDownLighting(
          cameraX: targetX
        )

        currentLightRig?.isEnabled = false
      }

    try? await Task.sleep(
      nanoseconds:
        UInt64(
          duration * 1_000_000_000
        )
    )

    guard !Task.isCancelled else {
      return
    }

    camera.transform = rotationTarget

    isTopDownActive = true
    currentRowIndex = targetRowIndex

    updateTopDownLighting(
      cameraX: targetX
    )

    appLog("🏁 TopDown automatique sur P1")
  }

  // MARK: - Travel timing helpers

  // Même courbe que notre travelling normal :
  // 0 -> 0, 1 -> 1, avec pente nulle aux deux extrémités.
  func easeInOutProgress(
    _ rawProgress: Float
  ) -> Float {

    let t =
      max(
        0.0,
        min(
          1.0,
          rawProgress
        )
      )

    return
      t
      * t
      * (
        3.0
        - 2.0 * t
      )
  }

  // Vitesse instantanée correspondant à la dérivée de
  // smoothstep / easeInOut : p(t) = 3t² - 2t³
  // => p'(t) = 6t(1-t)
  func instantaneousEaseInOutSpeed(
    progress: Float,
    distance: Float,
    duration: TimeInterval
  ) -> Float {

    guard duration > 0.0 else {
      return 0.0
    }

    let t =
      max(
        0.0,
        min(
          1.0,
          progress
        )
      )

    let normalizedSpeed =
      6.0
      * t
      * (1.0 - t)

    return
      (distance / Float(duration))
      * normalizedSpeed
  }

  // MARK: - Tap rotation timing

  func tapRotationProgress(
    _ linearProgress: Float
  ) -> Float {

    let t =
      max(
        0,
        min(
          1,
          linearProgress
        )
      )

    // Pente initiale = 1 : la vitesse au début de l'arc
    // est exactement celle du traveling.
    // Pente finale = 0 : la caméra s'arrête doucement.
    return
      t
      + t * t
      - t * t * t
  }
    
    // MARK: - Driver card
}
