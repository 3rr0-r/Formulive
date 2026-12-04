//
//  F1ModelView+Loading.swift
//  Chargement du calendrier, des courses et des ressources statiques de la grille.
//

import ModelIO
import RealityKit
import SwiftUI
import simd

extension F1ModelView {
    @MainActor
    func fetchWithRetry<T>(
        _ operation: @escaping () async throws -> T,
        maxAttempts: Int = 10
    ) async throws -> T {

        var lastError: Error?

        for attempt in 1...maxAttempts {

            appLog("🌐 LiveTiming — tentative \(attempt)/\(maxAttempts)")

            do {

                let result = try await operation()

                appLog("✅ LiveTiming — succès à la tentative \(attempt)/\(maxAttempts)")

                return result

            } catch {

                lastError = error

                appLog(
                    "⚠️ LiveTiming — erreur à la tentative \(attempt)/\(maxAttempts)"
                )
                appLog("   \(error)")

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

        appLog("❌ LiveTiming — échec après \(maxAttempts) tentatives")

        throw lastError ?? URLError(.unknown)
    }
    
    
  // MARK: - Circuit List
    @MainActor
    func loadCircuitList(
      year: Int
    ) async {
      do {
          let sessions = try await fetchWithRetry {

              try await LiveTimingAPI.fetch(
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

        appLog(" \(circuits.count) circuits trouvés pour \(year)")

      } catch {
        appLog("❌ Erreur chargement calendrier :")
        appLog(error)
      }
    }
    func groupSessionsByCircuit(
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
    // Un circuit n'est retenu que s'il a accueilli au moins une session
    // de qualification (classique, sprint, ou les deux) — ce qui exclut
    // les essais de pré-saison (ex. Sakhir, sessions "Practice" seules)
    // sans bloquer ce même circuit une fois la vraie course arrivée.
    func hasQualifyingSession(_ circuit: Circuit) -> Bool {

      circuit.sessions.contains { session in
        qualifyingNames.contains(session.sessionName)
          || sprintQualifyingNames.contains(session.sessionName)
      }
    }
    
    // Date de la course principale d'un circuit.
    // On utilise la session "Race", et non la première session du week-end,
    // afin d'ignorer les essais hivernaux dans l'ordre chronologique.
    func raceDate(for circuit: Circuit) -> Date? {
        circuit.sessions
            .first(where: { $0.sessionName == "Race" })?
            .dateStart
    }

    // Une course est considérée comme future tant que sa session Race
    // n'a pas encore commencé.
    func isFutureRace(_ circuit: Circuit) -> Bool {
        guard let raceDate = raceDate(for: circuit) else {
            return false
        }

        return raceDate > Date()
    }
    
    
  // Construit les entrées du menu.
    var raceEntries: [RaceEntry] {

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
  var selectedRaceLabel: String? {
    raceEntries.first {
      $0.id == f1Selection.selectedSessionKey
    }?.label
  }
    
    @MainActor
    func findLatestSessionWithStartingGrid() async -> Int? {
        let candidates = raceEntries
            .filter { !$0.isDisabled }
            .reversed()

        for entry in candidates {
            do {
                let grid = try await fetchWithRetry {

                    try await LiveTimingAPI.fetch(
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
                appLog(
                    "⚠️ Starting grid indisponible pour \(entry.id): \(error)"
                )
            }
        }

        return nil
    }
    
    
    @MainActor
    func setGridRendering(_ active: Bool) {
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
    func finishGridTravelWhenReady() async {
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
  func loadStaticAssets()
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
    func loadRace(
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

            appLog("🏁 Chargement de la session \(sessionKey)")

            // ---------------------------------------------------------
            // STARTING GRID
            // ---------------------------------------------------------

            let grid: [StartingGrid]
            if let suppliedGrid { grid = suppliedGrid } else {
            grid = try await fetchWithRetry {

                try await LiveTimingAPI.fetch(
                    StartingGrid.self,
                    endpoint: .startingGrid,
                    filters: [
                        "session_key": "\(sessionKey)"
                    ]
                )
            }

            }
            appLog("🏎️ Starting grid reçue : \(grid.count) voitures")

            // ---------------------------------------------------------
            // DRIVERS
            // ---------------------------------------------------------

            let drivers: [Driver]
            if let suppliedDrivers { drivers = suppliedDrivers } else {
            drivers = try await fetchWithRetry {

                try await LiveTimingAPI.fetch(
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
            appLog("👤 Pilotes reçus : \(drivers.count)")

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

                appLog("🏗️ Première construction de la scène")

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

                appLog("✅ Scène construite")
                appLog("🎥 Début du travelling")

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

            appLog("🔄 Changement de course — mise à jour des voitures")

            await updateCars(
                grid: grid,
                drivers: drivers
            )

            guard !Task.isCancelled, gridIsRendering else { return }
            loadedGridSessionKey = sessionKey
            appLog("✅ Course mise à jour")

        } catch is CancellationError {

            appLog("🛑 Chargement LiveTiming annulé")

        } catch {

            appLog("❌ Erreur LiveTiming :")
            appLog(error)
        }
    }
}
