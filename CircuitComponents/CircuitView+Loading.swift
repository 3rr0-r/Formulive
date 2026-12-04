// CircuitView+Loading.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

extension CircuitView {
    @MainActor
    func installCircuitGeometry(
        _ circuit: FIACircuit
    ) throws {
        let performanceSpan = CircuitPerformanceDiagnostics.shared.begin("InstallGeometry")
        defer { CircuitPerformanceDiagnostics.shared.end(performanceSpan) }
        let controlLinePoint = CGPoint(
            x: CGFloat(circuit.controlLine.position.x),
            y: CGFloat(circuit.controlLine.position.y)
        )

        let sampledTrack = BSplineEvaluator.sample(
            spline: circuit.track.spline,
            samples: 2500
        )

        // Validate before touching the currently displayed geometry. If the
        // target circuit is invalid, a transition can therefore restore the
        // previous circuit instead of leaving an empty scene.
        guard !sampledTrack.isEmpty else {
            throw CircuitError.invalidSpline
        }

        trackPoints = reorderTrackPoints(
            sampledTrack,
            startingAt: controlLinePoint
        )
        circuitGeometryRevision = UUID()
        historicalProgress.reset()
        trackGapProjector = CircuitTrackProgressProjector(trackPoints)
        circuitRaceDirection = 1

        // All expensive projections are still precomputed only once per
        // circuit, never during Canvas animation frames.
        rebuildOverlayGeometry(circuit: circuit)

        if let pitLane = circuit.pitLane,
           pitLane.detected {
            pitLanePoints = convertPoints(pitLane.points)
        } else {
            pitLanePoints = []
        }

        pitFacilities = circuit.pitFacilities

        if let facilities = circuit.pitFacilities {
            rebuildPaddockGeometry(facilities: facilities)
        } else {
            garageGroups = []
            garageDisplayOffset = .zero
        }

        errorMessage = nil
    }

    @MainActor
    func resetInteractiveSceneState() {
        zoomProgress = 0
        paddockPanX = 0
        dragStartPanX = 0
        isDraggingPaddock = false
        garageOpacity = 0
        pitstopOpacity = 0
        isPaddockExpanded = false
    }

    // ========================================================
    // MARK: - CURRENT OR PREVIOUS GRAND PRIX AT PAGE OPEN
    // ========================================================

    func circuitForMeeting(
        _ meeting: CircuitMeetingOption,
        year: Int
    ) -> FIACircuit? {
        circuitMatching(CircuitIdentityDescriptor(
            names: [meeting.location, meeting.circuit_short_name].compactMap { $0 },
            events: [meeting.meeting_name, meeting.meeting_official_name].compactMap { $0 },
            circuitKey: meeting.circuit_key, meetingKey: meeting.meeting_key, year: year), year: year)
    }

    func circuitMatching(_ query: CircuitIdentityDescriptor, year: Int) -> FIACircuit? {
        // Pick the nearest FIA year for each physical name before resolving;
        // duplicate annual records must not create artificial ambiguity.
        let groups = Dictionary(grouping: availableCircuits) {
            CircuitIdentityResolver.normalized($0.metadata.circuit)
        }
        let candidates = groups.values.compactMap { group in
            group.min { a, b in
                let ay = a.metadata.year, by = b.metadata.year
                if ay == year { return by != year }
                if by == year { return false }
                if (ay < year) != (by < year) { return ay < year }
                return ay < year ? ay > by : ay < by
            }
        }
        return CircuitIdentityResolver.uniqueMatch(query, in: candidates) { circuit in
            CircuitCalibrationLibrary.identity(for: circuit, year: year)
        }
    }

