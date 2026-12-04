// CircuitView+LiveFeed.swift — lecture en direct du CircuitView.
import SwiftUI

extension CircuitView {
    /// Retard du « direct » à l'écran : celui du flux, plus celui réglé sur la vidéo de l'utilisateur.
    var liveDelay: Double { feedDelay + liveVideoDelay }
    var feedDelay: Double { liveStatus?.delay ?? 6 }

    /// En avance sur son propre direct, l'utilisateur regarde devant : on ne le ramène pas.
    func isAtUserLive(_ target: Date, live: Date) -> Bool {
        liveVideoDelay > 0 ? abs(target.timeIntervalSince(live)) <= 2 : target >= live
    }

    var isLiveFeedActive: Bool {
        guard let liveStatus else { return false }
        return !liveStatus.finished && liveStatus.session == selectedCircuitSessionKey
    }

    /// Le flux fait foi quand il existe (une séance interrompue dépasse son horaire) ; sinon l'horaire prévu.
    func isSessionLive(_ session: CircuitSessionOption, at date: Date) -> Bool {
        if let liveStatus, liveStatus.session == session.id { return !liveStatus.finished }
        if CircuitLiveRecorder.shared.liveSession?.id == session.id { return true }
        return session.isLive(at: date)
    }

    var liveAutoSelectionID: String {
        "\(CircuitLiveRecorder.shared.liveSession?.id ?? -1)|\(availableCircuits.count)|\(circuitSessionsLoadedRequestID ?? "")|\(displayedCircuitID ?? "")|\(isCircuitTransitioning)|\(isCircuitPageVisible)"
    }

    /// Une séance en direct est sélectionnée d'office, une seule fois : l'utilisateur reste libre d'en choisir une autre.
    @MainActor
    func selectLiveSessionIfNeeded() {
        guard isCircuitPageVisible, !isCircuitTransitioning, displayedCircuitID != nil,
              let live = CircuitLiveRecorder.shared.liveSession, autoSelectedLiveSession != live.id,
              let start = live.startDate else { return }
        if circuitSessionsLoadedRequestID == circuitSessionsRequestID,
           circuitSessions.contains(where: { $0.id == live.id }) {
            autoSelectedLiveSession = live.id
            selectCircuitSession(live.id)
            return
        }
        let year = Calendar.current.component(.year, from: start)
        guard let circuit = circuitMatching(CircuitIdentityDescriptor(
            names: [live.location, live.circuit_short_name].compactMap { $0 },
            circuitKey: live.circuit_key, meetingKey: live.meeting_key, year: year), year: year) else { return }
        let id = circuitIdentifier(circuit)
        // Bon circuit : le catalogue des séances est en route. Un seul changement tenté par séance.
        guard id != selectedCircuitID || year != circuitBrowsingYear, liveCircuitSwitch != live.id else { return }
        liveCircuitSwitch = live.id
        if year != circuitBrowsingYear {
            cancelCircuitDataLoads()
            selectedCircuitSessionKey = nil
            circuitBrowsingYear = year
        }
        if id != selectedCircuitID {
            circuitSwitchTask?.cancel()
            circuitSwitchTask = Task { @MainActor in await transitionToCircuit(circuit) }
        }
    }

    private func liveSource(_ session: CircuitSessionOption, scope: CircuitDataRequestScope) -> (any CircuitLiveSource)? {
        let recorder = CircuitLiveRecorder.shared
        #if DEBUG
        let simulated = CircuitLiveSimulation.minutes != nil
        #else
        let simulated = false
        #endif
        // Fenêtre large : le serveur décide ; elle couvre l'avant-séance et les longs drapeaux rouges.
        // Passé ce délai, même une séance enregistrée est relue depuis les archives, complètes.
        guard simulated || CircuitLiveRecorder.mayBeLive(session, at: Date()) else { return nil }
        if recorder.session?.id == session.id { return CircuitLiveRecordedSource() }
        // L'app n'a pas encore repéré la séance : l'enregistrement démarre ici.
        if recorder.session == nil || simulated {
            recorder.record(session)
            return CircuitLiveRecordedSource()
        }
        // Une autre séance est enregistrée : lecture directe, sans interrompre l'enregistrement.
        return CircuitLiveHTTPSource(network: scope.network, baseURL: CircuitLiveTimingConfig.baseURL)
    }

