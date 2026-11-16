import ModelIO
import RealityKit
//
// gridView.swift
// Formulive
//
// Created by Axel Chausse on 24/09/2026.
//
// RealityKit version (requires iOS 18+ for RealityView).
//
import SwiftUI
import simd

// MARK: - F1 Model View
struct F1ModelView: View {
    var isActive: Bool = true
    var embedded: CircuitLegacyGridBridge? = nil
    @Environment(\.scenePhase) private var gridScenePhase
    @State private var pausedGridCamera = false
    @State private var pausedGridLights = false
    @State private var gridAssetsReady = false
    @State private var loadedGridSessionKey: Int?
    @State private var loadedGridYear: Int?
    private var gridIsRendering: Bool { isActive && gridScenePhase == .active }

    @Environment(F1Selection.self)
    private var f1Selection
  @State private var cameraEntity: Entity? = nil
  @State private var raceRoot: Entity? = nil
  @State private var topDownRows: [TopDownRow] = []
  @State private var currentRowIndex: Int = 0
  @State private var isTopDownActive = false
  @State private var lightingTask: Task<Void, Never>? = nil
  @State private var lightRig: Entity? = nil
  @State private var sceneRoot = Entity()
  @State private var cachedModel: Entity? = nil
  @State private var cachedEnvironment: EnvironmentResource? = nil
  @State private var circuits: [Circuit] = []
  @State private var gridCarXPositions: [Int: Float] = [:]
  // MARK: Travel / tap
  @State private var isTraveling = false
  @State private var gridCarPositions: [GridCarPosition] = []
  @State private var topDownHeight: Float = 0
  @State private var isSceneBuilt = false
  @State private var carsByPosition: [Int: Entity] = [:]

  @State private var cameraTravelSpeed: Float = 0
  @State private var cameraStartX: Float = 0
  @State private var cameraEndX: Float = 0
  @State private var cameraTravelController: AnimationPlaybackController? = nil
  @State private var lightRigTravelController: AnimationPlaybackController? = nil
    
    // MARK: Compare
    @State private var isCompareMode = false
    @State private var isCompareTransitioning = false
    @State private var normalRows: [TopDownRow] = []
    @State private var carBasePositions: [Int: SIMD3<Float>] = [:]
    @State private var currentGrid: [StartingGrid] = []
    @State private var circuitInfos: [CircuitInfo] = []
    @State private var carLength: Float = 1
    @State private var carWidth: Float = 0.4
    @State private var finishLine: Entity? = nil
    @State private var dragStartX: Float? = nil
    
    // MARK: Driver card

    @State private var selectedCard: DriverCard? = nil
    @State private var currentDrivers: [Driver] = []

    // Animation du contenu de la carte
    @State private var driverCardContentOpacity: Double = 1.0

    // Permet d'annuler un dismiss déclenché par le tap général
    @State private var cardDismissTask: Task<Void, Never>? = nil
    
