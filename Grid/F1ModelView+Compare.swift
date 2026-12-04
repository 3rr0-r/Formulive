//
//  F1ModelView+Compare.swift
//  Mode comparaison, glissement des rangées et éclairage de la vue de dessus.
//

import ModelIO
import RealityKit
import SwiftUI
import simd

extension F1ModelView {
    // Déplace voitures + spots vers de nouvelles positions (x, z).
    @MainActor
    func glideSlots(
      _ targets: [Int: SIMD2<Float>],
      duration: TimeInterval
    ) {
      let spots = spotsByPosition

      for (position, xz) in targets {

        if let car = carsByPosition[position] {
          var t = car.transform
          t.translation.x = xz.x
          t.translation.z = xz.y
          car.move(
            to: t,
            relativeTo: car.parent,
            duration: duration,
            timingFunction: .easeInOut
          )
        }

        if let spot = spots[position] {
          var t = spot.transform
          t.translation.x = xz.x
          t.translation.z = xz.y
          spot.move(
            to: t,
            relativeTo: spot.parent,
            duration: duration,
            timingFunction: .easeInOut
          )
        }
      }
    }

    @MainActor
    func glideCamera(to x: Float, duration: TimeInterval) {
      guard let cameraEntity, let raceRoot else { return }

      var target = cameraEntity.transform
      target.translation.x = x

      cameraEntity.move(
        to: target,
        relativeTo: raceRoot,
        duration: duration,
        timingFunction: .easeOut
      )

      lightingTask?.cancel()
      lightingTask = Task { @MainActor in
        let start = ContinuousClock.now
        while !Task.isCancelled {
          updateTopDownLighting(cameraX: cameraEntity.position.x)
          if elapsedSeconds(since: start) >= duration { break }
          try? await Task.sleep(nanoseconds: 16_000_000)
        }
        guard !Task.isCancelled else { return }
        updateTopDownLighting(cameraX: x)
      }
    }

    @MainActor
    func enterCompareMode() async {

      guard isTopDownActive,
        !isCompareMode,
        !isCompareTransitioning,
        currentRowIndex == 0,
        let cameraEntity,
        let raceRoot,
        let poleCar = carsByPosition[1]
      else {
        return
      }

      let poleX = poleCar.position.x

      let layout = computeCompareLayout(
        grid: currentGrid,
        circuitLengthKm: currentCircuitLengthKm(),
        carLength: carLength,
        carWidth: carWidth,
        poleX: poleX
      )

      guard !layout.isEmpty else {
        appLog("⚠️ Aucun temps disponible pour cette session")
        return
      }

      isCompareTransitioning = true
      lightingTask?.cancel()
      cameraEntity.stopAllAnimations()

      // Positions d'origine, pour pouvoir revenir à la grille.
      carBasePositions = carsByPosition.mapValues { $0.position }

      // Une rangée = une voiture (avec son spot). Les spots restent
      // pilotés par la distance caméra → allumage progressif.
      let spots = spotsByPosition
      let rows: [TopDownRow] = layout.compactMap { slot in
        guard let spot = spots[slot.position] else { return nil }
        return TopDownRow(
          centerX: slot.x,
          spotlights: [spot],
          positions: [slot.position]
        )
      }

      // Les places vides ne sont plus dans les rangées : on coupe leur spot.
      let occupied = Set(layout.map(\.position))
      for (position, spot) in spots where !occupied.contains(position) {
        spot.isEnabled = false
      }

      topDownRows = rows
      currentRowIndex = 0
      isCompareMode = true

      let duration = CompareSettings.transitionDuration

      glideSlots(
        Dictionary(
          lastWins: layout.map {
            ($0.position, SIMD2<Float>($0.x, $0.z))
          }
        ),
        duration: duration
      )

      // La caméra se recentre sur la pole (qui passe au couloir central).
      var cameraTarget = cameraEntity.transform
      cameraTarget.translation.x = poleX
      cameraEntity.move(
        to: cameraTarget,
        relativeTo: raceRoot,
        duration: duration,
        timingFunction: .easeInOut
      )

      finishLine?.isEnabled = true

      let start = ContinuousClock.now
      while !Task.isCancelled {
        let progress = Float(min(1.0, elapsedSeconds(since: start) / duration))
        finishLine?.components.set(OpacityComponent(opacity: progress))
        updateTopDownLighting(cameraX: cameraEntity.position.x)
        if progress >= 1.0 { break }
        try? await Task.sleep(nanoseconds: 16_000_000)
      }

      updateTopDownLighting(cameraX: poleX)
      isCompareTransitioning = false
    }