    @MainActor
    func currentOrPreviousCircuit() async -> (circuit: FIACircuit, year: Int)? {
        let now = Date()
        let currentYear = Calendar.current.component(.year, from: now)
        // January / before the season: also look at the previous season.
        let localYear = min(currentYear, 2026)
        let years = [localYear, localYear - 1].filter { $0 >= 2023 }

        for year in years {
            do {
                let meetings = try await fetchCircuitSessionOptions(
                    [CircuitMeetingOption].self,
                    endpoint: "meetings",
                    filters: ["year": String(year)]
                )
                try Task.checkCancellation()
                let startedMeetings = meetings.filter { meeting in
                    guard meeting.is_cancelled != true,
                          let start = meeting.startDate,
                          start <= now else { return false }
                    // Testing must not replace the most recent Grand Prix.
                    return normalizedSessionEvent(meeting.meeting_name).contains("grandprix")
                }.sorted {
                    ($0.startDate ?? .distantPast) > ($1.startDate ?? .distantPast)
                }

                // The most recent started weekend is the ongoing GP,
                // or the previous GP between two weekends.
                for meeting in startedMeetings {
                    if let circuit = circuitForMeeting(meeting, year: year) {
                        return (circuit: circuit, year: year)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return nil }
                #if DEBUG
                print("⚠️ Circuit initial LiveTiming (\(year)): \(error)")
                #endif
                // Keep the locally available circuit if the calendar cannot load.
                return nil
            }
        }
        return nil
    }

    // ========================================================
    // MARK: - LOAD CIRCUIT COLLECTION
    // ========================================================

    @MainActor
    func loadCircuitCollection(refresh: Bool = false) async {
        do {
            let collection = try CircuitLoader.loadCollection()

            // Preserve the order stored in the JSON.
            availableCircuits = collection.circuits
            loadInfographicStatistics(for: collection.circuits)
            errorMessage = nil

            let initialCircuit: FIACircuit

            // Sans sélection mémorisée : GP en cours ou le plus récent.
            let automaticCircuit: (circuit: FIACircuit, year: Int)? = selectedCircuitID == nil
                ? CircuitFactsLoader.latestRound(in: collection.circuits).map { ($0, $0.metadata.year) } : nil
            guard !Task.isCancelled else { return }

            if let automaticCircuit {
                initialCircuit = automaticCircuit.circuit
                circuitBrowsingYear = automaticCircuit.year
                selectedCircuitID = circuitIdentifier(initialCircuit)
            } else if let selectedCircuitID,
               let existing = availableCircuits.first(where: {
                   circuitIdentifier($0) == selectedCircuitID
               }) {
                initialCircuit = existing
            } else {
                guard let first = availableCircuits.first else {
                    throw CircuitError.emptyCollection
                }

                initialCircuit = first
                selectedCircuitID = circuitIdentifier(first)
            }

            if refresh, displayedCircuitID == circuitIdentifier(initialCircuit) {
                let map = await prepareGeographicBackground(initialCircuit)
                try Task.checkCancellation()
                try installCircuitGeometry(initialCircuit)
                geographicMap = map
                geographicMapOpacity = 1
                geographicMapReveal = 1
            } else {
                await loadCircuitInitially(initialCircuit)
            }

        } catch CircuitError.fileNotFound {
            availableCircuits = []
            selectedCircuitID = nil
            displayedCircuitID = nil
            errorMessage = CircuitL10n.text("fia_circuits.json was not found.") + "\n\n"
                + CircuitL10n.text("Connect to the server to download the latest circuits.")

        } catch CircuitError.emptyCollection {
            availableCircuits = []
            selectedCircuitID = nil
            displayedCircuitID = nil
            errorMessage = CircuitL10n.text("fia_circuits.json does not contain any circuits.")

        } catch {
            availableCircuits = []
            selectedCircuitID = nil
            displayedCircuitID = nil
            errorMessage = CircuitL10n.format("Error loading the circuit list: %@", error.localizedDescription)
        }
    }

    // ========================================================
    // MARK: - INITIAL CIRCUIT LOAD
    // ========================================================

    @MainActor
    func prepareGeographicBackground(_ circuit: FIACircuit) async -> CircuitPreparedMap? {
        if let cached = await PrototypeMapServer.shared.cachedBackground(for: circuit) { return cached }
        do {
            // Keep the waiting orb on the initial/black screen until the source
            // is ready. No network or map decoding starts after track t=0.
            let map = try await PrototypeMapServer.shared.background(for: circuit)
            try Task.checkCancellation()
            prototype2DMapError = nil
            return map
        } catch is CancellationError { return nil } catch {
            prototype2DMapError = error.localizedDescription
            return nil // Offline/missing background must not hide a usable track.
        }
    }

    @MainActor
    func loadCircuitInitially(
        _ circuit: FIACircuit
    ) async {
        do {
            isFilterPopoverPresented = false

            let preparedMap = await prepareGeographicBackground(circuit)
            await Task.yield()
            try Task.checkCancellation()
            try installCircuitGeometry(circuit)

            var transaction = Transaction()
            transaction.animation = nil

            withTransaction(transaction) {
                geographicMap = preparedMap
                geographicMapOpacity = 1
                geographicMapReveal = 0
                trackDrawProgress = 0
                pitLaneDrawProgress = 0
                paddockOpacity = 0

                resetInteractiveSceneState()
                updateOverlayAnimationTargets(animated: false)
            }

            displayedCircuitID = circuitIdentifier(circuit)
            selectedCircuitID = displayedCircuitID

            await Task.yield()

            // Start the pit lane when the visible track reaches 80%.
            withAnimation(
                circuitDrawingAnimation(duration: trackAnimationDuration)
            ) {
                trackDrawProgress = 1
            }
            animateGeographicBackground(trackDuration: trackAnimationDuration)

            withAnimation(
                .easeInOut(duration: pitLaneAnimationDuration)
                    .delay(trackAnimationDuration * pitLaneStartTimeFraction)
            ) {
                pitLaneDrawProgress = 1
            }

            withAnimation(
                .easeInOut(duration: paddockAnimationDuration)
                    .delay(
                        max(
                            trackAnimationDuration,
                            trackAnimationDuration * pitLaneStartTimeFraction
                                + pitLaneAnimationDuration
                        )
                    )
            ) {
                paddockOpacity = 1
            }

        } catch CircuitError.invalidSpline {
            errorMessage = CircuitL10n.format("The B-spline data for %@ are invalid.", circuit.metadata.circuit)

        } catch {
            errorMessage = CircuitL10n.format("Error loading %@: %@", circuit.metadata.circuit, error.localizedDescription)
        }
    }

    // ========================================================
    // MARK: - USER CIRCUIT TRANSITION
    // ========================================================

    /// The menu action starts erasing at once, and the target background starts
    /// loading with it. Session requests and geometry work still wait for native dismissal.
    @MainActor
    func beginCircuitExitPreview(_ targetID: String) {
        guard targetID != displayedCircuitID, !isCircuitTransitioning,
              circuitSwitchPresentation.targetID != targetID else { return }
        circuitSwitchPresentation.targetID = targetID
        circuitSwitchPresentation.exitStartedAt = Date()
        if let target = availableCircuits.first(where: { circuitIdentifier($0) == targetID }) {
            circuitSwitchPresentation.background = Task { try await PrototypeMapServer.shared.background(for: target) }
        } else { circuitSwitchPresentation.background = nil }
        if prototype3DPresented {
            circuitSwitchWas3D = true
            if circuitSceneMode != .exitingForSwitch {
                circuit3DExitFinished = false
                circuitSceneMode = .exitingForSwitch
            }
        }
        let exitDuration = circuitSwitchWas3D ? max(circuitSwitchOldCircuitOutDuration,CircuitSceneTransition.reliefDuration) : circuitSwitchOldCircuitOutDuration
        withAnimation(.easeInOut(duration: exitDuration)) {
            trackDrawProgress = 0
            pitLaneDrawProgress = 0
            paddockOpacity = 0
            geographicMapOpacity = 0
        }
        animateAllDataOverlays(visible: false, duration: exitDuration)
    }

    @MainActor
    func cancelCircuitExitPreview() {
        guard !isCircuitTransitioning else { return }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            trackDrawProgress = 1
            pitLaneDrawProgress = 1
            geographicMapOpacity = 1
            geographicMapReveal = 1
            paddockOpacity = 1
            updateOverlayAnimationTargets(animated: false)
            if circuitSwitchWas3D { circuitSceneMode = .threeD }
            circuitSwitchWas3D = false
            circuit3DExitFinished = false
        }
        circuitSwitchPresentation.reset()
    }

