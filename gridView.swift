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
    @Environment(\.scenePhase) var gridScenePhase
    @State var pausedGridCamera = false
    @State var pausedGridLights = false
    @State var gridAssetsReady = false
    @State var loadedGridSessionKey: Int?
    @State var loadedGridYear: Int?
    var gridIsRendering: Bool { isActive && gridScenePhase != .background }

    @Environment(F1Selection.self)
    var f1Selection
  @State var cameraEntity: Entity? = nil
  @State var raceRoot: Entity? = nil
  @State var topDownRows: [TopDownRow] = []
  @State var currentRowIndex: Int = 0
  @State var isTopDownActive = false
  @State var lightingTask: Task<Void, Never>? = nil
  @State var lightRig: Entity? = nil
  @State var sceneRoot = Entity()
  @State var cachedModel: Entity? = nil
  @State var cachedEnvironment: EnvironmentResource? = nil
  @State var circuits: [Circuit] = []
  @State var gridCarXPositions: [Int: Float] = [:]
  // MARK: Travel / tap
  @State var isTraveling = false
  @State var gridCarPositions: [GridCarPosition] = []
  @State var topDownHeight: Float = 0
  @State var isSceneBuilt = false
  @State var carsByPosition: [Int: Entity] = [:]

  @State var cameraTravelSpeed: Float = 0
  @State var cameraStartX: Float = 0
  @State var cameraEndX: Float = 0
  @State var cameraTravelController: AnimationPlaybackController? = nil
  @State var lightRigTravelController: AnimationPlaybackController? = nil
    
    // MARK: Compare
    @State var isCompareMode = false
    @State var isCompareTransitioning = false
    @State var normalRows: [TopDownRow] = []
    @State var carBasePositions: [Int: SIMD3<Float>] = [:]
    @State var currentGrid: [StartingGrid] = []
    @State var circuitInfos: [CircuitInfo] = []
    @State var carLength: Float = 1
    @State var carWidth: Float = 0.4
    @State var finishLine: Entity? = nil
    @State var dragStartX: Float? = nil
    
    // MARK: Driver card

    @State var selectedCard: DriverCard? = nil
    @State var currentDrivers: [Driver] = []

    // Animation du contenu de la carte
    @State var driverCardContentOpacity: Double = 1.0

    // Permet d'annuler un dismiss déclenché par le tap général
    @State var cardDismissTask: Task<Void, Never>? = nil
    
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
      // Le choix de l'année et de la course se fait depuis l'analyse des Grands Prix (bouton « Vue 3D »).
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

    func handleGridDrag(translation: CGFloat) {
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

    func finishGridDrag(translation: CGFloat, predictedTranslation: CGFloat) {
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

    func handleTravelTap() {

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

            appLog(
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

    func bindEmbeddedControls(_ bridge: CircuitLegacyGridBridge) {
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
    var rowSpacing: Float {
      guard normalRows.count > 1 else {
        return 1
      }
      return abs(normalRows[1].centerX - normalRows[0].centerX)
    }

    // Le bouton n'apparaît qu'en mode défilement (jamais pendant les
    // animations), sur la première rangée, ou en mode comparaison.
    var showCompareButton: Bool {
      isTopDownActive
        && !isTraveling
        && !isCompareTransitioning
        && (isCompareMode || currentRowIndex == 0)
    }

    // Même sensibilité de défilement que la grille.
    var compareUnitsPerPoint: Float {
      rowSpacing / Float(TopDownSettings.pointsPerRow)
    }

    func clampCompareX(_ x: Float) -> Float {
      let xs = topDownRows.map(\.centerX)
      guard let lo = xs.min(), let hi = xs.max() else { return x }
      return min(max(x, lo), hi)
    }

    // Spot de chaque place, retrouvé depuis les rangées d'origine.
    var spotsByPosition: [Int: Entity] {
      var result: [Int: Entity] = [:]
      for row in normalRows {
        for (index, position) in row.positions.enumerated() {
          result[position] = row.spotlights[index]
        }
      }
      return result
    }

    func currentCircuitLengthKm() -> Double {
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
        appLog("⚠️ Longueur du circuit inconnue, valeur par défaut")
        return CompareSettings.fallbackCircuitLengthKm
      }
      return length
    }
    
    @MainActor
    func updateCars(
      grid: [StartingGrid],
      drivers: [Driver]
    ) async {

      let driversByNumber = Dictionary(
        lastWins: drivers.map { ($0.driverNumber, $0) }
      )

      let gridByPosition = Dictionary(
        lastWins: grid.map { ($0.position, $0) }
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
    func fadeCars(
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

    // MARK: - Session names
  let qualifyingNames: Set<String> = [
    "Qualifying"
  ]
  let sprintQualifyingNames: Set<String> = [
    "Sprint Qualifying",
    "Sprint Shootout",
  ]
    
}