    @MainActor
    func exitCompareMode() async {

      guard isCompareMode,
        !isCompareTransitioning,
        let cameraEntity,
        let raceRoot
      else {
        return
      }

      isCompareTransitioning = true
      lightingTask?.cancel()
      cameraEntity.stopAllAnimations()

      let duration = CompareSettings.transitionDuration

      glideSlots(
        carBasePositions.mapValues { SIMD2<Float>($0.x, $0.z) },
        duration: duration
      )

      let targetX = normalRows.first?.centerX ?? cameraEntity.position.x
      var cameraTarget = cameraEntity.transform
      cameraTarget.translation.x = targetX
      cameraEntity.move(
        to: cameraTarget,
        relativeTo: raceRoot,
        duration: duration,
        timingFunction: .easeInOut
      )

      let start = ContinuousClock.now
      while !Task.isCancelled {
        let progress = Float(min(1.0, elapsedSeconds(since: start) / duration))
        finishLine?.components.set(OpacityComponent(opacity: 1.0 - progress))
        updateTopDownLighting(cameraX: cameraEntity.position.x)
        if progress >= 1.0 { break }
        try? await Task.sleep(nanoseconds: 16_000_000)
      }

      finishLine?.isEnabled = false
      topDownRows = normalRows
      isCompareMode = false
      currentRowIndex = 0
      updateTopDownLighting(cameraX: targetX)
      isCompareTransitioning = false
    }

    // Retour immédiat à la grille (utilisé quand on change de course,
    // pendant que les voitures sont invisibles).
    @MainActor
    func resetCompareLayoutInstantly() {
      let spots = spotsByPosition

      for (position, base) in carBasePositions {
        if let car = carsByPosition[position] {
          car.stopAllAnimations()
          car.position = base
        }
        if let spot = spots[position] {
          spot.stopAllAnimations()
          spot.position.x = base.x
          spot.position.z = base.z
        }
      }

      finishLine?.isEnabled = false
      finishLine?.components.set(OpacityComponent(opacity: 0))

      cameraEntity?.stopAllAnimations()
      let x = normalRows.first?.centerX ?? 0
      cameraEntity?.position.x = x

      topDownRows = normalRows
      isCompareMode = false
      currentRowIndex = 0
      updateTopDownLighting(cameraX: x)
    }
  // MARK: - Snap vers une rangée
  @MainActor
  func snapToRow(
    _ index: Int
  ) {
    guard let cameraEntity,
      let raceRoot,
      topDownRows.indices.contains(
        index
      )
    else {
      return
    }
    currentRowIndex =
      index
    var target =
      cameraEntity.transform
    target.translation.x =
      topDownRows[index].centerX
    cameraEntity.move(
      to: target,
      relativeTo: raceRoot,
      duration:
        TopDownSettings.snapDuration,
      timingFunction:
        .easeOut
    )
    lightingTask?.cancel()
    lightingTask =
      Task { @MainActor in
        let startTime =
          ContinuousClock.now
        while !Task.isCancelled {
          updateTopDownLighting(
            cameraX:
              cameraEntity.position.x
          )
          let elapsed =
            startTime.duration(
              to: .now
            )
          if elapsed
            >= .milliseconds(
              Int(
                TopDownSettings
                  .snapDuration
                  * 1000
              )
            )
          {
            break
          }
          try? await Task.sleep(
            nanoseconds:
              16_000_000
          )
        }
        guard !Task.isCancelled
        else {
          return
        }
        updateTopDownLighting(
          cameraX:
            topDownRows[index]
            .centerX
        )
      }
  }
  // MARK: - TopDown Lighting
    @MainActor
    func updateTopDownLighting(
      cameraX: Float
    ) {
      let fadeStart =
        TopDownSettings.spotlightFullDistance * rowSpacing
      let fadeEnd =
        fadeStart + TopDownSettings.spotlightFadeDistance * rowSpacing

      let maximumIntensity =
        spotLumens(
          illuminance: TopDownSettings.spotIlluminance,
          coneAngle: 24.0 * .pi / 180.0,
          distance: 3.0 * rowSpacing
        )

      for row in topDownRows {
        for spot in row.spotlights {

          let distance =
            isCompareMode
            ? abs(cameraX - spot.position.x)
            : abs(cameraX - row.centerX)

          let normalized =
            1.0 - (distance - fadeStart) / max(fadeEnd - fadeStart, 0.001)
          let clamped = max(0, min(1, normalized))
          let smoothFactor = clamped * clamped * (3.0 - 2.0 * clamped)

          guard var light = spot.components[SpotLightComponent.self] else {
            continue
          }
          light.intensity = maximumIntensity * smoothFactor
          spot.components.set(light)
          spot.isEnabled = smoothFactor > 0.001
        }
      }
    }
  // MARK: - Activate Row
  @MainActor
  func activateRow(
    _ index: Int
  ) {
    guard
      topDownRows.indices.contains(
        index
      )
    else {
      return
    }
    lightingTask?.cancel()
    currentRowIndex =
      index
    updateTopDownLighting(
      cameraX:
        topDownRows[index]
        .centerX
    )
  }
    
    // MARK: - Retry
}
