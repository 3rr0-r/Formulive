// CircuitView+PlaybackFeeds.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

extension CircuitView {
    @MainActor
    func runSessionPlayback() async {
        guard !Task.isCancelled else { return }
        cancelPlaybackLoads()
        guard let session = selectedCircuitSession, let start = session.startDate else {
            returnToCircuitOverview(animated: false)
            followTimingSession = nil
            followLapsFetchedAt = nil
            followLapTiming = CircuitLapTiming(laps: [], sectors: [])
            followMiniSectors = [:]
            sessionIntervals = [:]
            raceControlHistory = CircuitRaceControlHistory(events: []); raceControlState = CircuitRaceControlState()
            lapCounterHistory = CircuitLapCounterHistory(laps: []); penaltiesUnread = false; lastPenaltyID = nil; isPenaltiesPresented = false
            sessionProgress = []; sessionTyres = [:]; nativeTyresLoaded = false; isDriverTelemetryPresented = false
            sessionStints = []; sessionPits = []; sessionTelemetry = [:]
            stintsLoaded = false; pitsLoaded = false
            playbackSessionIdentity = nil
            playbackSourceSessionIdentity = nil
            historicalProgress.reset()
            carSamples = [:]; replayDataStart = nil; replayDataEnd = nil; replayScrubRange = nil
            carReplayError = nil; carLoadProgress = nil
            carLoadedRanges = []; carLoadedMinuteIndices = []; carDownloadComplete = false
            isLoadingCars = false; hasPlaybackInteraction = false
            activeSessionPanel = nil
            isSpeedEditorOpen = false
            playbackSpeed = 1
            playbackDate = nil
            replayDrivers = []
            replayPositions = [:]
            replayStartingGrid = [:]
            replayRaceStart = nil
            replayStandings = []; replayMapPositions = [:]; driverFollowStandings = []
            replayError = nil
            replayLastUpdate = nil
            isLoadingReplay = false
            isScrubbingSession = false
            isSessionPlaying = false
            followsSessionLive = false
            return
        }
        let resumesBufferedSession = playbackSessionIdentity == session.id
            && !carSamples.isEmpty && !replayDrivers.isEmpty
            && replayDataEnd != nil && replayError == nil && carReplayError == nil
        // Retry keeps the current cursor and the open panel. A different
        // session resets all cached positions and playback state.
        if playbackSessionIdentity != session.id {
            returnToCircuitOverview(animated: false)
            followTimingSession = nil
            followLapsFetchedAt = nil
            followLapTiming = CircuitLapTiming(laps: [], sectors: [])
            followMiniSectors = [:]
            sessionIntervals = [:]
            raceControlHistory = CircuitRaceControlHistory(events: []); raceControlState = CircuitRaceControlState()
            lapCounterHistory = CircuitLapCounterHistory(laps: []); penaltiesUnread = false; lastPenaltyID = nil; isPenaltiesPresented = false
            sessionProgress = []; sessionTyres = [:]; nativeTyresLoaded = false; isDriverTelemetryPresented = false
            sessionStints = []; sessionPits = []; sessionTelemetry = [:]
            stintsLoaded = false; pitsLoaded = false
            playbackSessionIdentity = session.id
            historicalProgress.reset()
            carSamples = [:]; replayDataStart = nil; replayDataEnd = nil; replayScrubRange = nil
            carReplayError = nil; carLoadProgress = nil
            carLoadedRanges = []; carLoadedMinuteIndices = []; carDownloadComplete = false
            isLoadingCars = true; hasPlaybackInteraction = false
            activeSessionPanel = nil
            isSpeedEditorOpen = false
            playbackSpeed = 1
            replayDrivers = []
            replayPositions = [:]
            replayStartingGrid = [:]
            replayRaceStart = nil
            replayStandings = []; replayMapPositions = [:]; driverFollowStandings = []
            replayError = nil
            replayLastUpdate = nil
            isLoadingReplay = false
            isScrubbingSession = false
            resumeAfterScrubbing = false
            playbackWallClock = Date()
            followsSessionLive = session.isLive(at: playbackWallClock)
            isSessionPlaying = true
            playbackDate = followsSessionLive
                ? availableSessionEnd(session, at: playbackWallClock) : start
        }

        if playbackSourceSessionIdentity != session.id {
            playbackSourceSessionIdentity = session.id
            playbackSourceSelection = UUID()
        }
        let scope = CircuitDataRequestScope()
        playbackRequestScope = scope
        await CircuitLocalHTTP.shared.beginSession(network: scope.network, session: session.id,
            selection: playbackSourceSelection)
        guard !Task.isCancelled, playbackRequestScope?.id == scope.id else {
            scope.cancel()
            await CircuitLocalHTTP.shared.endSession(network: scope.network)
            return
        }
        let timingService = CircuitFollowTimingService(network: scope.network)
        let locations = CircuitLocationService(network: scope.network)
        defer {
            scope.cancel()
            Task { await CircuitLocalHTTP.shared.endSession(network: scope.network) }
            if playbackRequestScope?.id == scope.id { playbackRequestScope = nil }
        }
        var archiveRetryDelay: Double = 10
        while !resumesBufferedSession {
            do {
                try await loadInitialPlayback(session, scope: scope, timing: timingService, locations: locations)
                break
            } catch {
                guard !Task.isCancelled, playbackRequestScope?.id == scope.id else { return }
                if await CircuitLocalHTTP.shared.needsSourceRestart(network: scope.network) {
                    restartPlaybackAfterSourceChange(scope: scope)
                    return
                }
                carReplayError = error.localizedDescription
                replayError = error.localizedDescription
                isLoadingCars = false
                if !CircuitDataPolicy.allowsOpenF1Fallback {
                    // Retry source availability, not missing local calibration.
                    guard let routing = error as? CircuitSourceRoutingError,
                          case .archivesOnly = routing else { return }
                    #if DEBUG
                    print("Circuit initial data: archives unavailable; retry in \(Int(archiveRetryDelay)) s")
                    #endif
                    do { try await Task.sleep(for: .seconds(archiveRetryDelay)) } catch { return }
                    guard !Task.isCancelled, playbackRequestScope?.id == scope.id else { return }
                    archiveRetryDelay = min(archiveRetryDelay * 2, CIRCUIT_METADATA_RETRY_MAX_SECONDS)
                    continue
                }
                break
            }
        }
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in
                    await runSessionPositionFeed(session, scope: scope, service: timingService)
                }
                group.addTask { @MainActor in
                    await runSessionLocationFeed(session, scope: scope, service: locations)
                }
                group.addTask { @MainActor in
                    await runSessionTimingFeed(session, scope: scope, service: timingService)
                }
                await runSessionClock(session, scope: scope)
                group.cancelAll()
            }
        } onCancel: {
            // Cancellation reaches the HTTP requests immediately, including a
            // slow response; it does not wait for the next 200 ms clock tick.
            scope.cancel()
        }
    }

    @MainActor
    func restartPlaybackAfterSourceChange(scope: CircuitDataRequestScope) {
        guard playbackRequestScope?.id == scope.id else { return }
        scope.cancel()
        playbackSessionIdentity = nil
        // Clear all mutable session data before any OpenF1 response is accepted.
        carSamples = [:]; carLoadedRanges = []; carLoadedMinuteIndices = []
        replayDataStart = nil; replayDataEnd = nil; replayScrubRange = nil
        replayDrivers = []; replayPositions = [:]; replayStartingGrid = [:]
        teamColoursHex = [:]
        replayStandings = []; replayMapPositions = [:]; driverFollowStandings = []; sessionIntervals = [:]; sessionTelemetry = [:]
        raceControlHistory = CircuitRaceControlHistory(events: []); raceControlState = CircuitRaceControlState()
            lapCounterHistory = CircuitLapCounterHistory(laps: []); penaltiesUnread = false; lastPenaltyID = nil; isPenaltiesPresented = false
        sessionProgress = []; sessionTyres = [:]; nativeTyresLoaded = false; isDriverTelemetryPresented = false
        sessionStints = []; sessionPits = []; replayRaceStart = nil
        stintsLoaded = false; pitsLoaded = false
        followLapTiming = CircuitLapTiming(laps: [], sectors: [])
        followMiniSectors = [:]
        followTimingSession = nil; followLapsFetchedAt = nil; replayLastUpdate = nil
        carDownloadComplete = false; carLoadProgress = nil
        isLoadingCars = true
        replayRetryGeneration += 1
    }

    @MainActor
    func loadInitialPlayback(_ session: CircuitSessionOption, scope: CircuitDataRequestScope,
        timing: CircuitFollowTimingService, locations: CircuitLocationService) async throws {
        guard let start = session.startDate, let circuit = displayedCircuit ?? selectedCircuit else { return }
        let base = CircuitOpenF1Config.baseURL
        let token = CircuitOpenF1Config.accessToken
        let race = ["race", "sprint"].contains(session.session_name.lowercased())
        replayDrivers = try await timing.drivers(session: session.id, baseURL: base, token: token)
        updateTeamColoursFromReplay()
        try Task.checkCancellation()
        guard playbackRequestScope?.id == scope.id else { throw CancellationError() }
        if race {
            do {
                let grid = try await timing.startingGrid(session: session.id, baseURL: base, token: token)
                replayStartingGrid = Dictionary(grid.map { ($0.driver_number, $0.position) },
                    uniquingKeysWith: { _, new in new })
                replayRaceStart = try await timing.raceStart(session: session.id,
                    notBefore: start, baseURL: base, token: token)
            } catch {
                if await CircuitLocalHTTP.shared.needsSourceRestart(network: scope.network) { throw error }
                try Task.checkCancellation()
                replayError = error.localizedDescription
            }
            refreshReplayPresentation()
        }
        let calibration = try CircuitCalibrationLibrary.nearest(circuit: circuit,
            year: circuitBrowsingYear, circuitKey: session.circuit_key)
        guard let transform = calibration.transform else {
            throw CircuitLocationError.message("Calibration transform unavailable.")
        }
        // Historical playback always begins with minute zero; live keeps its
        // active minute. No lap history, tail probe or telemetry delays this.
        let now = Date()
        let index = session.isLive(at: now) ? max(0, Int(now.timeIntervalSince(start) / 60)) : 0
        let opening = start.addingTimeInterval(Double(index) * 60)
        let end = min(opening.addingTimeInterval(60), now)
        guard end > opening else { return }
        let samples = try await locations.fetch(session: session.id, driver: nil,
            after: opening.addingTimeInterval(-1), before: end.addingTimeInterval(0.001),
            transform: transform, baseURL: base, token: token)
        try Task.checkCancellation()
        guard playbackRequestScope?.id == scope.id else { throw CancellationError() }
        mergeCarSamples(samples)
        registerCarRange(from: opening.addingTimeInterval(-1), to: end)
        if end >= opening.addingTimeInterval(60) { carLoadedMinuteIndices.insert(index) }
        finishInitialCarLoadIfReady(at: Date())
        do {
            sessionProgress = try await timing.progress(session: session.id, baseURL: base) ?? []
            try Task.checkCancellation()
            guard playbackRequestScope?.id == scope.id else { throw CancellationError() }
        } catch {
            if await CircuitLocalHTTP.shared.needsSourceRestart(network: scope.network) { throw error }
            try Task.checkCancellation()
        }
        // Starting order and gaps are available before the background histories.
        let positions = try await timing.positions(session: session.id,
            after: opening.addingTimeInterval(-60), before: end, baseURL: base, token: token)
        mergeReplayPositions(positions)
        replayLastUpdate = end
        if race {
            do {
                let gaps = try await timing.intervals(session: session.id,
                    after: opening.addingTimeInterval(-60), before: end, baseURL: base, token: token)
                mergeTimingIntervals(gaps)
                if let tyres = try await timing.tyres(session: session.id, baseURL: base) {
                    try Task.checkCancellation()
                    guard playbackRequestScope?.id == scope.id else { throw CancellationError() }
                    sessionTyres = Dictionary(grouping: tyres, by: \.driver)
                    nativeTyresLoaded = true
                }
                sessionStints = try await timing.stints(session: session.id, baseURL: base, token: token)
                stintsLoaded = true
            } catch {
                if await CircuitLocalHTTP.shared.needsSourceRestart(network: scope.network) { throw error }
                try Task.checkCancellation()
                followTimingError = error.localizedDescription
            }
        }
        try Task.checkCancellation()
        guard playbackRequestScope?.id == scope.id else { throw CancellationError() }
        isLoadingReplay = false
        refreshReplayPresentation()
    }

    @MainActor
    func runSessionClock(_ session: CircuitSessionOption, scope: CircuitDataRequestScope) async {
        // The scene interpolates from a stable (cursor, wall-clock) pair.
        // Publishing this pair at 5 Hz invalidates the large viewport closure.
        // Only visible time-dependent panels need periodic UI publications.
        while !Task.isCancelled && selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id {
            if await CircuitLocalHTTP.shared.needsSourceRestart(network: scope.network) {
                guard !Task.isCancelled, playbackRequestScope?.id == scope.id else { return }
                restartPlaybackAfterSourceChange(scope: scope)
                return
            }
            let playbackTick = CircuitPerformanceDiagnostics.shared.begin("PlaybackTick")
            let now = Date()
            // The media rail now owns its own timeline: opening it must not
            // restart periodic state publications in the whole viewport.
            let publishesTime = isCircuitInfoPresented || followedDriverNumber != nil
            if !isScrubbingSession, !isLoadingCars, let end = replayDataEnd {
                if followsSessionLive {
                    let ended = !session.isLive(at: now)
                    if publishesTime || ended {
                        publishReplayAnchor(livePlaybackDate(at: now) ?? end, at: now)
                    }
                    if ended {
                        followsSessionLive = false
                    }
                } else if isSessionPlaying {
                    let next = visiblePlaybackDate(at: now) ?? replayDataStart ?? now
                    let bufferedEnd = playbackDate.flatMap { bufferedPlaybackEnd(from: $0) }
                    let reachesBuffer = bufferedEnd.map { next >= $0 } ?? true
                    // Reanchor at a buffer boundary so waiting wall time is
                    // not replayed as a jump when the next block arrives.
                    if publishesTime || next >= end || reachesBuffer {
                        publishReplayAnchor(min(next, end), at: now)
                    }
                    if next >= end {
                        if session.isLive(at: now) {
                            followsSessionLive = true
                            playbackSpeed = 1
                        }
                        else if carDownloadComplete { isSessionPlaying = false }
                    }
                }
            }
            refreshReplayPresentation(force: false)
            CircuitPerformanceDiagnostics.shared.end(playbackTick)
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
        }
    }

    func publishReplayAnchor(_ cursor: Date, at wall: Date) {
        if playbackDate != cursor { playbackDate = cursor }
        if playbackWallClock != wall { playbackWallClock = wall }
    }

    /// Commit once for a lifecycle/control event. The normal overview frames
    /// advance through CircuitSceneReplay.timestamp(at:), not through @State.
    func synchronizeReplayAnchor(at wall: Date) {
        guard let cursor = visiblePlaybackDate(at: wall) else { return }
        publishReplayAnchor(cursor, at: wall)
    }

    @MainActor
    func runSessionPositionFeed(_ session: CircuitSessionOption, scope: CircuitDataRequestScope,
        service: CircuitFollowTimingService) async {
        guard !Task.isCancelled, playbackRequestScope?.id == scope.id else { return }
        let followTimingService = service
        isLoadingReplay = true
        replayError = nil
        var fetchedDrivers = !replayDrivers.isEmpty
        var loadedHistory = replayLastUpdate != nil
        var attemptedGrid = !replayStartingGrid.isEmpty
        var lastGridCheck = Date.distantPast
        var checkedRaceStart = replayRaceStart != nil
        var lastRaceStartCheck = Date.distantPast
        let race = ["race", "sprint"].contains(session.session_name.lowercased())
        while !Task.isCancelled && selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id {
            do {
                if !fetchedDrivers {
                    let drivers = try await followTimingService.drivers(session: session.id,
                        baseURL: CircuitOpenF1Config.baseURL, token: CircuitOpenF1Config.accessToken)
                    try Task.checkCancellation()
                    guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                    replayDrivers = drivers
                    fetchedDrivers = !drivers.isEmpty
                }
                let now = Date()
                if race && !attemptedGrid && now.timeIntervalSince(lastGridCheck) >= 5 {
                    // Load the official grid first: neither garage movement nor
                    // pre-start position messages define the starting order.
                    do {
                        let grid = try await followTimingService.startingGrid(session: session.id,
                            baseURL: CircuitOpenF1Config.baseURL, token: CircuitOpenF1Config.accessToken)
                        try Task.checkCancellation()
                        guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                        replayStartingGrid = Dictionary(grid.map { ($0.driver_number, $0.position) },
                            uniquingKeysWith: { _, new in new })
                        attemptedGrid = true // Local starting_grid may be empty; do not poll it forever.
                        refreshReplayPresentation()
                    } catch {
                        if Task.isCancelled || playbackRequestScope?.id != scope.id { return }
                        // Grid is optional; the position feed continues normally.
                    }
                    lastGridCheck = now
                }
                if race && (!checkedRaceStart || (replayRaceStart == nil && session.isLive(at: now))),
                   now.timeIntervalSince(lastRaceStartCheck) >= 5 {
                    do {
                        let start = try await followTimingService.raceStart(session: session.id,
                            notBefore: session.startDate, baseURL: CircuitOpenF1Config.baseURL,
                            token: CircuitOpenF1Config.accessToken)
                        try Task.checkCancellation()
                        guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                        replayRaceStart = start
                        checkedRaceStart = true
                        refreshReplayPresentation()
                    } catch {
                        if Task.isCancelled || playbackRequestScope?.id != scope.id { return }
                        // Recorded lap timing can also establish that racing
                        // has started; failed status queries are retried later.
                    }
                    lastRaceStartCheck = now
                }
                // Include the pre-session initial positions and delayed final
                // messages. A missing initial feed is retried rather than fatal.
                let after = loadedHistory ? replayLastUpdate?.addingTimeInterval(-2)
                    : session.startDate?.addingTimeInterval(-60)
                let final = min(now, (session.endDate ?? now).addingTimeInterval(30))
                let upper = min(final, (replayLastUpdate ?? session.startDate ?? now).addingTimeInterval(180))
                let updates = try await followTimingService.positions(session: session.id,
                    after: after, before: upper,
                    baseURL: CircuitOpenF1Config.baseURL, token: CircuitOpenF1Config.accessToken)
                try Task.checkCancellation()
                guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                mergeReplayPositions(updates)
                loadedHistory = loadedHistory || !updates.isEmpty
                replayLastUpdate = upper
                replayError = nil
                isLoadingReplay = false
                refreshReplayPresentation()
                if upper < final { await Task.yield(); continue }
                if now >= (session.endDate ?? now).addingTimeInterval(30), loadedHistory,
                   !race || (attemptedGrid && checkedRaceStart) { return }
                try await Task.sleep(for: .seconds(5))
            } catch {
                guard !Task.isCancelled, selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                replayError = "Standings: \(error.localizedDescription)"
                isLoadingReplay = false
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }



}