    @MainActor
    func transitionToCircuit(
        _ circuit: FIACircuit
    ) async {
        let targetID = circuitIdentifier(circuit)

        guard targetID != displayedCircuitID,
              !isCircuitTransitioning else {
            if circuitSwitchPresentation.targetID == targetID {
                cancelCircuitExitPreview()
            }
            return
        }
        beginCircuitExitPreview(targetID)
        guard !Task.isCancelled else {
            cancelCircuitExitPreview()
            return
        }

        let diagnostics = CircuitPerformanceDiagnostics.shared
        diagnostics.noteTransition("CircuitSwitch", expectedDuration: 3.5)
        let setup = diagnostics.begin("CircuitSwitchSetup")
        cancelCircuitDataLoads()
        selectedCircuitSessionKey = nil
        returnToCircuitOverview(animated: false)
        activeSessionPanel = nil
        isPenaltiesPresented = false
        isCircuitTransitioning = true
        isFilterPopoverPresented = false
        isCircuitInfoPresented = false
        circuitInfoDetent = .medium
        selectedCircuitID = targetID
        diagnostics.end(setup)
        diagnostics.log("CIRCUIT_SWITCH phase=selected target=\(targetID)")

        defer {
            isCircuitTransitioning = false
            resetCircuitSceneMode()
            circuitSwitchPresentation.reset()
        }
        var installedTarget = false

        do {
            // The erase already started with the selection. Wait only for its
            // remaining visible duration, never add a delay before it starts.
            let started = circuitSwitchPresentation.exitStartedAt ?? Date()
            let exitDuration = circuitSwitchWas3D ? max(circuitSwitchOldCircuitOutDuration,CircuitSceneTransition.reliefDuration) : circuitSwitchOldCircuitOutDuration
            let remaining = max(0, exitDuration - Date().timeIntervalSince(started))
            if remaining > 0 { try await sleepForTransition(remaining) }
            // Wait for the renderer's real flat frame, rather than guessing its
            // completion from a wall-clock duration while frames may be late.
            while circuitSceneMode == .exitingForSwitch && !circuit3DExitFinished
                    && isCircuitPageVisible && scenePhase != .background {
                try await sleepForTransition(1.0/60.0)
            }
            try Task.checkCancellation()
            resetCircuitSceneMode()
            circuitSwitchPresentation.isLoading = true
            await Task.yield()
            diagnostics.log("CIRCUIT_SWITCH phase=black-loading target=\(targetID)")
            let preparedMap: CircuitPreparedMap?
            if let background = circuitSwitchPresentation.background {
                do { preparedMap = try await background.value; prototype2DMapError = nil }
                catch { preparedMap = nil; prototype2DMapError = error.localizedDescription } // The track still shows.
            } else { preparedMap = await prepareGeographicBackground(circuit) }
            await Task.yield()
            try Task.checkCancellation()
            diagnostics.log("CIRCUIT_SWITCH phase=install target=\(targetID)")
            try installCircuitGeometry(circuit)
            installedTarget = true

            var transaction = Transaction()
            transaction.animation = nil

            withTransaction(transaction) {
                geographicMap = preparedMap
                geographicMapOpacity = 1
                geographicMapReveal = 0
                trackDrawProgress = 0
                pitLaneDrawProgress = 0
                paddockOpacity = 0

                sectorProgress = 0
                straightModeProgress = 0
                controlLineProgress = 0
                cornerProgress = 0
                speedTrapProgress = 0
                overtakeProgress = 0

                resetInteractiveSceneState()
            }

            // Fade the waiting orb out over the start of the new track reveal.
            circuitSwitchPresentation.isLoading = false
            await Task.yield()

            // ----------------------------------------------------
            // PHASE 3 — Overlapping track and pit lane reveal.
            // ----------------------------------------------------

            let pitLaneDelay = circuitSwitchNewTrackDuration * pitLaneStartTimeFraction
            let drawingDuration = max(
                circuitSwitchNewTrackDuration,
                pitLaneDelay + circuitSwitchNewPitLaneDuration
            )

            diagnostics.log("CIRCUIT_SWITCH phase=new-track-in target=\(targetID)")
            withAnimation(circuitDrawingAnimation(duration: circuitSwitchNewTrackDuration)) {
                trackDrawProgress = 1
            }
            animateGeographicBackground(trackDuration: circuitSwitchNewTrackDuration)

            withAnimation(
                .easeInOut(duration: circuitSwitchNewPitLaneDuration)
                    .delay(pitLaneDelay)
            ) {
                pitLaneDrawProgress = 1
            }

            // Do not reveal the paddock or data before both paths finish.
            try await sleepForTransition(drawingDuration)

            // ----------------------------------------------------
            // Reveal the new paddock after the new paths.
            // Reveal the paddock footprint.
            // ----------------------------------------------------

            withAnimation(
                .easeInOut(
                    duration:
                        circuitSwitchNewPaddockDuration
                )
            ) {
                paddockOpacity = 1
            }

            try await sleepForTransition(
                circuitSwitchNewPaddockDuration
            )

            // ----------------------------------------------------
            // Restore the selected data on the new circuit.
            // Restore only the data filters that were still selected.
            // Corners / OT keep their lap-order progressive reveal.
            // ----------------------------------------------------

            animateAllDataOverlays(
                visible: true,
                duration: circuitSwitchDataInDuration
            )

            try await sleepForTransition(
                circuitSwitchDataInDuration
            )

            displayedCircuitID = targetID
            errorMessage = nil
            diagnostics.log("CIRCUIT_SWITCH phase=complete target=\(targetID)")

        } catch is CancellationError {
            // Keep scene identity and drawing state consistent if the page
            // disappears partway through preparing / drawing the new circuit.
            if installedTarget {
                displayedCircuitID = targetID
                selectedCircuitID = targetID
            } else { selectedCircuitID = displayedCircuitID }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                trackDrawProgress = 1
                pitLaneDrawProgress = 1
                geographicMapOpacity = 1
                geographicMapReveal = 1
                paddockOpacity = 1
                updateOverlayAnimationTargets(animated: false)
            }
            return

        } catch CircuitError.invalidSpline {
            // installCircuitGeometry validates the target before replacing the
            // current geometry, so the previous scene is still available here.
            selectedCircuitID = displayedCircuitID

            withAnimation(.easeInOut(duration: 0.35)) {
                trackDrawProgress = 1
                geographicMapReveal = 1
                geographicMapOpacity = 1
                pitLaneDrawProgress = 1
                paddockOpacity = 1
            }

            animateAllDataOverlays(
                visible: true,
                duration: 0.35
            )

            errorMessage = CircuitL10n.format("The B-spline data for %@ are invalid.", circuit.metadata.circuit)

        } catch {
            selectedCircuitID = displayedCircuitID

            withAnimation(.easeInOut(duration: 0.35)) {
                trackDrawProgress = 1
                geographicMapReveal = 1
                geographicMapOpacity = 1
                pitLaneDrawProgress = 1
                paddockOpacity = 1
            }

            animateAllDataOverlays(
                visible: true,
                duration: 0.35
            )

            errorMessage = CircuitL10n.format("Error loading %@: %@", circuit.metadata.circuit, error.localizedDescription)
        }
    }

    @MainActor
    func fetchWithRetry<T>(
        _ operation: @escaping () async throws -> T,
        maxAttempts: Int = 6
    ) async throws -> T {
        var lastError: Error?

        for attempt in 1...maxAttempts {
            do {
                return try await operation()
            } catch {
                lastError = error
                guard attempt < maxAttempts else { break }

                do {
                    try await Task.sleep(nanoseconds: 500_000_000)
                } catch {
                    throw CancellationError()
                }
            }
        }

        throw lastError ?? URLError(.unknown)
    }

    @MainActor
    func updateTeamColoursFromReplay() {
        var colours: [String: String] = [:]
        for driver in replayDrivers {
            let team = TeamNameHelper.normalized(driver.team_name ?? "")
            let colour = (driver.team_colour ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !team.isEmpty && !colour.isEmpty { colours[team] = colour }
        }
        teamColoursHex = colours
    }

    @MainActor
    func loadTeamColours(
        preferredSessionKey: Int?
    ) async {
        func fetchDrivers(sessionKey: String) async throws -> [CircuitReplayDriver] {
            try await fetchCircuitSessionOptions([CircuitReplayDriver].self, endpoint: "drivers",
                filters: ["session_key": sessionKey])
        }

        var colourMap: [String: String] = [:]

        if let preferredSessionKey {
            do {
                let drivers = try await fetchDrivers(
                    sessionKey: "\(preferredSessionKey)"
                )

                for driver in drivers {
                    let team = TeamNameHelper.normalized(driver.team_name ?? "")
                    let colour = (driver.team_colour ?? "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)

                    guard !team.isEmpty, !colour.isEmpty else { continue }
                    colourMap[team] = colour
                }

            } catch is CancellationError {
                return
            } catch {
                #if DEBUG
                print("⚠️ CircuitView selected drivers: \(error)")
                #endif
            }
        }

        guard !Task.isCancelled else { return }
        teamColoursHex = colourMap
    }

    func sleepForTransition(_ duration: Double) async throws {
        guard duration > 0 else { return }

        try await Task.sleep(
            nanoseconds:
                UInt64(
                    duration
                    * 1_000_000_000
                )
        )
    }
}