    /// `false` : pas de flux pour cette séance, la lecture des archives prend la suite.
    @MainActor
    func runLiveSession(_ session: CircuitSessionOption, scope: CircuitDataRequestScope,
        locations: CircuitLocationService) async -> Bool {
        if let status = liveStatus, status.session == session.id, status.finished {
            await runSessionClock(session, scope: scope)
            return true
        }
        guard let source = liveSource(session, scope: scope) else { return false }
        let resumed = liveFeed.flatMap { $0.session == session.id ? $0 : nil }
        let feed = resumed ?? CircuitLiveFeed(session: session.id)
        var first: CircuitLiveReply?
        var refused = false
        for attempt in 0..<3 {
            do {
                let reply = try await source.reply(session: session.id, after: feed.cursor)
                guard reply.session_key == session.id else { break }
                first = reply
                break
            } catch CircuitLiveError.unavailable {
                refused = true
                break
            } catch {
                if Task.isCancelled { return true }
                #if DEBUG
                print("[CircuitLive] session=\(session.id) attempt \(attempt + 1): \(error)")
                #endif
                // Une reprise garde son état : la boucle principale continue d'essayer.
                if resumed != nil { break }
                do { try await Task.sleep(for: .seconds(1 << attempt)) } catch { return true }
            }
        }
        guard !Task.isCancelled, playbackRequestScope?.id == scope.id else { return true }
        // Une panne passagère ne renvoie pas aux archives, vides pendant la séance : l'enregistrement réessaie.
        let keepsTrying = source is CircuitLiveRecordedSource && !refused
        if first == nil && resumed == nil && !keepsTrying { liveFeed = nil; liveStatus = nil; return false }
        if resumed == nil {
            liveFeed = feed
            followsSessionLive = true
            isSessionPlaying = true
            playbackSpeed = 1
            hasPlaybackInteraction = false
        }
        liveStatus = CircuitLiveStatus(session: session.id, delay: feed.clock.delay ?? 6)
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in
                    await runLivePoll(session, feed: feed, first: first, source: source, scope: scope, locations: locations)
                }
                group.addTask { @MainActor in
                    await runLiveCalibration(session, feed: feed, scope: scope, locations: locations)
                }
                group.addTask { @MainActor in
                    await runLiveHistory(session, feed: feed, scope: scope, locations: locations)
                }
                await runSessionClock(session, scope: scope)
                group.cancelAll()
            }
        } onCancel: {
            scope.cancel()
        }
        return true
    }

    private func isCurrentLive(_ session: CircuitSessionOption, scope: CircuitDataRequestScope) -> Bool {
        !Task.isCancelled && selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id
    }

    /// Une seule requête à la fois, environ une par seconde ; immédiate tant qu'il reste des pages.
    @MainActor
    private func runLivePoll(_ session: CircuitSessionOption, feed: CircuitLiveFeed, first: CircuitLiveReply?,
        source: any CircuitLiveSource, scope: CircuitDataRequestScope, locations: CircuitLocationService) async {
        var pending = first
        var failures = 0
        while isCurrentLive(session, scope: scope) {
            let started = Date()
            var wait = CIRCUIT_LIVE_POLL_SECONDS
            do {
                // La première réponse d'une reprise est un rattrapage : son âge ne mesure pas le retard du flux.
                let catchUp = pending != nil || feed.cursor == 0
                let reply: CircuitLiveReply
                if let value = pending { reply = value; pending = nil }
                else { reply = try await source.reply(session: session.id, after: feed.cursor) }
                guard isCurrentLive(session, scope: scope), reply.session_key == session.id else { return }
                try await applyLiveReply(reply, receivedAt: Date(), measuresLag: !catchUp && reply.more != true,
                    session: session, feed: feed, scope: scope, locations: locations)
                failures = 0
                if reply.status == "finished", reply.more != true { finishLiveSession(session); return }
                if reply.more == true { wait = 0 }
                else if reply.status == "waiting" { wait = 5 }
            } catch CircuitLiveError.unavailable {
                // La séance a quitté le direct (archive publiée) : ce qui est chargé reste lisible.
                guard isCurrentLive(session, scope: scope) else { return }
                finishLiveSession(session)
                return
            } catch {
                guard isCurrentLive(session, scope: scope) else { return }
                failures += 1
                wait = min(10, Double(1 << min(failures, 4)) / 2)
                if case CircuitLiveError.http(429) = error { wait = 5 }
                if failures >= 4 { carReplayError = "Live connection lost" }
                #if DEBUG
                print("[CircuitLive] session=\(session.id) failure \(failures): \(error)")
                #endif
            }
            let remaining = wait - Date().timeIntervalSince(started)
            do { try await Task.sleep(for: .seconds(max(wait == 0 ? 0 : 0.2, remaining))) } catch { return }
        }
    }

    @MainActor
    private func finishLiveSession(_ session: CircuitSessionOption) {
        guard liveStatus?.session == session.id else { return }
        synchronizeReplayAnchor(at: Date())
        liveStatus?.finished = true
        followsSessionLive = false
        carDownloadComplete = true
        carReplayError = nil
        isLoadingCars = false
        isLoadingReplay = false
        refreshReplayPresentation()
    }

    @MainActor
    func applyLiveReply(_ reply: CircuitLiveReply, receivedAt: Date, measuresLag: Bool, session: CircuitSessionOption,
        feed: CircuitLiveFeed, scope: CircuitDataRequestScope, locations: CircuitLocationService) async throws {
        if reply.reset == true { feed.resetTables() }
        // Positions : converties d'abord (hors acteur principal), appliquées avec le reste.
        feed.pendingLocations += reply.location ?? []
        // Garde-fou si le calage tarde : environ une demi-heure de positions.
        if feed.pendingLocations.count > 160_000 { feed.pendingLocations.removeFirst(feed.pendingLocations.count - 160_000) }
        if let upgrade = feed.nextTransform {
            if let old = feed.transform { reprojectCarSamples(from: old, to: upgrade) }
            feed.transform = upgrade
            feed.nextTransform = nil
            feed.transformVersion += 1
        }
        var samples: [Int: [CircuitLocationSample]] = [:]
        if let transform = feed.transform, !feed.pendingLocations.isEmpty {
            let rows = feed.pendingLocations
            samples = try await locations.samples(rows, session: session.id, transform: transform)
            guard isCurrentLive(session, scope: scope) else { return }
            feed.pendingLocations = []
        }
        feed.cursor = reply.cursor

        let newestSample = samples.values.compactMap { $0.last?.time }.max().map { Date(timeIntervalSince1970: $0) }
        let edge = [reply.data_time.flatMap { AppISO8601.parse($0) }, newestSample, feed.dataEdge]
            .compactMap { $0 }.max()
        feed.dataEdge = edge
        if let edge {
            replayDataEnd = max(edge, replayDataEnd ?? edge)
            if replayDataStart == nil { replayDataStart = edge.addingTimeInterval(-1) }
        }
        mergeCarSamples(samples)
        if let edge, feed.transform != nil {
            let oldest = samples.values.compactMap { $0.first?.time }.min().map { Date(timeIntervalSince1970: $0) }
            if let from = feed.coveredEdge ?? oldest {
                registerCarRange(from: from, to: edge)
                feed.coveredEdge = edge
            }
        }

        if let drivers = reply.drivers, !drivers.isEmpty {
            replayDrivers = drivers
            updateTeamColoursFromReplay()
        }
        if let grid = reply.starting_grid, !grid.isEmpty {
            replayStartingGrid = Dictionary(grid.map { ($0.driver_number, $0.position) }, uniquingKeysWith: { _, new in new })
        }
        if let rows = reply.position { mergeReplayPositions(rows.compactMap(CircuitReplayPosition.init(wire:))) }
        if let rows = reply.intervals { mergeTimingIntervals(rows.compactMap(CircuitIntervalEvent.init(wire:))) }
        if let rows = reply.car_data { mergeTimingTelemetry(rows.compactMap(CircuitTelemetryEvent.init(wire:))) }
        if let rows = reply.laps, !rows.isEmpty {
            feed.laps.upsert(rows) { "\($0.driver_number)|\($0.lap_number)" }
            followLapTiming = CircuitLapTiming(rows: feed.laps.rows)
            lapCounterHistory = CircuitLapCounterHistory(laps: followLapTiming.laps)
            followTimingSession = session.id
            followLapsFetchedAt = receivedAt
        }
        if let rows = reply.mini_sectors {
            let events = rows.compactMap { row in
                AppISO8601.parse(row.date).map { CircuitMiniSectorEvent(row: row, time: $0.timeIntervalSince1970) }
            }
            for (driver, values) in Dictionary(grouping: events, by: { $0.row.driver_number }) {
                var merged = Dictionary((followMiniSectors[driver] ?? []).map { ($0.key, $0) }, uniquingKeysWith: { _, new in new })
                for value in values { merged[value.key] = value }
                followMiniSectors[driver] = merged.values.sorted { a, b in a.time == b.time ? a.key < b.key : a.time < b.time }
            }
        }
        // Série temporelle : chaque réponse n'apporte que les nouvelles lignes.
        if let rows = reply.session_progress, !rows.isEmpty {
            feed.progress.upsert(rows) { "\($0.phase)|\($0.date)" }
            sessionProgress = feed.progress.rows.sorted { $0.date < $1.date }
        }
        // Table complète : présente seulement quand elle change.
        if let rows = reply.stints { sessionStints = rows; stintsLoaded = true }
        if let rows = reply.tyres, !rows.isEmpty {
            feed.tyres.upsert(rows) { "\($0.driver_number)|\($0.date)" }
            sessionTyres = Dictionary(grouping: feed.tyres.rows.compactMap(CircuitTyreEvent.init(wire:))
                .sorted { $0.time < $1.time }, by: \.driver)
            nativeTyresLoaded = true
        }
        if let rows = reply.pit, !rows.isEmpty {
            feed.pits.upsert(rows) { "\($0.driver_number)|\($0.date)" }
            sessionPits = feed.pits.rows.compactMap(CircuitPitEvent.init(wire:)).sorted { $0.time < $1.time }
            pitsLoaded = true
        }
        if let rows = reply.race_control, !rows.isEmpty {
            feed.raceControl.upsert(rows) { "\($0.date)|\($0.driver_number ?? 0)|\($0.message)" }
        }
        if reply.race_control?.isEmpty == false || reply.pit?.isEmpty == false {
            let events = feed.raceControl.rows.compactMap { row in
                AppISO8601.parse(row.date).map { CircuitRaceControlEvent(time: $0.timeIntervalSince1970, wire: row) }
            }
            raceControlHistory = CircuitRaceControlHistory(events: events, countsTrackLimits: session.isRace)
                .withPitPassages(sessionPits)
            if session.isRace, replayRaceStart == nil {
                replayRaceStart = events.filter {
                    $0.wire.category == "SessionStatus"
                        && $0.wire.message.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "SESSION STARTED"
                        && $0.time >= (session.startDate?.timeIntervalSince1970 ?? 0)
                }.map { Date(timeIntervalSince1970: $0.time) }.min()
            }
        }
        let identity = "\(session.id)|\(String(describing: playbackRequestScope?.id))"
        if let rows = reply.weather, !rows.isEmpty {
            feed.weather.upsert(rows) { "\($0.kind)|\($0.date)|\($0.label ?? "")" }
            sessionWeather.configure(identity)
            sessionWeather.ingest(feed.weather.rows)
        }
        if reply.pit_detail?.isEmpty == false || reply.pit?.isEmpty == false {
            feed.pitDetails.upsert(reply.pit_detail ?? []) {
                "\($0.driver_number)|\($0.date)|\($0.kind)|\($0.lap_number ?? 0)|\($0.event_date ?? "")"
            }
            let newest = (reply.pit_detail?.map(\.date) ?? []) + (reply.pit?.map(\.date) ?? [])
            let edge = feed.dataEdge ?? newest.compactMap { AppISO8601.parse($0) }.max() ?? .now
            pitDetails.configure(identity)
            pitDetails.ingest(feed.pitDetails.rows
                + CircuitPitDetailWire.liveStatus(from: feed.pits.rows, edge: edge))
            pitDetails.message = nil
        }
        if let rows = reply.driver_status, !rows.isEmpty {
            feed.driverStatus.upsert(rows) { "\($0.driver_number)|\($0.date)" }
            var history: [Int: [CircuitDriverRetirementEvent]] = [:]
            for row in feed.driverStatus.rows {
                guard let retired = row.retired, let date = AppISO8601.parse(row.date) else { continue }
                history[row.driver_number, default: []].append(.init(time: date.timeIntervalSince1970, retired: retired))
            }
            driverRetirementScopeID = identity
            driverRetirementHistory = history.mapValues { $0.sorted { $0.time < $1.time } }
        }

        // L'horloge ne se mesure que sur les réponses courantes, pas sur le rattrapage.
        if let edge, measuresLag {
            feed.clock.observe(edge: edge.timeIntervalSince1970, receivedAt: receivedAt.timeIntervalSince1970)
            if let delay = feed.clock.delay, liveStatus?.delay != delay { liveStatus?.delay = delay }
        }
        replayLastUpdate = edge ?? replayLastUpdate
        replayError = nil
        followTimingError = nil
        carReplayError = nil
        carDownloadComplete = feed.transform != nil
        carLoadProgress = feed.transform == nil ? "Calage de la session…" : nil
        if reply.more != true, edge != nil {
            isLoadingReplay = false
            if isLoadingCars {
                isLoadingCars = false
                if !hasPlaybackInteraction {
                    playbackDate = livePlaybackDate(at: receivedAt)
                    playbackWallClock = receivedAt
                }
            }
        }
        refreshReplayPresentation()
    }

    /// Le chronométrage n'attend pas le calage ; les voitures apparaissent dès qu'il est prêt.
    @MainActor
    private func runLiveCalibration(_ session: CircuitSessionOption, feed: CircuitLiveFeed,
        scope: CircuitDataRequestScope, locations: CircuitLocationService) async {
        while isCurrentLive(session, scope: scope) {
            do {
                guard let circuit = displayedCircuit ?? selectedCircuit else { throw URLError(.resourceUnavailable) }
                for try await transform in try sessionCalibrations(session, circuit: circuit,
                    scope: scope, service: locations,
                    fallback: feed.transform == nil && feed.nextTransform == nil) {
                    guard isCurrentLive(session, scope: scope) else { return }
                    feed.nextTransform = transform
                }
                return
            } catch {
                if Task.isCancelled { return }
                #if DEBUG
                print("[CircuitLive] calibration session=\(session.id): \(error)")
                #endif
                // En début d'EL1, le serveur n'a pas encore assez de roulage.
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    /// Remonte la séance minute par minute pour pouvoir revenir en arrière après une arrivée tardive.
    @MainActor
    private func runLiveHistory(_ session: CircuitSessionOption, feed: CircuitLiveFeed,
        scope: CircuitDataRequestScope, locations: CircuitLocationService) async {
        guard let start = session.startDate else { return }
        let floor = start.addingTimeInterval(-300)
        var retry: Double = 5
        while isCurrentLive(session, scope: scope) {
            guard let transform = feed.transform, let edge = feed.coveredEdge,
                  let window = CircuitLiveHistory.nextWindow(loaded: carLoadedRanges, floor: floor, edge: edge) else {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                continue
            }
            let version = feed.transformVersion
            do {
                var covered = DateInterval(start: window.start.addingTimeInterval(-1), end: window.end)
                let values: [Int: [CircuitLocationSample]]
                let recorded = await CircuitLiveRecorder.shared.recordedLocations(session: session.id, window: window)
                if let recorded {
                    covered = recorded.covered
                    values = try await locations.samples(recorded.rows, session: session.id, transform: transform)
                } else {
                    values = try await locations.fetch(session: session.id, driver: nil,
                        after: covered.start, before: window.end.addingTimeInterval(0.001),
                        transform: transform, baseURL: CircuitLiveTimingConfig.baseURL)
                }
                guard isCurrentLive(session, scope: scope) else { return }
                if version == feed.transformVersion {
                    mergeCarSamples(values)
                    registerCarRange(from: covered.start, to: covered.end)
                }
                retry = 5
                try await Task.sleep(for: .milliseconds(recorded == nil ? 250 : 30))
            } catch {
                if Task.isCancelled { return }
                do { try await Task.sleep(for: .seconds(retry)) } catch { return }
                retry = min(retry * 2, 60)
            }
        }
    }
}