  var body: some View {
    ZStack(alignment: .topLeading) {
      Group {
      if gridIsRendering && embedded == nil {
      RealityView { content in
        content.camera = .virtual
        content.renderingEffects.depthOfField = .enabled
        content.add(makeBackgroundDome())
        content.add(sceneRoot)
      }
      } else {
          if embedded == nil { Color.black } else { Color.clear }
      }
      }
      .ignoresSafeArea()
      // -------------------------------------------------
      // Navigation TopDown par glissement
      // -------------------------------------------------
      .gesture(
        DragGesture()
          .onChanged { value in
            handleGridDrag(translation: value.translation.height)
          }
          .onEnded { value in
            finishGridDrag(translation: value.translation.height, predictedTranslation: value.predictedEndTranslation.height)
          }
      )
      // -------------------------------------------------
      // TAP pendant le travelling
      // -------------------------------------------------

      .simultaneousGesture(
        TapGesture()
          .onEnded {
            handleTravelTap()
          }
      )
        
        // -------------------------------------------------
        // TAP sur une voiture (grille ou comparaison)
        // -------------------------------------------------
        .simultaneousGesture(
          SpatialTapGesture()
            .targetedToAnyEntity()
            .onEnded { value in
              handleCarTap(value.entity)
            }
        )
        
        .simultaneousGesture(
            TapGesture()
                .onEnded {

                    guard selectedCard != nil else {
                        return
                    }

                    cardDismissTask?.cancel()

                    cardDismissTask = Task { @MainActor in

                        // Laisse le temps au SpatialTapGesture
                        // de traiter un éventuel tap sur une voiture.
                        try? await Task.sleep(
                            nanoseconds: 50_000_000
                        )

                        guard !Task.isCancelled else {
                            return
                        }

                        selectedCard = nil
                        driverCardContentOpacity = 1.0
                        cardDismissTask = nil
                    }
                }
        )

      .allowsHitTesting(embedded == nil)
      if embedded == nil {
      HStack(
        //alignment: .leading,
        spacing: 8
      ) {
        yearPicker
        if !raceEntries.isEmpty {
          racePicker
        }
      }
      .padding(.top, 50)
      .padding(.leading)
      }
    }
    .onChange(of: isTopDownActive) { _, value in embedded?.topDown = value }
    .task(id: "embedded|\(embedded?.dataRevision.uuidString ?? "")|\(gridIsRendering)") {
        guard let embedded, gridIsRendering else { return }
        if !gridAssetsReady {
            await loadStaticAssets()
            guard !Task.isCancelled else { return }
            gridAssetsReady = cachedModel != nil
        }
        bindEmbeddedControls(embedded)
        await loadRace(sessionKey: embedded.sessionKey, suppliedGrid: embedded.grid, suppliedDrivers: embedded.drivers)
    }
    .onChange(of: gridIsRendering, initial: true) { _, active in
        setGridRendering(active)
    }
    .task(id: gridIsRendering) {
      guard gridIsRendering, embedded == nil else { return }
      if !gridAssetsReady {
          await loadStaticAssets()
          guard !Task.isCancelled, gridIsRendering else { return }
          gridAssetsReady = cachedModel != nil
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .appResourcesUpdated)) { _ in
      circuitInfos = CircuitLookup.load()
    }
    .onReceive(NotificationCenter.default.publisher(for: .appDownloadsRemoved)) { _ in
      circuitInfos = CircuitLookup.load()
    }
    // Recharge la liste des circuits
    // à chaque changement d'année
    .task(id: "grid-list|\(f1Selection.selectedYear)|\(gridIsRendering)") {
      guard gridIsRendering, embedded == nil else { return }
      let year=f1Selection.selectedYear
      guard loadedGridYear != year || circuits.isEmpty else { return }
      await loadCircuitList(year: year)
      guard !Task.isCancelled, gridIsRendering else { return }
      if !circuits.isEmpty { loadedGridYear=year }
    }
    // Recharge la scène 3D
    // à chaque changement de course
    .task(id: "grid-race|\(f1Selection.selectedSessionKey ?? -1)|\(gridIsRendering)|\(gridAssetsReady)") {
        guard gridIsRendering, gridAssetsReady, embedded == nil,
              let sessionKey = f1Selection.selectedSessionKey else {
            return
        }

        await loadRace(
            sessionKey: sessionKey
        )
    }
    .overlay(alignment: .bottom) {

        VStack(spacing: 12) {

            // -------------------------------------------------
            // Bouton "Comparer les temps"
            // -------------------------------------------------

            if showCompareButton {

                Button {
                    Task {
                        if isCompareMode {
                            await exitCompareMode()
                        } else {
                            await enterCompareMode()
                        }
                    }
                } label: {

                    Label(
                        isCompareMode
                            ? "Revenir à la grille"
                            : "Comparer les temps",
                        systemImage:
                            isCompareMode
                                ? "square.grid.2x2"
                                : "timer"
                    )
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(
                        .ultraThinMaterial,
                        in: Capsule()
                    )
                }
                .foregroundStyle(.white)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // -------------------------------------------------
            // Carte pilote
            // -------------------------------------------------

            if let card = selectedCard {

                DriverStatsCard(
                    card: card,
                    contentOpacity: driverCardContentOpacity
                )
                .padding(.horizontal, 16)
                .transition(
                    .move(edge: .bottom)
                        .combined(with: .opacity)
                )
            }
        }

        // -------------------------------------------------
        // Position normale du bouton quand il n'y a PAS
        // de carte.
        //
        // 40 = position actuelle du bouton.
        // -------------------------------------------------

        .padding(.bottom, selectedCard == nil ? 40 : 16)
    }
    .animation(
        .easeInOut(duration: 0.30),
        value: selectedCard != nil
    )
    .animation(
        .easeInOut(duration: 0.25),
        value: showCompareButton
    )
    .animation(
        .easeInOut(duration: 0.20),
        value: selectedCard?.position
    )
  }

    private func handleGridDrag(translation: CGFloat) {
            guard isTopDownActive,
              !isCompareTransitioning,
              let cameraEntity
            else {
              return
            }
              // Dès que l'utilisateur commence à défiler,
              // la carte disparaît.
              if selectedCard != nil {
                  selectedCard = nil
                  driverCardContentOpacity = 1.0
              }
              

            // --- Mode comparaison : défilement continu ---
            if isCompareMode {
              let startX = dragStartX ?? cameraEntity.position.x
              dragStartX = startX

              cameraEntity.stopAllAnimations()
              lightingTask?.cancel()

              let x = clampCompareX(
                startX + Float(translation) * compareUnitsPerPoint
              )
              cameraEntity.position.x = x
              updateTopDownLighting(cameraX: x)
              return
            }

            // --- Mode grille : comportement d'origine ---
            guard topDownRows.indices.contains(currentRowIndex) else {
              return
            }
            cameraEntity.stopAllAnimations()
            let baseX = topDownRows[currentRowIndex].centerX
            let rowDelta = Float(
              translation / TopDownSettings.pointsPerRow
            )
            cameraEntity.position.x = baseX + rowDelta * rowSpacing
            updateTopDownLighting(cameraX: cameraEntity.position.x)
          
    }

    private func finishGridDrag(translation: CGFloat, predictedTranslation: CGFloat) {
            guard isTopDownActive,
              !isCompareTransitioning
            else {
              return
            }

            // --- Mode comparaison : inertie douce, pas de snap ---
            if isCompareMode {
              guard let cameraEntity else { return }
              let startX = dragStartX ?? cameraEntity.position.x
              dragStartX = nil

              let target = clampCompareX(
                startX
                  + Float(predictedTranslation)
                  * compareUnitsPerPoint
              )
              glideCamera(to: target, duration: CompareSettings.glideDuration)
              return
            }

            let rowDelta = Int(
              (translation / TopDownSettings.pointsPerRow)
                .rounded()
            )
            let newIndex = max(
              0,
              min(topDownRows.count - 1, currentRowIndex + rowDelta)
            )
            snapToRow(newIndex)
          
    }

    private func handleTravelTap() {

            guard isTraveling,
              !isTopDownActive,
              let cameraEntity,
              let raceRoot,
              let travelController = cameraTravelController
            else {
              return
            }

            // -------------------------------------------------
            // HANDOFF PROPRE DU TRAVELLING
            // -------------------------------------------------
            //
            // On met en pause l'animation existante avant de toucher
            // au transform. Cela évite le flash vers startX provoqué
            // par une seconde animation qui venait se superposer à la
            // première.
            //
            // Le transform actuel est conservé tel qu'il est affiché.
            // -------------------------------------------------

            travelController.pause()

            let currentTransform = cameraEntity.transform
            let cameraX = currentTransform.translation.x

            // -------------------------------------------------
            // Vitesse instantanée du travelling au moment du tap
            // -------------------------------------------------
            //
            // Le travelling normal utilise easeInOut. Pour la transition
            // déclenchée par un tap, on abandonne uniquement son easing :
            // on conserve la vitesse atteinte à l'instant du tap, puis on
            // continue en ligne droite jusqu'au prochain checkpoint.
            // -------------------------------------------------

            let rawProgress =
              Float(
                max(
                  0.0,
                  min(
                    1.0,
                    travelController.time
                      / travelController.duration
                  )
                )
              )

            let currentTravelSpeed =
              instantaneousEaseInOutSpeed(
                progress: rawProgress,
                distance: abs(cameraEndX - cameraStartX),
                duration: travelController.duration
              )

            // -------------------------------------------------
            // On cherche la voiture la plus proche
            // -------------------------------------------------

            guard let nearestCar =
              gridCarPositions.min(
                by: {
                  abs($0.x - cameraX)
                    < abs($1.x - cameraX)
                }
              )
            else {
              return
            }

            print(
              "👆 Tap → P\(nearestCar.position) "
                + "X=\(cameraX) "
                + "v=\(currentTravelSpeed)"
            )

            // -------------------------------------------------
            // On fige explicitement l'état actuel
            // -------------------------------------------------
            //
            // Le transform calculé par RealityKit devient maintenant
            // le nouveau point de départ. Puis seulement l'ancien
            // contrôleur est arrêté. Il n'a ainsi aucune possibilité
            // de remettre la caméra à son état initial.
            // -------------------------------------------------

            travelController.stop()
            cameraEntity.transform = currentTransform
            cameraTravelController = nil

            if let lightRig,
              let lightController = lightRigTravelController
            {
              lightController.pause()

              var lightTransform = lightRig.transform
              lightTransform.translation.x =
                cameraStartX
                + (cameraEndX - cameraStartX)
                * easeInOutProgress(rawProgress)

              lightController.stop()
              lightRig.transform = lightTransform
            }

            lightRigTravelController = nil
            isTraveling = false

            Task { @MainActor in

              await transitionToTopDown(
                camera: cameraEntity,
                root: raceRoot,
                height: topDownHeight,
                targetPosition: nearestCar.position,
                currentTravelX: cameraX,
                currentTravelSpeed: currentTravelSpeed
              )
            }
          
    }

    private func bindEmbeddedControls(_ bridge: CircuitLegacyGridBridge) {
        bridge.dragChanged = { handleGridDrag(translation: $0) }
        bridge.dragEnded = { finishGridDrag(translation: $0,predictedTranslation: $1) }
        bridge.backgroundTapped = {
            if isTraveling { handleTravelTap() }
            else { selectedCard = nil; driverCardContentOpacity = 1 }
        }
        bridge.carTapped = { position in
            if isTraveling { handleTravelTap() }
            else if let car = carsByPosition[position] { handleCarTap(car) }
        }
    }

    // Espacement de référence de la grille : toujours calculé à partir des
    // rangées "normales", même en mode comparaison.
    private var rowSpacing: Float {
      guard normalRows.count > 1 else {
        return 1
      }
      return abs(normalRows[1].centerX - normalRows[0].centerX)
    }

    // Le bouton n'apparaît qu'en mode défilement (jamais pendant les
    // animations), sur la première rangée, ou en mode comparaison.
    private var showCompareButton: Bool {
      isTopDownActive
        && !isTraveling
        && !isCompareTransitioning
        && (isCompareMode || currentRowIndex == 0)
    }

    // Même sensibilité de défilement que la grille.
    private var compareUnitsPerPoint: Float {
      rowSpacing / Float(TopDownSettings.pointsPerRow)
    }

    private func clampCompareX(_ x: Float) -> Float {
      let xs = topDownRows.map(\.centerX)
      guard let lo = xs.min(), let hi = xs.max() else { return x }
      return min(max(x, lo), hi)
    }

    // Spot de chaque place, retrouvé depuis les rangées d'origine.
    private var spotsByPosition: [Int: Entity] {
      var result: [Int: Entity] = [:]
      for row in normalRows {
        for (index, position) in row.positions.enumerated() {
          result[position] = row.spotlights[index]
        }
      }
      return result
    }

    private func currentCircuitLengthKm() -> Double {
      if let embedded { return embedded.trackLengthKm }
      guard let key = f1Selection.selectedSessionKey,
        let circuit = circuits.first(where: {
          $0.sessions.contains { $0.sessionKey == key }
        }),
        let length = CircuitLookup.lengthKm(
          circuitName: circuit.name,
          countryCode: circuit.countryCode,
          in: circuitInfos
        )
      else {
        print("⚠️ Longueur du circuit inconnue, valeur par défaut")
        return CompareSettings.fallbackCircuitLengthKm
      }
      return length
    }
    
    @MainActor
    private func updateCars(
      grid: [StartingGrid],
      drivers: [Driver]
    ) async {

      let driversByNumber = Dictionary(
        uniqueKeysWithValues: drivers.map { ($0.driverNumber, $0) }
      )

      let gridByPosition = Dictionary(
        uniqueKeysWithValues: grid.map { ($0.position, $0) }
      )
        selectedCard = nil
      // 1. Fondu vers l'invisible
      await fadeCars(to: 0.0)
      guard !Task.isCancelled else { return }
        // Changement de course pendant la comparaison : retour à la grille
        // pendant que les voitures sont invisibles.
        if isCompareMode {
          resetCompareLayoutInstantly()
        }

      // 2. Recolore pendant l'invisibilité
      var newGridCarPositions: [GridCarPosition] = []

        for (position, car) in carsByPosition {

          let entry = gridByPosition[position]
          let driver = entry.flatMap { driversByNumber[$0.driverNumber] }

          // Les places vides ne captent plus les taps.
          if driver != nil {
            car.components.set(InputTargetComponent())
          } else {
            car.components.remove(InputTargetComponent.self)
          }

          if let driver {
            updateCarColor(car: car, color: UIColor(hex: driver.teamColour))
            newGridCarPositions.append(
              GridCarPosition(position: position, x: car.position.x)
            )
          }
        }

      gridCarPositions = newGridCarPositions

      // 3. Fondu vers le visible, seulement pour les places occupées
      await fadeCars(to: 1.0, onlyPositions: Set(gridByPosition.keys))
    }
    
    @MainActor
    private func fadeCars(
      to targetOpacity: Float,
      onlyPositions: Set<Int>? = nil
    ) async {

      let entries: [(car: Entity, start: Float)] =
        carsByPosition.compactMap { position, car in

          if let onlyPositions, !onlyPositions.contains(position) {
            return nil
          }

          let current = car.components[OpacityComponent.self]?.opacity ?? 1.0
          return (car, current)
        }

      guard !entries.isEmpty else { return }

      let startTime = ContinuousClock.now
      let duration = GridLayoutSettings.carFadeDuration

      while !Task.isCancelled {

        let elapsed = startTime.duration(to: .now)
        let components = elapsed.components

        let elapsedSeconds =
          Double(components.seconds)
          + Double(components.attoseconds) / 1_000_000_000_000_000_000.0

        let progress = Float(min(1.0, max(0.0, elapsedSeconds / duration)))
        let smoothProgress = progress * progress * (3.0 - 2.0 * progress)

        for entry in entries {
          let opacity = entry.start + (targetOpacity - entry.start) * smoothProgress
          entry.car.components.set(OpacityComponent(opacity: opacity))
        }

        if progress >= 1.0 { break }

        try? await Task.sleep(nanoseconds: 16_000_000)
      }

      guard !Task.isCancelled else { return }

      for entry in entries {
        entry.car.components.set(OpacityComponent(opacity: targetOpacity))
      }
    }
    
  // MARK: - Transition vers TopDown

  @MainActor
  private func transitionToTopDown(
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

      print(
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
        print(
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

    print("🏁 TopDown automatique sur P1")
  }

  // MARK: - Travel timing helpers

  // Même courbe que notre travelling normal :
  // 0 -> 0, 1 -> 1, avec pente nulle aux deux extrémités.
  private func easeInOutProgress(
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
  private func instantaneousEaseInOutSpeed(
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

  private func tapRotationProgress(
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

    // Remonte la hiérarchie jusqu'à la voiture (le hit peut tomber sur un enfant).
    private func carPosition(of entity: Entity) -> Int? {
      var node: Entity? = entity
      while let current = node {
        if let hit = carsByPosition.first(where: { $0.value === current }) {
          return hit.key
        }
        node = current.parent
      }
      return nil
    }

    private func formatLapTime(_ seconds: Double) -> String {
      let minutes = Int(seconds) / 60
      let rest = seconds - Double(minutes * 60)
      return String(format: "%d:%06.3f", minutes, rest)
    }

    @MainActor
    private func handleCarTap(_ tapped: Entity) {

        // Uniquement en mode défilement
        // (jamais pendant les animations).
        guard isTopDownActive,
            !isTraveling,
            !isCompareTransitioning,
            let position = carPosition(of: tapped),
            let entry = currentGrid.first(where: { $0.position == position })
        else {
            return
        }

        // -------------------------------------------------
        // Ce tap correspond à une voiture :
        // on annule donc un éventuel dismiss général.
        // -------------------------------------------------

        cardDismissTask?.cancel()
        cardDismissTask = nil

        // -------------------------------------------------
        // Construction des informations du pilote
        // -------------------------------------------------

        let driver = currentDrivers.first {
            $0.driverNumber == entry.driverNumber
        }

        let poleTime = currentGrid
            .compactMap { $0.lapDuration }
            .filter { $0 > 0 }
            .min()

        var lapText = "—"
        var gapText = "—"

        if let time = entry.lapDuration, time > 0 {

            lapText = formatLapTime(time)

            if let poleTime {

                let delta = time - poleTime

                gapText =
                    delta < 0.0005
                    ? "Pole"
                    : String(format: "+%.3f s", delta)
            }
        }

        let newCard = DriverCard(
            position: position,
            driverNumber: entry.driverNumber,
            name: driver?.fullName ?? "Pilote #\(entry.driverNumber)",
            team: driver?.teamName ?? "",
            teamColor: driver.map {
                UIColor(hex: $0.teamColour)
            } ?? .white,
            lapTime: lapText,
            gap: gapText
        )

        // -------------------------------------------------
        // Détermine la rangée de la voiture sélectionnée
        // -------------------------------------------------

        guard let targetRowIndex = topDownRows.firstIndex(
            where: {
                $0.positions.contains(position)
            }
        ) else {
            return
        }

        // -------------------------------------------------
        // Si la voiture est sur une autre rangée :
        // on déplace automatiquement la caméra.
        // -------------------------------------------------

        if targetRowIndex != currentRowIndex {

            // La carte apparaît immédiatement.
            showDriverCard(newCard)

            // Puis la caméra se déplace vers la rangée.
            snapToRow(targetRowIndex)

            return
        }

        // -------------------------------------------------
        // Même rangée :
        // transition du contenu de la carte.
        // -------------------------------------------------

        if selectedCard != nil {

            transitionDriverCard(to: newCard)

        } else {

            // Première ouverture
            selectedCard = newCard
            driverCardContentOpacity = 1.0
        }
    }
    @MainActor
    private func showDriverCard(_ newCard: DriverCard) {
        cardDismissTask?.cancel()
        cardDismissTask = nil

        selectedCard = newCard
        driverCardContentOpacity = 1.0
    }
    @MainActor
    private func transitionDriverCard(to newCard: DriverCard) {

        cardDismissTask?.cancel()
        cardDismissTask = nil

        // -------------------------------------------------
        // 1. Ancien contenu -> noir
        // -------------------------------------------------

        withAnimation(.easeOut(duration: 0.16)) {
            driverCardContentOpacity = 0.0
        }

        // -------------------------------------------------
        // 2. On attend que l'ancien contenu soit invisible
        // -------------------------------------------------

        Task { @MainActor in

            try? await Task.sleep(
                nanoseconds: 160_000_000
            )

            guard !Task.isCancelled else {
                return
            }

            // -------------------------------------------------
            // 3. Remplacement des informations
            // -------------------------------------------------

            selectedCard = newCard

            // -------------------------------------------------
            // 4. Nouveau contenu -> apparition
            // -------------------------------------------------

            withAnimation(.easeIn(duration: 0.20)) {
                driverCardContentOpacity = 1.0
            }
        }
    }
    
    // MARK: - Compare mode

    // Déplace voitures + spots vers de nouvelles positions (x, z).
    @MainActor
    private func glideSlots(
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
    private func glideCamera(to x: Float, duration: TimeInterval) {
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
    private func enterCompareMode() async {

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
        print("⚠️ Aucun temps disponible pour cette session")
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
          uniqueKeysWithValues: layout.map {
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
    private func exitCompareMode() async {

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
    private func resetCompareLayoutInstantly() {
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
  private func snapToRow(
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
    private func updateTopDownLighting(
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
  private func activateRow(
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
    
    // MARK: - OpenF1 Retry

    @MainActor
    private func fetchWithRetry<T>(
        _ operation: @escaping () async throws -> T,
        maxAttempts: Int = 10
    ) async throws -> T {

        var lastError: Error?

        for attempt in 1...maxAttempts {

            print("🌐 OpenF1 — tentative \(attempt)/\(maxAttempts)")

            do {

                let result = try await operation()

                print("✅ OpenF1 — succès à la tentative \(attempt)/\(maxAttempts)")

                return result

            } catch {

                lastError = error

                print(
                    "⚠️ OpenF1 — erreur à la tentative \(attempt)/\(maxAttempts)"
                )
                print("   \(error)")

                guard attempt < maxAttempts else {
                    break
                }

                // 0,5 seconde entre chaque tentative
                do {
                    try await Task.sleep(
                        nanoseconds: 500_000_000
                    )
                } catch {
                    // Si la tâche est annulée, on arrête immédiatement
                    throw CancellationError()
                }
            }
        }

        print("❌ OpenF1 — échec après \(maxAttempts) tentatives")

        throw lastError ?? URLError(.unknown)
    }
    
    
  // MARK: - Circuit List
    @MainActor
    private func loadCircuitList(
      year: Int
    ) async {
      do {
          let sessions = try await fetchWithRetry {

              try await OpenF1API.fetch(
                  Session.self,
                  endpoint: .sessions,
                  filters: ["year": "\(year)"]
              )
          }

        circuits =
          groupSessionsByCircuit(sessions)
            .filter { hasQualifyingSession($0) }

          if f1Selection.selectedSessionKey == nil {
              f1Selection.selectedSessionKey =
                  await findLatestSessionWithStartingGrid()
          }

        print(" \(circuits.count) circuits trouvés pour \(year)")

      } catch {
        print("❌ Erreur chargement calendrier :")
        print(error)
      }
    }
    private func groupSessionsByCircuit(
        _ sessions: [Session]
    ) -> [Circuit] {

        let grouped =
            Dictionary(
                grouping: sessions,
                by: { $0.circuitKey }
            )

        return
            grouped
            .map { circuitKey, sessions in

                Circuit(
                    circuitKey: circuitKey,
                    name: sessions[0].circuitShortName,
                    country: sessions[0].countryName,
                    countryCode: sessions[0].countryCode,
                    sessions: sessions.sorted {
                        $0.dateStart < $1.dateStart
                    }
                )
            }
            .sorted { lhs, rhs in

                // On trie les circuits selon la date de la vraie course,
                // et non selon la première session reçue par l'API.
                //
                // Cela empêche par exemple les essais de Sakhir de placer
                // Sakhir avant Melbourne.

                guard
                    let lhsRaceDate = raceDate(for: lhs),
                    let rhsRaceDate = raceDate(for: rhs)
                else {
                    // Fallback si jamais une session Race manque.
                    return lhs.sessions.first?.dateStart
                        ?? .distantFuture
                        <
                        rhs.sessions.first?.dateStart
                        ?? .distantFuture
                }

                return lhsRaceDate < rhsRaceDate
            }
    }
  // MARK: - Year Picker
  private var yearPicker: some View {
    Menu {
      ForEach(
        (2023...2026).reversed(),
        id: \.self
      ) { year in
        Button(String(year)) {
            f1Selection.selectedYear =
            year
        }
      }
    } label: {
      HStack {
          Text(
              String(f1Selection.selectedYear)
          )
        Image(
          systemName:
            "chevron.down"
        )
      }
      .padding(
        .horizontal,
        14
      )
      .padding(
        .vertical,
        8
      )
      .background(
        .ultraThinMaterial,
        in: Capsule()
      )
    }
    .foregroundStyle(.white)
  }
  // MARK: - Race Picker
    private var racePicker: some View {

        Menu {

            ForEach(raceEntries) { entry in

                Button {
                    guard !entry.isDisabled else {
                        return
                    }

                    f1Selection.selectedSessionKey = entry.id

                } label: {

                    Text(entry.label)
                        .foregroundStyle(
                            entry.isDisabled
                                ? .secondary
                                : .primary
                        )
                }
                .disabled(entry.isDisabled)
            }

        } label: {

            HStack {

                Text(
                    selectedRaceLabel
                        ?? "Choisir une course"
                )

                Image(
                    systemName:
                        "chevron.down"
                )
            }
            .padding(
                .horizontal,
                14
            )
            .padding(
                .vertical,
                8
            )
            .background(
                .ultraThinMaterial,
                in: Capsule()
            )
        }
        .foregroundStyle(.white)
    }
  // Une ligne du menu déroulant :
  // soit une course simple,
  // soit une manche sprint.
    private struct RaceEntry:
        Identifiable
    {
        let id: Int
        let label: String
        let isDisabled: Bool
    }
    
    // MARK: - Session names
  private let qualifyingNames: Set<String> = [
    "Qualifying"
  ]
  private let sprintQualifyingNames: Set<String> = [
    "Sprint Qualifying",
    "Sprint Shootout",
  ]
    
    // Un circuit n'est retenu que s'il a accueilli au moins une session
    // de qualification (classique, sprint, ou les deux) — ce qui exclut
    // les essais de pré-saison (ex. Sakhir, sessions "Practice" seules)
    // sans bloquer ce même circuit une fois la vraie course arrivée.
    private func hasQualifyingSession(_ circuit: Circuit) -> Bool {

      circuit.sessions.contains { session in
        qualifyingNames.contains(session.sessionName)
          || sprintQualifyingNames.contains(session.sessionName)
      }
    }
    
    // Date de la course principale d'un circuit.
    // On utilise la session "Race", et non la première session du week-end,
    // afin d'ignorer les essais hivernaux dans l'ordre chronologique.
    private func raceDate(for circuit: Circuit) -> Date? {
        circuit.sessions
            .first(where: { $0.sessionName == "Race" })?
            .dateStart
    }

    // Une course est considérée comme future tant que sa session Race
    // n'a pas encore commencé.
    private func isFutureRace(_ circuit: Circuit) -> Bool {
        guard let raceDate = raceDate(for: circuit) else {
            return false
        }

        return raceDate > Date()
    }
    
    
  // Construit les entrées du menu.
    private var raceEntries: [RaceEntry] {

        circuits
            .compactMap { circuit -> [RaceEntry]? in

                guard
                    let quali = circuit.sessions.first(
                        where: {
                            qualifyingNames.contains(
                                $0.sessionName
                            )
                        }
                    )
                else {
                    return nil
                }

                let sprintQuali =
                    circuit.sessions.first {
                        sprintQualifyingNames.contains(
                            $0.sessionName
                        )
                    }

                let futureRace =
                    isFutureRace(circuit)

                var entries = [RaceEntry]()

                // -------------------------------------------------
                // Sprint Qualifying
                // -------------------------------------------------

                if let sprintQuali {

                    let cancelled =
                        sprintQuali.isCancelled

                    let label =
                        "\(circuit.flag) \(circuit.name) - SQ"
                        + (cancelled ? " Cancelled" : "")

                    entries.append(
                        RaceEntry(
                            id: sprintQuali.sessionKey,
                            label: label,
                            isDisabled:
                                cancelled
                                || futureRace
                        )
                    )
                }

                // -------------------------------------------------
                // Qualifying classique
                // -------------------------------------------------

                let cancelled =
                    quali.isCancelled

                let label: String

                if sprintQuali != nil {
                    label =
                        "\(circuit.flag) \(circuit.name) - Q"
                } else {
                    label =
                        "\(circuit.flag) \(circuit.name)"
                }

                let finalLabel =
                    label
                    + (cancelled ? " Cancelled" : "")

                entries.append(
                    RaceEntry(
                        id: quali.sessionKey,
                        label: finalLabel,
                        isDisabled:
                            cancelled
                            || futureRace
                    )
                )

                return entries
            }
            .flatMap { $0 }
    }
  private var selectedRaceLabel: String? {
    raceEntries.first {
      $0.id == f1Selection.selectedSessionKey
    }?.label
  }
    
    @MainActor
    private func findLatestSessionWithStartingGrid() async -> Int? {
        let candidates = raceEntries
            .filter { !$0.isDisabled }
            .reversed()

        for entry in candidates {
            do {
                let grid = try await fetchWithRetry {

                    try await OpenF1API.fetch(
                        StartingGrid.self,
                        endpoint: .startingGrid,
                        filters: [
                            "session_key": "\(entry.id)"
                        ]
                    )
                }

                if !grid.isEmpty {
                    return entry.id
                }

            } catch {
                print(
                    "⚠️ Starting grid indisponible pour \(entry.id): \(error)"
                )
            }
        }

        return nil
    }
    
    
    @MainActor
    private func setGridRendering(_ active: Bool) {
        sceneRoot.isEnabled=active
        if active {
            if pausedGridCamera { cameraTravelController?.resume() }
            if pausedGridLights { lightRigTravelController?.resume() }
            pausedGridCamera=false;pausedGridLights=false
        } else {
            pausedGridCamera=pausedGridCamera || cameraTravelController?.isPlaying == true
            pausedGridLights=pausedGridLights || lightRigTravelController?.isPlaying == true
            if pausedGridCamera { cameraTravelController?.pause() }
            if pausedGridLights { lightRigTravelController?.pause() }
            lightingTask?.cancel();lightingTask=nil
            cardDismissTask?.cancel();cardDismissTask=nil
        }
        CircuitPerformanceDiagnostics.shared.log("GRID_RENDER active=\(active) mounted=\(active) sceneCached=\(isSceneBuilt)")
    }

    @MainActor
    private func finishGridTravelWhenReady() async {
        // Unlike a wall-time sleep, this respects a paused/detached scene.
        while !Task.isCancelled, gridIsRendering, isTraveling,
              cameraTravelController?.isPlaying == true {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard !Task.isCancelled, gridIsRendering, isTraveling,
              let camera=cameraEntity, let root=raceRoot else { return }
        await transitionToTopDown(camera: camera,root: root,height: topDownHeight)
    }

  // MARK: - Load Static Assets
  @MainActor
  private func loadStaticAssets()
    async
  {
    async let modelRequest =
      loadModelEntity()
    async let environmentRequest =
      makeAmbientEnvironment()
    cachedModel =
      await modelRequest
    cachedEnvironment =
      await environmentRequest
      circuitInfos = CircuitLookup.load()
  }
    // MARK: - Load Race

    @MainActor
    private func loadRace(
        sessionKey: Int,
        suppliedGrid: [StartingGrid]? = nil,
        suppliedDrivers: [Driver]? = nil
    ) async {
        guard gridIsRendering, !Task.isCancelled else { return }
        setGridRendering(true)
        if isSceneBuilt, loadedGridSessionKey == sessionKey {
            if isTraveling { await finishGridTravelWhenReady() }
            return
        }
        do {

            print("🏁 Chargement de la session \(sessionKey)")

            // ---------------------------------------------------------
            // STARTING GRID
            // ---------------------------------------------------------

            let grid: [StartingGrid]
            if let suppliedGrid { grid = suppliedGrid } else {
            grid = try await fetchWithRetry {

                try await OpenF1API.fetch(
                    StartingGrid.self,
                    endpoint: .startingGrid,
                    filters: [
                        "session_key": "\(sessionKey)"
                    ]
                )
            }

            }
            print("🏎️ Starting grid reçue : \(grid.count) voitures")

            // ---------------------------------------------------------
            // DRIVERS
            // ---------------------------------------------------------

            let drivers: [Driver]
            if let suppliedDrivers { drivers = suppliedDrivers } else {
            drivers = try await fetchWithRetry {

                try await OpenF1API.fetch(
                    Driver.self,
                    endpoint: .drivers,
                    filters: [
                        "session_key": "\(sessionKey)"
                    ]
                )
            }

            }
            try Task.checkCancellation()
            guard gridIsRendering else { return }
            print("👤 Pilotes reçus : \(drivers.count)")

            // ---------------------------------------------------------
            // DONNÉES COURANTES
            // ---------------------------------------------------------

            currentGrid = grid
            currentDrivers = drivers
            selectedCard = nil

            // ---------------------------------------------------------
            // PREMIER CHARGEMENT
            // ---------------------------------------------------------

            guard isSceneBuilt else {

                print("🏗️ Première construction de la scène")

                // -------------------------------------------------
                // PREMIER CHARGEMENT : construction complète
                // -------------------------------------------------

                lightingTask?.cancel()

                isTopDownActive = false
                isTraveling = false

                cameraTravelSpeed = 0
                cameraStartX = 0
                cameraEndX = 0

                cameraTravelController = nil
                lightRigTravelController = nil

                gridCarPositions = []
                topDownRows = []

                let newScene = makeScene(
                    grid: grid,
                    drivers: drivers,
                    model: cachedModel,
                    environment: cachedEnvironment
                )

                // -------------------------------------------------
                // INSTALLATION DE LA NOUVELLE SCÈNE
                // -------------------------------------------------

                sceneRoot.children.removeAll()
                sceneRoot.addChild(newScene.root)

                cameraEntity = newScene.camera
                raceRoot = newScene.root

                topDownRows = newScene.topDownRows

                lightRig = newScene.lightRig

                topDownHeight = newScene.topDownHeight

                cameraTravelSpeed = newScene.cameraTravelSpeed
                cameraStartX = newScene.cameraStartX
                cameraEndX = newScene.cameraEndX

                gridCarPositions = newScene.gridCarPositions
                carsByPosition = newScene.carsByPosition

                normalRows = newScene.topDownRows

                carLength = newScene.carLength
                carWidth = newScene.carWidth

                finishLine = newScene.finishLine

                isCompareMode = false
                isCompareTransitioning = false

                // -------------------------------------------------
                // LA SCÈNE EST MAINTENANT CONSTRUITE
                // -------------------------------------------------

                isSceneBuilt = true
                loadedGridSessionKey = sessionKey
                isTraveling = true
                if let embedded {
                    var lights: [Entity] = []
                    newScene.root.forEachInHierarchy { node in
                        if node.components[SpotLightComponent.self] != nil || node.components[DirectionalLightComponent.self] != nil {
                            lights.append(node)
                        }
                    }
                    let sample = newScene.carsByPosition.values.first
                    let bounds = sample?.visualBounds(relativeTo: sample)
                    let modelHeight = bounds.map { $0.max.y-$0.min.y } ?? 1
                    embedded.publish(root: newScene.root,camera: newScene.camera,cars: newScene.carsByPosition,
                        lights: lights,finish: newScene.finishLine,length: newScene.carLength,height: modelHeight,
                        poleX: gridPosition(position: 1,width: newScene.carWidth,length: newScene.carLength).x,
                        physicalLength: CompareSettings.realCarLengthMeters)
                    await embedded.waitForPresentation()
                    guard !Task.isCancelled else { return }
                }

                print("✅ Scène construite")
                print("🎥 Début du travelling")

                // -------------------------------------------------
                // DÉMARRAGE DU TRAVELLING
                // -------------------------------------------------

                let travelControllers =
                    newScene.startCameraAnimation()

                cameraTravelController =
                    travelControllers?.camera

                lightRigTravelController =
                    travelControllers?.lightRig

                // -------------------------------------------------
                // ATTENTE DE LA FIN DU TRAVELLING
                // -------------------------------------------------

                await finishGridTravelWhenReady()

                return
            }

            // ---------------------------------------------------------
            // CHANGEMENT DE COURSE
            // ---------------------------------------------------------
            //
            // La scène 3D existe déjà.
            // On ne la reconstruit pas.
            // Seules les voitures / couleurs / données changent.
            //
            // ---------------------------------------------------------

            print("🔄 Changement de course — mise à jour des voitures")

            await updateCars(
                grid: grid,
                drivers: drivers
            )

            guard !Task.isCancelled, gridIsRendering else { return }
            loadedGridSessionKey = sessionKey
            print("✅ Course mise à jour")

        } catch is CancellationError {

            print("🛑 Chargement OpenF1 annulé")

        } catch {

            print("❌ Erreur OpenF1 :")
            print(error)
        }
    }
}
// MARK: - Background
@MainActor
private func makeBackgroundDome()
  -> ModelEntity
{
  var material =
    UnlitMaterial(
      color:
        UIColor(
          hue: 0.0,
          saturation: 0.0,
          brightness: 0.02,
          alpha: 1.0
        )
    )
  material.faceCulling =
    .none
  return ModelEntity(
    mesh:
      .generateSphere(
        radius: 5000
      ),
    materials: [material]
  )
}
// MARK: - Ambient Environment
@MainActor
private func makeAmbientEnvironment()
  async
  -> EnvironmentResource?
{
  guard
    let image =
      makeStudioEquirectangularImage()
  else {
    print(
      "❌ Could not generate the ambient environment image"
    )
    return nil
  }
  do {
    return try await EnvironmentResource(
      equirectangular:
        image,
      withName:
        "StudioEnvironment"
    )
  } catch {
    print(
      "❌ Ambient environment error : \(error)"
    )
    return nil
  }
}
// Image équirectangulaire 2:1
private func makeStudioEquirectangularImage()
  -> CGImage?
{
  let width =
    1024
  let height =
    512
  guard
    let context =
      CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space:
          CGColorSpaceCreateDeviceRGB(),
        bitmapInfo:
          CGImageAlphaInfo
          .premultipliedLast
          .rawValue
      )
  else {
    return nil
  }
  // -------------------------------------------------
  // Fond
  // -------------------------------------------------
  let colors =
    [
      CGColor(
        gray: 0.12,
        alpha: 1.0
      ),
      CGColor(
        gray: 0.03,
        alpha: 1.0
      ),
      CGColor(
        gray: 0.01,
        alpha: 1.0
      ),
    ] as CFArray
  if let gradient =
    CGGradient(
      colorsSpace:
        CGColorSpaceCreateDeviceGray(),
      colors:
        colors,
      locations: [0.0, 0.5, 1.0]
    )
  {
    context.drawLinearGradient(
      gradient,
      start:
        CGPoint(
          x: 0,
          y:
            CGFloat(
              height
            )
        ),
      end:
        CGPoint(
          x: 0,
          y: 0
        ),
      options: []
    )
  }
  // -------------------------------------------------
  // Softboxes
  // -------------------------------------------------
  func softbox(
    x: CGFloat,
    y: CGFloat,
    width w: CGFloat,
    height h: CGFloat,
    brightness: CGFloat
  ) {
    let layers =
      10
    let feather: CGFloat = 26
    for i in 0..<layers {
      let t =
        CGFloat(i)
        / CGFloat(
          layers - 1
        )
      let grow =
        (1 - t)
        * feather
      let rect =
        CGRect(
          x:
            x - grow,
          y:
            y - grow,
          width:
            w + 2 * grow,
          height:
            h + 2 * grow
        )
      let radius =
        min(
          rect.width,
          rect.height
        )
        * 0.25
      context.setFillColor(
        gray:
          1.0,
        alpha:
          brightness * 0.22
      )
      context.addPath(
        CGPath(
          roundedRect:
            rect,
          cornerWidth:
            radius,
          cornerHeight:
            radius,
          transform:
            nil
        )
      )
      context.fillPath()
    }
  }
  softbox(
    x: 256,
    y: 400,
    width: 512,
    height: 90,
    brightness: 1.0
  )
  softbox(
    x: 120,
    y: 230,
    width: 36,
    height: 200,
    brightness: 0.8
  )
  softbox(
    x: 868,
    y: 230,
    width: 36,
    height: 200,
    brightness: 0.8
  )
  softbox(
    x: 490,
    y: 290,
    width: 44,
    height: 120,
    brightness: 0.6
  )
  return context.makeImage()
}

private enum GridLayoutSettings {

  // Nombre de places toujours créées, quelle que soit la course :
  // garde la même géométrie (route, chemin caméra) d'un circuit à
  // l'autre, pour ne jamais reconstruire la scène en changeant de course.
  static let maxCars: Int = 24

  // Durée du fondu des voitures lors d'un changement de course.
  static let carFadeDuration: TimeInterval = 0.45
}

// MARK: - Ground Fade
private enum RoadFadeSettings {
  static let horizontalPlateau: Float = 0.55
  static let verticalPlateau: Float = 0.55
}
private func makeGroundFadeImage(
  width: Int = 512,
  height: Int = 128
) -> CGImage? {
  var pixels =
    [UInt8](
      repeating:
        0,
      count:
        width * height
    )
  for y in 0..<height {
    let v =
      Float(y)
      / Float(
        height - 1
      )
      * 2
      - 1
    let alphaV =
      1
      - smoothstep(
        RoadFadeSettings
          .verticalPlateau,
        1.0,
        abs(v)
      )
    for x in 0..<width {
      let u =
        Float(x)
        / Float(
          width - 1
        )
        * 2
        - 1
      let alphaU =
        1
        - smoothstep(
          RoadFadeSettings
            .horizontalPlateau,
          1.0,
          abs(u)
        )
      pixels[
        y * width + x
      ] =
        UInt8(
          (alphaU
            * alphaV
            * 255)
            .rounded()
        )
    }
  }
  guard
    let context =
      CGContext(
        data:
          &pixels,
        width:
          width,
        height:
          height,
        bitsPerComponent:
          8,
        bytesPerRow:
          width,
        space:
          CGColorSpaceCreateDeviceGray(),
        bitmapInfo:
          CGImageAlphaInfo
          .none
          .rawValue
      )
  else {
    return nil
  }
  return context.makeImage()
}
private func smoothstep(
  _ edge0: Float,
  _ edge1: Float,
  _ x: Float
) -> Float {
  let t =
    max(
      0,
      min(
        1,
        (x - edge0)
          / (edge1 - edge0)
      )
    )
  return
    t
    * t
    * (3
      - 2 * t)
}

// MARK: - Compare Settings
private enum CompareSettings {
  // Longueur réelle d'une F1 (m) : sert à convertir des mètres réels
  // en unités du modèle 3D (échelle = longueur du modèle / 5,5 m).
  static let realCarLengthMeters: Float = 5.5

  // Direction "avant" des voitures sur l'axe X (P1 est à X le plus petit,
  // la caméra avance vers -X) → l'avant pointe vers -X.
  static let frontDirection: Float = -1

  // Écart entre deux couloirs latéraux, en largeurs de voiture.
  static let laneSpacingFactor: Float = 1.3
  // Marge minimale pare-choc à pare-choc (1.08 = 8 % de longueur de voiture).
  static let bumperMarginFactor: Float = 1.08

  static let transitionDuration: TimeInterval = 1.0
  static let glideDuration: TimeInterval = 0.6

  // Longueur de sol supplémentaire (en longueurs de voiture) pour que
  // les dernières voitures ne sortent pas du sol en mode comparaison.
  static let extraGroundLengths: Float = 60

  static let fallbackCircuitLengthKm: Double = 5.0
}

// MARK: - Circuit lengths (JSON)
private typealias CircuitInfo = AppCircuitInfo

private enum CircuitLookup {

  static func load() -> [CircuitInfo] {
    guard
      let url = AppResourceFiles.available("circuitsData.json"),
      let data = try? Data(contentsOf: url),
      let infos = try? JSONDecoder().decode([CircuitInfo].self, from: data)
    else {
      print("❌ circuits.json introuvable ou invalide")
      return []
    }
    return infos
  }

  nonisolated private static func normalize(_ string: String) -> String {
    string
      .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
      .lowercased()
      .filter { $0.isLetter || $0.isNumber }
  }

  // OpenF1 et le JSON n'utilisent pas toujours le même code pays.
  private static let aliases = ["NED": "NLD", "MYS": "MAL", "MCO": "MON", "ARE": "UAE"]

  private static func canonical(_ code: String) -> String {
    let upper = code.uppercased()
    return aliases[upper] ?? upper
  }

  // Retrouve la longueur (km) du circuit à partir du nom OpenF1
  // (circuit_short_name) et du code pays.
  static func lengthKm(
    circuitName: String,
    countryCode: String,
    in infos: [CircuitInfo]
  ) -> Double? {

    let target = normalize(circuitName)
    guard !target.isEmpty else { return nil }

    let byName = infos.filter { info in
      [info.name, info.shortName, info.city]
        .map(normalize)
        .contains { candidate in
          !candidate.isEmpty
            && (candidate.contains(target) || target.contains(candidate))
        }
    }

    if let hit =
      byName.first(where: { canonical($0.countryCode) == canonical(countryCode) })
      ?? byName.first
    {
      return hit.length
    }

    let sameCountry = infos.filter {
      canonical($0.countryCode) == canonical(countryCode)
    }
    return sameCountry.count == 1 ? sameCountry[0].length : nil
  }
}

// MARK: - Compare Layout
private struct CompareSlot {
  let position: Int
  let x: Float
  let z: Float
}

private func elapsedSeconds(since start: ContinuousClock.Instant) -> Double {
  let c = start.duration(to: .now).components
  return Double(c.seconds) + Double(c.attoseconds) / 1_000_000_000_000_000_000.0
}

// Calcule la position de chaque voiture pour la comparaison des temps.
//
// - Référence = meilleur temps (= P1 en pratique).
// - écart % = temps / référence - 1
// - distance derrière P1 = écart % × longueur du circuit
//   (101 % du temps → 1 % de la longueur du circuit derrière).
// - Les voitures qui se chevauchent sont décalées latéralement
//   dans des couloirs 0, +1, -1, +2, -2…
private func computeCompareLayout(
  grid: [StartingGrid],
  circuitLengthKm: Double,
  carLength: Float,
  carWidth: Float,
  poleX: Float
) -> [CompareSlot] {

  let timed: [Double] = grid.compactMap { $0.lapDuration }.filter { $0 > 0 }
  guard let reference = timed.min() else { return [] }

  let metersToUnits = carLength / CompareSettings.realCarLengthMeters
  let circuitMeters = circuitLengthKm * 1000.0
  let minSeparation = carLength * CompareSettings.bumperMarginFactor

  // 1. Distance derrière la pole (en unités 3D)
  var gaps: [(position: Int, gap: Float)] = []
  var untimed: [Int] = []

  for entry in grid {
    if let time = entry.lapDuration, time > 0 {
      let ratio = time / reference - 1.0
      gaps.append((entry.position, Float(ratio * circuitMeters) * metersToUnits))
    } else {
      untimed.append(entry.position)
    }
  }

  // Pilotes sans temps : placés derrière le dernier chronométré.
  var last = gaps.map(\.gap).max() ?? 0
  for position in untimed.sorted() {
    last += minSeparation * 1.5
    gaps.append((position, last))
  }

  gaps.sort { $0.gap < $1.gap }

  // 2. Couloirs latéraux anti-collision
  let laneOrder = [0, 1, -1, 2, -2, 3, -3, 4, -4, 5, -5, 6, -6]
  let laneSpacing = carWidth * CompareSettings.laneSpacingFactor
  var lastGapInLane: [Int: Float] = [:]
  var slots: [CompareSlot] = []

  for item in gaps {

    let lane =
      laneOrder.first { lane in
        guard let previous = lastGapInLane[lane] else { return true }
        return item.gap - previous >= minSeparation
      } ?? 0

    lastGapInLane[lane] = item.gap

    slots.append(
      CompareSlot(
        position: item.position,
        // "derrière" = à l'opposé de l'avant de la voiture
        x: poleX - CompareSettings.frontDirection * item.gap,
        z: Float(lane) * laneSpacing
      )
    )
  }

  return slots
}

// MARK: - Driver stats card

private struct DriverCard: Equatable {
  let position: Int
  let driverNumber: Int
  let name: String
  let team: String
  let teamColor: UIColor
  let lapTime: String
  let gap: String
}

// Liquid Glass sur iOS 26+, matériau translucide en repli.
private struct GlassBackground: ViewModifier {
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
    if #available(iOS 26.0, *) {
      content.glassEffect(.regular, in: shape)
    } else {
      content.background(.ultraThinMaterial, in: shape)
    }
  }
}

private struct DriverStatsCard: View {

    let card: DriverCard
    let contentOpacity: Double

    var body: some View {

        VStack(alignment: .leading, spacing: 14) {

            HStack(spacing: 12) {

                RoundedRectangle(cornerRadius: 2)
                    .fill(Color(card.teamColor))
                    .frame(width: 4, height: 44)

                VStack(alignment: .leading, spacing: 2) {

                    Text(card.name)
                        .font(.headline)

                    Text(card.team)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Text("#\(card.driverNumber)")
                    .font(
                        .system(
                            size: 30,
                            weight: .bold,
                            design: .rounded
                        )
                    )
                    .foregroundStyle(
                        Color(card.teamColor)
                    )
            }

            HStack {

                stat(
                    "Position",
                    "P\(card.position)"
                )

                Spacer()

                stat(
                    "Qualification time",
                    card.lapTime
                )

                Spacer()

                stat(
                    "Pole interval",
                    card.gap
                )
            }
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(maxWidth: 420)
        .opacity(contentOpacity)
        .modifier(GlassBackground())
    }

    private func stat(
        _ title: String,
        _ value: String
    ) -> some View {

        VStack(alignment: .leading, spacing: 2) {

            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)

            Text(value)
                .font(
                    .system(
                        .body,
                        design: .rounded,
                        weight: .semibold
                    )
                )
                .monospacedDigit()
        }
    }
}
// MARK: - Scene Result
@MainActor
private struct GridScene {

  let root: Entity
  var camera: Entity? = nil
  var cameraEnd: Transform? = nil
  var lightRig: Entity? = nil
  var lightRigEnd: Transform? = nil
  var cameraDuration: TimeInterval = 15.0
  var cameraStartX: Float = 0
  var cameraTravelSpeed: Float = 0
  var cameraEndX: Float = 0
  // TopDown
  var topDownRows: [TopDownRow] = []
  var topDownHeight: Float = 0
  // Positions des voitures
  // utilisées pour détecter la voiture
  // la plus proche lors d'un tap.
  var gridCarPositions: [GridCarPosition] = []
    var carsByPosition: [Int: Entity] = [:]
    
    var carLength: Float = 1
    var carWidth: Float = 0.4
    var finishLine: Entity? = nil
    
  func startCameraAnimation()
    -> (camera: AnimationPlaybackController, lightRig: AnimationPlaybackController?)?
  {
    guard let camera,
      let cameraEnd
    else {
      return nil
    }

    let cameraController =
      camera.move(
        to:
          cameraEnd,
        relativeTo:
          root,
        duration:
          cameraDuration,
        timingFunction:
          .easeInOut
      )

    var lightController:
      AnimationPlaybackController? = nil

    if let lightRig,
      let lightRigEnd
    {
      lightController =
        lightRig.move(
          to:
            lightRigEnd,
          relativeTo:
            root,
          duration:
            cameraDuration,
          timingFunction:
            .easeInOut
        )
    }

    return (
      camera: cameraController,
      lightRig: lightController
    )
  }
}
// MARK: - Model Loading
@MainActor
private func loadModelEntity()
  async
  -> Entity?
{
  do {
    // -------------------------------------------------
    // 1. USDZ
    // -------------------------------------------------
    if let usdzURL =
      Bundle.main.url(
        forResource:
          "F1Model",
        withExtension:
          "usdz"
      )
    {
      return try await Entity(
        contentsOf:
          usdzURL
      )
    }
    // -------------------------------------------------
    // 2. OBJ → USD
    // -------------------------------------------------
    guard
      let objURL =
        Bundle.main.url(
          forResource:
            "F1Model",
          withExtension:
            "obj"
        )
    else {
      return nil
    }
    let usdURL =
      try await convertOBJToUSD(
        objURL
      )
    return try await Entity(
      contentsOf:
        usdURL
    )
  } catch {
    print(
      "❌ Model conversion/loading error : \(error)"
    )
    return nil
  }
}
// Conversion OBJ → USD
private func convertOBJToUSD(
  _ objURL: URL
) async throws -> URL {
  try await Task.detached(
    priority:
      .userInitiated
  ) {
    let fileManager =
      FileManager.default
    let build =
      Bundle.main.object(
        forInfoDictionaryKey:
          "CFBundleVersion"
      ) as? String
      ?? "0"
    let cacheDirectory =
      fileManager.urls(
        for:
          .cachesDirectory,
        in:
          .userDomainMask
      )[0]
    let cachedURL =
      cacheDirectory
      .appendingPathComponent(
        "F1Model-\(build).usdc"
      )
    if fileManager.fileExists(
      atPath:
        cachedURL.path
    ) {
      return cachedURL
    }
    guard
      MDLAsset
        .canExportFileExtension(
          "usdc"
        )
    else {
      print(
        "❌ ModelIO cannot export USD on this platform"
      )
      throw CocoaError(
        .fileWriteUnknown
      )
    }
    let temporaryURL =
      cacheDirectory
      .appendingPathComponent(
        "F1Model-tmp.usdc"
      )
    try? fileManager.removeItem(
      at:
        temporaryURL
    )
    let asset =
      MDLAsset(
        url:
          objURL
      )
    try asset.export(
      to:
        temporaryURL
    )
    try fileManager.moveItem(
      at:
        temporaryURL,
      to:
        cachedURL
    )
    return cachedURL
  }.value
}
// MARK: - Scene Creation
@MainActor
private func makeScene(
  grid: [StartingGrid],
  drivers: [Driver],
  model: Entity?,
  environment:
    EnvironmentResource?
) -> GridScene {
  let root =
    Entity()
  // =====================================================
  // 3D MODEL
  // =====================================================
  guard
    let modelEntity =
      model
  else {
    print(
      "❌ Could not load F1Model.obj"
    )
    return GridScene(
      root:
        root
    )
  }
  // =====================================================
  // CREATE TEMPLATE
  // =====================================================
  let template =
    Entity()
  for child
    in Array(
      modelEntity.children
    )
  {
    template.addChild(
      child
    )
  }
  // =====================================================
  // MEASURE MODEL
  // =====================================================
  let bounds =
    template.visualBounds(
      relativeTo:
        template
    )
  let minB =
    bounds.min
  let maxB =
    bounds.max
  // X = longueur
  // Y = hauteur
  // Z = largeur
  let width =
    maxB.z - minB.z
  let height =
    maxB.y - minB.y
  let length =
    maxB.x - minB.x
  let center =
    SIMD3<Float>(
      (minB.x
        + maxB.x) / 2,
      (minB.y
        + maxB.y) / 2,
      (minB.z
        + maxB.z) / 2
    )
  print(
    " Dimensions du modèle :"
  )
  print(
    "Longueur X = \(length)"
  )
  print(
    "Hauteur Y = \(height)"
  )
  print(
    "Largeur Z = \(width)"
  )
  // =====================================================
  // SORT GRID
  // =====================================================
  let sortedGrid =
    grid.sorted {
      $0.position
        < $1.position
    }

  // =====================================================
  // CAMERA X EXTENT
  // =====================================================
    let numberOfCars = sortedGrid.count
    print("️ Nombre de voitures sur la grille : \(numberOfCars)")

    let slotCount = GridLayoutSettings.maxCars

    let startX = (Float(slotCount) + 1.5) * length
    let endX = -1.5 * length
  // =====================================================
  // ENVIRONMENT
  // =====================================================
  var imageBasedLight: Entity? = nil
  if let environment {
    let iblEntity =
      Entity()
    iblEntity.components.set(
      ImageBasedLightComponent(
        source:
          .single(
            environment
          ),
        intensityExponent:
          LightingSettings
          .environmentExponent
      )
    )
    root.addChild(
      iblEntity
    )
    imageBasedLight =
      iblEntity
  }
  // =====================================================
  // GROUND
  // =====================================================
    let groundMargin: Float =
      6 * length
    let groundFarX =
      startX
      + groundMargin
      + CompareSettings.extraGroundLengths * length
  let groundNearX =
    endX
    - groundMargin
  let groundLength =
    groundFarX
    - groundNearX
  let groundCenterX =
    (groundFarX
      + groundNearX) / 2
  let groundWidth: Float =
    7.8947368421
    * length
  var groundMaterial =
    PhysicallyBasedMaterial()
  groundMaterial.baseColor =
    .init(
      tint:
        UIColor(
          hue:
            0.0,
          saturation:
            0.0,
          brightness:
            0.0,
          alpha:
            1.0
        )
    )
  groundMaterial.roughness =
    1.0
  groundMaterial.metallic =
    0.0
  groundMaterial.specular =
    0.0
  if let fadeImage =
    makeGroundFadeImage(),
    let fadeTexture =
      try? TextureResource(
        image:
          fadeImage,
        options:
          .init(
            semantic:
              .raw
          )
      )
  {
    var opacity =
      PhysicallyBasedMaterial
      .Opacity(
        floatLiteral:
          1.0
      )
    opacity.texture =
      .init(
        fadeTexture
      )
    groundMaterial.blending =
      .transparent(
        opacity:
          opacity
      )
  } else {
    print(
      "❌ Could not generate the ground fade texture"
    )
  }
  let ground =
    ModelEntity(
      mesh:
        .generatePlane(
          width:
            groundLength,
          depth:
            groundWidth
        ),
      materials: [groundMaterial]
    )
  ground.position =
    SIMD3<Float>(
      groundCenterX,
      -height / 2,
      0
    )
  if let imageBasedLight {
    ground.components.set(
      ImageBasedLightReceiverComponent(
        imageBasedLight:
          imageBasedLight
      )
    )
  }
  root.addChild(
    ground
  )
    
    // =====================================================
    // FINISH LINE (visible uniquement en mode comparaison)
    // =====================================================
    let poleFrontX =
      gridPosition(position: 1, width: width, length: length).x
      + CompareSettings.frontDirection * length / 2

    let finishLine = ModelEntity(
      mesh: .generatePlane(width: 0.12 * length, depth: 14 * width),
      materials: [UnlitMaterial(color: .white)]
    )
    finishLine.position = SIMD3<Float>(poleFrontX, -height / 2 + 0.002, 0)
    finishLine.components.set(OpacityComponent(opacity: 0))
    finishLine.isEnabled = false
    root.addChild(finishLine)
    
    // =====================================================
    // CREATE CAR SLOTS
    // =====================================================
    //
    // Une place est créée pour chaque position de 1 à
    // GridLayoutSettings.maxCars, occupée ou non par la course actuelle.
    // Changer de course ne fait plus que recolorer/masquer ces places :
    // la géométrie (route, caméra, rangées) ne bouge jamais.

    var spotlightsByPosition: [Int: Entity] = [:]
    var carsByPosition: [Int: Entity] = [:]
    var gridCarPositions: [GridCarPosition] = []

    let driversByNumber = Dictionary(
      uniqueKeysWithValues: drivers.map { ($0.driverNumber, $0) }
    )

    let gridByPosition = Dictionary(
      uniqueKeysWithValues: sortedGrid.map { ($0.position, $0) }
    )

    for slotPosition in 1...GridLayoutSettings.maxCars {

      let carPosition = gridPosition(
        position: slotPosition,
        width: width,
        length: length
      )

      let entry = gridByPosition[slotPosition]
      let driver = entry.flatMap { driversByNumber[$0.driverNumber] }
      let color = driver.map { UIColor(hex: $0.teamColour) } ?? .white

      let car = makeCar(
        from: template,
        color: color,
        center: center,
        imageBasedLight: imageBasedLight
      )

      car.position = carPosition
        
        // Zone de hit-test (boîte englobante) + cible de geste,
        // uniquement pour les places occupées.
        car.components.set(
          CollisionComponent(
            shapes: [
              .generateBox(size: SIMD3<Float>(length, height, width))
            ]
          )
        )
        if driver != nil {
          car.components.set(InputTargetComponent())
        }

      // Une place sans pilote pour cette course reste invisible.
      car.components.set(
        OpacityComponent(opacity: driver != nil ? 1.0 : 0.0)
      )

      root.addChild(car)
      carsByPosition[slotPosition] = car

      if let driver {

        gridCarPositions.append(
          GridCarPosition(position: slotPosition, x: carPosition.x)
        )

        print(
          "️ P\(slotPosition) → #\(driver.driverNumber) "
            + "\(driver.fullName) → \(driver.teamName)"
        )

      } else {
        print("⚪️ P\(slotPosition) → place vide pour cette course")
      }

      // Spot individuel, toujours créé (même sans pilote), pour garder
      // les mêmes rangées d'une course à l'autre.
      let spot = makeCarSpotlight(above: carPosition, length: length)
      root.addChild(spot)
      spotlightsByPosition[slotPosition] = spot
    }
  // =====================================================
  // TOP DOWN ROWS
  // =====================================================
  var topDownRows: [TopDownRow] = []
    let maxPosition = GridLayoutSettings.maxCars
  var rowStart =
    1
  while rowStart <= maxPosition {
    guard
      let spotA =
        spotlightsByPosition[
          rowStart
        ]
    else {
      rowStart += 2
      continue
    }
    var spots =
      [spotA]
    var xs =
      [
        spotA.position.x
      ]
    var positions =
      [
        rowStart
      ]
    if let spotB =
      spotlightsByPosition[
        rowStart + 1
      ]
    {
      spots.append(
        spotB
      )
      xs.append(
        spotB.position.x
      )
      positions.append(
        rowStart + 1
      )
    }
    topDownRows.append(
      TopDownRow(
        centerX:
          xs.reduce(
            0,
            +
          )
          / Float(
            xs.count
          ),
        spotlights:
          spots,
        positions:
          positions
      )
    )
    rowStart += 2
  }
  let topDownHeight =
    TopDownSettings
    .heightMultiplier
    * length
  // =====================================================
  // CAMERA
  // =====================================================
  let cameraEntity =
    PerspectiveCamera()
  cameraEntity.camera.near =
    0.1
  cameraEntity.camera.far =
    10000
  cameraEntity.camera
    .fieldOfViewOrientation =
    .vertical
  cameraEntity.camera
    .fieldOfViewInDegrees =
    68
  // =====================================================
  // NOMBRE DE LIGNES
  // =====================================================
  let numberOfRows =
    (numberOfCars
      + 1)
    / 2
  let rearX =
    -Float(
      max(
        numberOfRows - 1,
        0
      )
    )
    * length
    * 1.25
  _ = rearX
  // =====================================================
  // POSITION CAMERA
  // =====================================================
  let startY =
    height
    * 1.5
  let startZ: Float =
    0
  // =====================================================
  // TARGET
  // =====================================================
  let lookAhead =
    5.0 * length
  let target =
    SIMD3<Float>(
      startX
        + lookAhead,
      0,
      0
    )
  // =====================================================
  // CAMERA LOOK AT
  // =====================================================
  root.addChild(
    cameraEntity
  )
  cameraEntity.look(
    at:
      target,
    from:
      SIMD3<Float>(
        startX,
        startY,
        startZ
      ),
    relativeTo:
      root
  )
  // =====================================================
  // CAMERA ANIMATION
  // =====================================================
  let animationDuration: TimeInterval =
    15.0
  var endTransform =
    cameraEntity.transform
  endTransform.translation =
    SIMD3<Float>(
      endX,
      startY,
      0
    )
  // =====================================================
  // LIGHT RIG
  // =====================================================
  let lightRig =
    Entity()
  lightRig.position =
    SIMD3<Float>(
      startX,
      0,
      0
    )
  root.addChild(
    lightRig
  )
  addLighting(
    to:
      lightRig,
    length:
      length,
    height:
      height
  )
  var lightRigEnd =
    lightRig.transform
  lightRigEnd.translation =
    SIMD3<Float>(
      endX,
      0,
      0
    )
  // =====================================================
  // RETURN
  // =====================================================
  let cameraTravelSpeed =
    Float(
      abs(endX - startX)
    )
    / Float(animationDuration)

  return GridScene(
    root:
      root,
    camera:
      cameraEntity,
    cameraEnd:
      endTransform,
    lightRig:
      lightRig,
    lightRigEnd:
      lightRigEnd,
    cameraDuration:
      animationDuration,
    cameraStartX:
      startX,
    cameraTravelSpeed:
      cameraTravelSpeed,
    cameraEndX:
      endX,
    topDownRows:
      topDownRows,
    topDownHeight:
      topDownHeight,
    gridCarPositions:
      gridCarPositions,
    carsByPosition:
      carsByPosition,
    carLength: length,
    carWidth: width,
    finishLine: finishLine
  )
}
// MARK: - Depth of Field
private enum DepthOfFieldSettings {
  static let isEnabled =
    true
  static let transition: Float =
    2.5
  static let maxBlur: Float =
    0.012
}
// MARK: - Focus Zone
private enum FocusZone {
  static let distance: Float =
    1.6
  static let depth: Float =
    2.2
  static let softness: Float =
    1.7
}
// MARK: - TopDown Settings
private enum TopDownSettings {
  static let heightMultiplier: Float =
    6.0
  static let transitionDuration: TimeInterval =
    2.0

  // Bornes de sécurité pour la durée de rotation héritée
  // de la vitesse du travelling.
  static let minTransitionDuration: TimeInterval =
    0.8

  static let maxTransitionDuration: TimeInterval =
    2.0

  static let pointsPerRow: CGFloat =
    160
  static let snapDuration: TimeInterval =
    0.3
  static let spotlightStaggerSeconds: Double =
    0.25
  static let spotIlluminance: Float =
    10000
  static let spotlightFadeDistance: Float =
    0.50
  static let spotlightFullDistance: Float =
    0.35
}
// MARK: - TopDown Row
// Position d'une voiture sur la grille.
// Sert notamment à déterminer quelle voiture est la plus proche
// de la caméra pendant le travelling lorsqu'on appuie sur l'écran.
private struct GridCarPosition {
  let position: Int
  let x: Float
}
// Une "ligne" de la grille (2 voitures), pour la navigation en plongée
private struct TopDownRow {
  let centerX: Float
  let spotlights: [Entity]
  let positions: [Int]
}
// MARK: - Lighting Settings
private enum LightingSettings {
  static let keyIlluminance: Float =
    9000
  static let spillIlluminance: Float =
    2500
  static let ambientIntensity: Float =
    60
  static let environmentExponent: Float =
    0.5
}
// MARK: - Lighting
@MainActor
private func addLighting(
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
private func makeCarSpotlight(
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
private func spotLumens(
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
private func gridPosition(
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
private func makeCar(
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
private func updateCarColor(car: Entity, color: UIColor) {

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

// MARK: - Entity Hierarchy
extension Entity {
  func forEachInHierarchy(
    _ body:
      (Entity) -> Void
  ) {
    body(
      self
    )
    for child
      in children
    {
      child.forEachInHierarchy(
        body
      )
    }
  }
}
// MARK: - UIColor Hex
extension UIColor {
  convenience init(
    hex:
      String
  ) {
    var hexSanitized =
      hex.trimmingCharacters(
        in:
          .whitespacesAndNewlines
      )
    hexSanitized =
      hexSanitized
      .replacingOccurrences(
        of:
          "#",
        with:
          ""
      )
    var rgb: UInt64 =
      0
    Scanner(
      string:
        hexSanitized
    )
    .scanHexInt64(
      &rgb
    )
    let red =
      CGFloat(
        (rgb >> 16)
          & 0xFF
      )
      / 255.0
    let green =
      CGFloat(
        (rgb >> 8)
          & 0xFF
      )
      / 255.0
    let blue =
      CGFloat(
        rgb
          & 0xFF
      )
      / 255.0
    self.init(
      red:
        red,
      green:
        green,
      blue:
        blue,
      alpha:
        1.0
    )
  }
}

