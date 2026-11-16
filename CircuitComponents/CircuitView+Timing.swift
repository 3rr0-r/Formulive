// CircuitView+Timing.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

extension CircuitView {
    @MainActor
    func runSessionRaceControlFeed(_ session: CircuitSessionOption,
        scope: CircuitDataRequestScope, service: CircuitFollowTimingService) async {
        var checked = false
        while !Task.isCancelled && selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id {
            let stillArriving = Date() < (session.endDate ?? Date()).addingTimeInterval(30)
            if !checked || stillArriving {
                do {
                    let history = try await service.raceControl(session: session.id,
                        baseURL: CircuitOpenF1Config.baseURL, token: CircuitOpenF1Config.accessToken,
                        countsTrackLimits: ["race", "sprint"].contains(session.session_name.lowercased()))
                    try Task.checkCancellation()
                    guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                    raceControlHistory = history.withPitPassages(sessionPits)
                    checked = true
                    refreshRaceControlState()
                } catch {
                    if Task.isCancelled || playbackRequestScope?.id != scope.id { return }
                }
            }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
        }
    }

    @MainActor
    func runSessionTimingFeed(_ session: CircuitSessionOption, scope: CircuitDataRequestScope,
        service: CircuitFollowTimingService) async {
        guard !Task.isCancelled, playbackRequestScope?.id == scope.id else { return }
        let followTimingService = service
        // Timing belongs to the session, not to the currently followed driver.
        // It feeds the sheet and the three follow bubbles through the same cursor.
        followTimingError = nil
        var lastLapsFetch = Date.distantPast
        var miniFetchedAt: [Int: Date] = [:]
        var miniFinalDrivers: Set<Int> = []
        var lastStintsFetch = Date.distantPast
        var lastPitsFetch = Date.distantPast
        var lastIntervalsFetch = Date.distantPast
        var telemetryFetchedAt: [Int: Date] = [:]
        let controlTask = Task {
            await runSessionRaceControlFeed(session, scope: scope, service: service)
        }
        defer { controlTask.cancel() }
        var lastProgressFetch = Date.distantPast
        var progressChecked = !sessionProgress.isEmpty
        var lastTyresFetch = Date.distantPast
        var nativeTyresChecked = nativeTyresLoaded
        var lastIntervalMinute: Int?
        var timingErrors: [String: String] = [:]
        var loadedIntervalMinutes: Set<Int> = []
        var loadedTelemetryMinutes: [Int: Set<Int>] = [:]
        let baseURL = CircuitOpenF1Config.baseURL
        let token = CircuitOpenF1Config.accessToken
        let origin = session.startDate ?? Date()
        let race = ["race", "sprint"].contains(session.session_name.lowercased())
        while !Task.isCancelled && selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id {
            let now = Date()
            let stillArriving = now < (session.endDate ?? now).addingTimeInterval(30)
            let finalDate = (session.endDate ?? now).addingTimeInterval(30)
            if !progressChecked || (stillArriving && now.timeIntervalSince(lastProgressFetch) >= 15) {
                do {
                    let values = try await service.progress(session: session.id, baseURL: baseURL)
                    try Task.checkCancellation()
                    guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                    sessionProgress = values ?? []
                    progressChecked = true
                } catch {
                    if Task.isCancelled || playbackRequestScope?.id != scope.id { return }
                }
                lastProgressFetch = now
            }
            if let driver = followedDriverNumber,
               (!miniFinalDrivers.contains(driver) || stillArriving),
               now.timeIntervalSince(miniFetchedAt[driver] ?? .distantPast) >= (stillArriving ? 1 : 5) {
                do {
                    let existing = followMiniSectors[driver] ?? []
                    let after = existing.last.map { Date(timeIntervalSince1970: $0.time - 1) }
                    if let values = try await service.miniSectors(session: session.id, driver: driver,
                        after: after, baseURL: baseURL) {
                        try Task.checkCancellation()
                        guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                        var merged = Dictionary(existing.map { ($0.key, $0) }, uniquingKeysWith: { _, new in new })
                        for value in values { merged[value.key] = value }
                        followMiniSectors[driver] = merged.values.sorted { a, b in
                            a.time == b.time ? a.key < b.key : a.time < b.time
                        }
                        if !stillArriving { miniFinalDrivers.insert(driver) }
                    }
                } catch {
                    if Task.isCancelled || playbackRequestScope?.id != scope.id { return }
                }
                miniFetchedAt[driver] = now
            }
            let lapRefreshSeconds: TimeInterval = followedDriverNumber == nil ? 15 : 5
            let needsFinalLaps = !stillArriving && (followLapsFetchedAt ?? .distantPast) < finalDate
            if (followTimingSession != session.id || needsFinalLaps
                || timingErrors["laps"] != nil
                || (stillArriving && now.timeIntervalSince(lastLapsFetch) >= lapRefreshSeconds))
                && now.timeIntervalSince(lastLapsFetch) >= 5 {
                do {
                    let timing = try await followTimingService.laps(session: session.id, baseURL: baseURL, token: token)
                    try Task.checkCancellation()
                    guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                    followLapTiming = timing
                    lapCounterHistory = CircuitLapCounterHistory(laps: timing.laps)
                    followTimingSession = session.id
                    followLapsFetchedAt = Date()
                    timingErrors["laps"] = nil
                } catch {
                    if Task.isCancelled || playbackRequestScope?.id != scope.id { return }
                    timingErrors["laps"] = "Laps: \(error.localizedDescription)"
                }
                lastLapsFetch = now
            }
            if let cursor = visiblePlaybackDate(at: Date()) {
                let index = Int(floor(cursor.timeIntervalSince(origin) / 60))
                let nearLive = stillArriving && abs(Date().timeIntervalSince(cursor)) < 90
                if race && (!loadedIntervalMinutes.contains(index) || nearLive)
                    && (lastIntervalMinute != index || now.timeIntervalSince(lastIntervalsFetch) >= 5) {
                    do {
                        let start = origin.addingTimeInterval(Double(index) * 60 - 60)
                        // Download the active minute and its successor in one
                        // small request; the preceding minute supplies the gaps.
                        let end = min(origin.addingTimeInterval(Double(index + 2) * 60), Date())
                        if end >= start {
                            let updates = try await followTimingService.intervals(session: session.id,
                                after: start, before: end, baseURL: baseURL, token: token)
                            try Task.checkCancellation()
                            guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                            mergeTimingIntervals(updates)
                            timingErrors["intervals"] = nil
                            for minute in index...(index + 1) {
                                if origin.addingTimeInterval(Double(minute + 1) * 60) <= end {
                                    loadedIntervalMinutes.insert(minute)
                                }
                            }
                        }
                    } catch {
                        if Task.isCancelled || playbackRequestScope?.id != scope.id { return }
                        timingErrors["intervals"] = "Gaps: \(error.localizedDescription)"
                    }
                    lastIntervalsFetch = now
                    lastIntervalMinute = index
                }
                // Fetch only the followed driver unless the standings' More column needs everyone.
                let showAllTelemetry = isCircuitInfoPresented && standingsColumn == .more
                let requestedDrivers = showAllTelemetry ? replayDrivers.map(\.driver_number)
                    : (isFollowCardExpanded && isDriverTelemetryPresented ? followedDriverNumber.map { [$0] } ?? [] : [])
                for driver in requestedDrivers.sorted() {
                    guard (!loadedTelemetryMinutes[driver, default: []].contains(index) || nearLive),
                          now.timeIntervalSince(telemetryFetchedAt[driver] ?? .distantPast) >= 1 else { continue }
                    do {
                        let start = origin.addingTimeInterval(Double(index) * 60 - 2)
                        let end = min(origin.addingTimeInterval(Double(index + 1) * 60 + 1), Date())
                        if end > start {
                            let updates = try await followTimingService.telemetry(session: session.id,
                                driver: driver, after: start, before: end, baseURL: baseURL, token: token)
                            try Task.checkCancellation()
                            guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                            mergeTimingTelemetry(updates)
                            timingErrors["telemetry"] = nil
                            if origin.addingTimeInterval(Double(index + 1) * 60) <= end {
                                loadedTelemetryMinutes[driver, default: []].insert(index)
                            }
                        }
                    } catch {
                        if Task.isCancelled || playbackRequestScope?.id != scope.id { return }
                        timingErrors["telemetry"] = "Telemetry: \(error.localizedDescription)"
                    }
                    telemetryFetchedAt[driver] = now
                }
            }
            if (!nativeTyresChecked || (stillArriving && now.timeIntervalSince(lastTyresFetch) >= 15)
                || timingErrors["tyres"] != nil) && now.timeIntervalSince(lastTyresFetch) >= 5 {
                do {
                    if let values = try await followTimingService.tyres(session: session.id, baseURL: baseURL) {
                        try Task.checkCancellation()
                        guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                        sessionTyres = Dictionary(grouping: values, by: \.driver)
                        nativeTyresLoaded = true
                    }
                    nativeTyresChecked = true
                    timingErrors["tyres"] = nil
                } catch {
                    if Task.isCancelled || playbackRequestScope?.id != scope.id { return }
                    timingErrors["tyres"] = "Tyres: \(error.localizedDescription)"
                }
                lastTyresFetch = now
            }
            if (!nativeTyresLoaded || ["race", "sprint"].contains(session.session_name.lowercased())) && (!stintsLoaded || (stillArriving && now.timeIntervalSince(lastStintsFetch) >= 30)
                || timingErrors["stints"] != nil || (!stillArriving && lastStintsFetch < finalDate))
                && now.timeIntervalSince(lastStintsFetch) >= 5 {
                do {
                    let values = try await followTimingService.stints(session: session.id, baseURL: baseURL, token: token)
                    try Task.checkCancellation()
                    guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                    sessionStints = values; stintsLoaded = true
                    timingErrors["stints"] = nil
                } catch {
                    if Task.isCancelled || playbackRequestScope?.id != scope.id { return }
                    timingErrors["stints"] = "Tyres: \(error.localizedDescription)"
                }
                lastStintsFetch = now
            }
            if (!pitsLoaded || (stillArriving && now.timeIntervalSince(lastPitsFetch) >= 30)
                || timingErrors["pits"] != nil || (!stillArriving && lastPitsFetch < finalDate))
                && now.timeIntervalSince(lastPitsFetch) >= 5 {
                do {
                    let values = try await followTimingService.pits(session: session.id, baseURL: baseURL, token: token)
                    try Task.checkCancellation()
                    guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                    sessionPits = values; pitsLoaded = true
                    raceControlHistory = raceControlHistory.withPitPassages(values)
                    refreshRaceControlState()
                    timingErrors["pits"] = nil
                } catch {
                    if Task.isCancelled || playbackRequestScope?.id != scope.id { return }
                    timingErrors["pits"] = "Pit stops: \(error.localizedDescription)"
                }
                lastPitsFetch = now
            }
            guard !Task.isCancelled, playbackRequestScope?.id == scope.id else { return }
            followTimingError = timingErrors.isEmpty ? nil : timingErrors.keys.sorted()
                .compactMap { timingErrors[$0] }.joined(separator: " · ")
            refreshReplayPresentation()
            do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
        }
    }

    func mergeTimingIntervals(_ updates: [CircuitIntervalEvent]) {
        let performanceSpan = CircuitPerformanceDiagnostics.shared.begin("IntervalsMerge")
        defer { CircuitPerformanceDiagnostics.shared.end(performanceSpan) }
        for (driver, values) in Dictionary(grouping: updates, by: \.driver) {
            var merged = Dictionary((sessionIntervals[driver] ?? []).map { ($0.time, $0) }, uniquingKeysWith: { _, new in new })
            for value in values { merged[value.time] = value }
            sessionIntervals[driver] = merged.values.sorted { $0.time < $1.time }
        }
    }

    func mergeTimingTelemetry(_ updates: [CircuitTelemetryEvent]) {
        let performanceSpan = CircuitPerformanceDiagnostics.shared.begin("TelemetryMerge")
        defer { CircuitPerformanceDiagnostics.shared.end(performanceSpan) }
        for (driver, values) in Dictionary(grouping: updates, by: \.driver) {
            var merged = Dictionary((sessionTelemetry[driver] ?? []).map { ($0.time, $0) }, uniquingKeysWith: { _, new in new })
            for value in values { merged[value.time] = value }
            sessionTelemetry[driver] = merged.values.sorted { $0.time < $1.time }
        }
    }

    func timingSample<T>(in samples: [T], at time: TimeInterval,
        timestamp: (T) -> TimeInterval) -> T? {
        var lower = 0, upper = samples.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if timestamp(samples[middle]) <= time { lower = middle + 1 } else { upper = middle }
        }
        return lower > 0 ? samples[lower - 1] : nil
    }

    func intervalAtCursor(for driver: Int, time: TimeInterval) -> CircuitIntervalEvent? {
        guard let value = timingSample(in: sessionIntervals[driver] ?? [], at: time, timestamp: { $0.time }),
              time - value.time <= 30 else { return nil }
        return value
    }

    func neighboursOnTrack(of driver: Int, at time: TimeInterval)
        -> (behind: CircuitReplayStanding?, ahead: CircuitReplayStanding?)? {
        guard let projector = trackGapProjector,
              let own = CircuitCarInterpolator.point(in: carSamples[driver] ?? [], at: time) else { return nil }
        let ownProgress = projector.progress(own)
        let direction = trackTravelDirection(of: driver, at: time, projector: projector) ?? 1
        let candidates: [(row: CircuitReplayStanding, delta: Double)] = driverFollowStandings.compactMap { row in
            guard row.driverNumber != driver,
                  let point = CircuitCarInterpolator.point(in: carSamples[row.driverNumber] ?? [], at: time) else { return nil }
            let delta = ((projector.progress(point) - ownProgress) * direction + 1).truncatingRemainder(dividingBy: 1)
            return (row: row, delta: delta)
        }
        guard !candidates.isEmpty else { return nil }
        let ahead = candidates.min { $0.delta < $1.delta }?.row
        let behind = candidates.max { $0.delta < $1.delta }?.row
        return (behind: behind, ahead: ahead)
    }

    func trackTravelDirection(of driver: Int, at time: TimeInterval,
        projector: CircuitTrackProgressProjector) -> Double? {
        guard let current = CircuitCarInterpolator.point(in: carSamples[driver] ?? [], at: time),
              let previous = CircuitCarInterpolator.point(in: carSamples[driver] ?? [], at: time - 1) else { return nil }
        let delta = (projector.progress(current) - projector.progress(previous) + 1.5)
            .truncatingRemainder(dividingBy: 1) - 0.5
        guard abs(delta) > 0.000001, abs(delta) < 0.1 else { return nil }
        return delta < 0 ? -1 : 1
    }

    func estimatedTrackGap(trailing: Int, leading: Int, at time: TimeInterval) -> Double? {
        let span = CircuitPerformanceDiagnostics.shared.begin("EstimatedTrackGap")
        defer { CircuitPerformanceDiagnostics.shared.end(span) }
        guard let projector = trackGapProjector,
              let target = CircuitCarInterpolator.point(in: carSamples[trailing] ?? [], at: time),
              let current = CircuitCarInterpolator.point(in: carSamples[leading] ?? [], at: time),
              let values = carSamples[leading], values.count > 1,
              let direction = trackTravelDirection(of: followedDriverNumber ?? leading, at: time, projector: projector) else { return nil }
        var endProgress = projector.progress(current)
        let distanceToPassage = ((endProgress - projector.progress(target)) * direction + 1)
            .truncatingRemainder(dividingBy: 1)
        if distanceToPassage < 0.000001 { return 0 }
        var lower = 0, upper = values.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if values[middle].time <= time { lower = middle + 1 } else { upper = middle }
        }
        guard lower > 0 else { return nil }
        var endTime = time
        var travelled: Double = 0
        // Walk backwards through the CURRENT continuous trajectory. Stop at the
        // first longitudinal crossing, even if the two cars used different
        // lateral positions. Never fall back to an older lap across missing data.
        for index in stride(from: lower - 1, through: 0, by: -1) {
            let sample = values[index]
            let dt = endTime - sample.time
            if dt <= 0 { continue }
            guard dt <= 2, time - sample.time <= 180 else { return nil }
            let progress = historicalProgress.progress(sample, driver: leading, projector: projector)
            let step = ((endProgress - progress) * direction + 1.5)
                .truncatingRemainder(dividingBy: 1) - 0.5
            // Reject branch jumps or reversed motion instead of producing a
            // plausible-looking gap close to an entire lap.
            guard step >= -0.02, step <= 0.15 else { return nil }
            if step > 0, travelled + step >= distanceToPassage {
                let fraction = min(max((distanceToPassage - travelled) / step, 0), 1)
                let passage = endTime - fraction * dt
                return max(0, time - passage)
            }
            travelled += step
            endTime = sample.time
            endProgress = progress
        }
        return nil
    }

    func rebuildFollowCards() {
        let performanceSpan = CircuitPerformanceDiagnostics.shared.begin("FollowCards")
        defer { CircuitPerformanceDiagnostics.shared.end(performanceSpan) }
        guard let driver = followedDriverNumber, let cursor = visiblePlaybackDate(at: Date()) else { followCards = []; expandedFollowInfo = nil; return }
        let time = cursor.timeIntervalSince1970
        if let point = CircuitCarInterpolator.point(in: carSamples[driver] ?? [], at: time) {
            focusPoint = point
        }
        guard let centre = driverFollowStandings.first(where: { $0.driverNumber == driver }) else { followCards = []; expandedFollowInfo = nil; return }
        let ordered = driverFollowStandings.filter { $0.position != nil }
            .sorted { ($0.position ?? Int.max) < ($1.position ?? Int.max) }
        let index = ordered.firstIndex { $0.driverNumber == driver }
        let hasRankedNeighbours = index != nil && ordered.count > 1
        let trackNeighbours = hasRankedNeighbours ? nil : neighboursOnTrack(of: driver, at: time)
        let behind = hasRankedNeighbours
            ? index.flatMap { $0 + 1 < ordered.count ? ordered[$0 + 1] : nil }
            : trackNeighbours?.behind
        let ahead = hasRankedNeighbours
            ? index.flatMap { $0 > 0 ? ordered[$0 - 1] : nil }
            : trackNeighbours?.ahead
        let usesTrackNeighbours = !hasRankedNeighbours && trackNeighbours != nil
        let driverLaps = (followLapTiming.lapsByDriver[driver] ?? []).filter { $0.start <= time }
        let current = driverLaps.last
        let previous = driverLaps.dropLast().last
        // Preserve S3 for five SESSION seconds (also correct at any replay speed).
        let holdingPrevious = current.map { time - $0.start < 5 } == true
            && previous.map { lap in
                followLapTiming.sectors.contains { $0.driver == driver && $0.lap == lap.number && $0.sector == 2 && $0.time <= time }
            } == true
        let mainLap = holdingPrevious ? previous?.number : current?.number
        let smallLap = holdingPrevious ? current?.number : previous?.number
        var personal: [Int: [Double]] = [:]
        var global = Array(repeating: Double.infinity, count: 3)
        var colours: [Int: [CircuitSectorColour]] = [:]
        var durations: [Int: [Double?]] = [:]
        for event in followLapTiming.sectors {
            if event.time > time { break }
            var best = personal[event.driver] ?? Array(repeating: Double.infinity, count: 3)
            if event.driver == driver && (event.lap == mainLap || event.lap == smallLap) {
                var lapColours = colours[event.lap] ?? Array(repeating: .waiting, count: 3)
                var lapDurations = durations[event.lap] ?? [nil, nil, nil]
                lapColours[event.sector] = event.eligible && event.duration < best[event.sector] - 0.0005 ? .green : .yellow
                if event.eligible { lapDurations[event.sector] = event.duration }
                colours[event.lap] = lapColours
                durations[event.lap] = lapDurations
            }
            if event.eligible {
                best[event.sector] = min(best[event.sector], event.duration)
                personal[event.driver] = best
                global[event.sector] = min(global[event.sector], event.duration)
            }
        }
        for lap in Array(colours.keys) {
            for sector in 0..<3 {
                if let lapDurations = durations[lap], let duration = lapDurations[sector],
                   duration <= global[sector] + 0.0005 {
                    colours[lap]?[sector] = .purple
                }
            }
        }
        let race = ["race", "sprint"].contains(selectedCircuitSession?.session_name.lowercased() ?? "")
        let bestLaps = bestLapDurations(at: time)
        func gap(for neighbour: CircuitReplayStanding?, behind: Bool) -> String {
            if race && (raceStartTimestamp.map { time < $0 } ?? true) { return "—" }
            guard let neighbour else { return "—" }
            if usesTrackNeighbours {
                let trailing = behind ? neighbour.driverNumber : driver
                let leading = behind ? driver : neighbour.driverNumber
                return estimatedTrackGap(trailing: trailing, leading: leading, at: time)
                    .map { String(format: "≈ %.1f s", $0) } ?? "—"
            }
            if race {
                let trailing = behind ? neighbour : centre
                let leading = behind ? centre : neighbour
                if trailing.positionEstimated { return trailing.interval ?? "—" }
                if let direct = intervalAtCursor(for: trailing.driverNumber, time: time)?.gap {
                    return direct.display
                }
                if let a = intervalAtCursor(for: trailing.driverNumber, time: time)?.leaderGap?.number,
                   let b = intervalAtCursor(for: leading.driverNumber, time: time)?.leaderGap?.number {
                    return String(format: "+%.3f s", max(0, a - b))
                }
                if leading.position == 1,
                   let gap = intervalAtCursor(for: trailing.driverNumber, time: time)?.leaderGap { return gap.display }
                return trailing.interval ?? "—"
            }
            guard let own = bestLaps[driver], let other = bestLaps[neighbour.driverNumber] else { return "—" }
            return String(format: "+%.3f s", abs(own - other))
        }
        func card(_ row: CircuitReplayStanding?, gap: String, centre: Bool, empty: String) -> CircuitFollowCard {
            CircuitFollowCard(driverNumber: row?.driverNumber ?? (centre ? driver : -1), position: row?.position,
                acronym: row?.acronym ?? empty, teamColour: row?.teamColour ?? "777777",
                gap: gap, gapTitle: row == nil ? " " : (usesTrackNeighbours ? "estimated on-track gap"
                    : (race ? (row?.positionEstimated == true ? "estimated gap to followed driver" : "gap to followed driver")
                        : "best lap gap")),
                sectors: centre ? (mainLap.flatMap { colours[$0] } ?? Array(repeating: .waiting, count: 3)) : [],
                sectorLap: centre ? mainLap : nil,
                secondarySectors: centre ? (smallLap.flatMap { colours[$0] } ?? Array(repeating: .waiting, count: 3)) : [],
                secondaryLap: centre ? smallLap : nil)
        }
        // Build the detailed carousel only while its card is visible.
        if isFollowCardExpanded {
            let expanded = expandedDriverInfo(centre: centre, ahead: ahead, behind: behind, time: time)
            #if DEBUG
            // Log only when the first four source statuses change, not every frame.
            // This distinguishes missing data from non-comparative statuses for
            // the actual followed driver/lap (aggregate caches cannot do that).
            let miniSource = (followMiniSectors[driver] ?? []).filter {
                $0.time <= time && $0.row.lap_number == expanded.displayedLap
                    && $0.row.kind == "segment" && $0.row.sector_number == 1
            }
            var firstStatuses: [Int: Int] = [:]
            for event in miniSource {
                if let segment = event.row.segment_index, segment < 4, let status = event.row.status {
                    firstStatuses[segment] = status
                }
            }
            let diagnostic = "driver=\(driver) lap=\(expanded.displayedLap ?? -1) S1[0...3]="
                + (0..<4).map { firstStatuses[$0].map { String($0) } ?? "absent" }.joined(separator: ",")
            if diagnostic != lastMiniSectorDiagnostic {
                lastMiniSectorDiagnostic = diagnostic
                print("Circuit mini-sector source: " + diagnostic)
            }
            #endif
            if expandedFollowInfo != expanded { expandedFollowInfo = expanded }
        }
        let cards = [card(behind, gap: gap(for: behind, behind: true), centre: false,
                           empty: hasRankedNeighbours && index == ordered.count - 1 ? "None" : "—"),
                       card(centre, gap: "", centre: true, empty: "—"),
                       card(ahead, gap: gap(for: ahead, behind: false), centre: false,
                           empty: hasRankedNeighbours && index == 0 ? "Leader" : "—")]
        if followCards != cards { followCards = cards }
    }

    func expandedDriverInfo(centre: CircuitReplayStanding, ahead: CircuitReplayStanding?,
                                    behind: CircuitReplayStanding?, time: TimeInterval) -> CircuitExpandedDriverInfo {
        let performanceSpan = CircuitPerformanceDiagnostics.shared.begin("ExpandedDriverInfo")
        defer { CircuitPerformanceDiagnostics.shared.end(performanceSpan) }
        let driver = centre.driverNumber
        let ownLaps = (followLapTiming.lapsByDriver[driver] ?? []).filter { $0.start <= time }
        let ownEvents = (followLapTiming.sectorsByDriver[driver] ?? []).filter { $0.time <= time }
        let nativeEvents = (followMiniSectors[driver] ?? []).filter { $0.time <= time }
        let nativeComplete = nativeEvents.last { $0.row.kind == "lap_complete" }
        let latestCompleted = ownLaps.last { lap in lap.duration.map { lap.start + $0 <= time } ?? false }
        let completion = nativeComplete?.time ?? latestCompleted.flatMap { lap in lap.duration.map { lap.start + $0 } }
        let completedLap = nativeComplete?.row.lap_number ?? latestCompleted?.number
        // Keep the finished lap for five replay seconds, as before.
        let hasNextSector = completedLap.map { lap in
            nativeEvents.isEmpty ? ownEvents.contains { $0.lap > lap }
                : nativeEvents.contains { $0.row.lap_number > lap && $0.row.kind == "sector" }
        } ?? false
        let holdsResult = completion.map { time < $0 + 5 && !hasNextSector } ?? false
        let nativeLap = nativeEvents.map { $0.row.lap_number }.max()
        let activeLap = nativeLap ?? ownLaps.last?.number
        let displayedLap: Int? = holdsResult ? completedLap
            : completedLap.map { max($0 + 1, activeLap ?? 0) } ?? activeLap
        var sectors = Array(repeating: CircuitExpandedSector(), count: 3)
        for event in ownEvents where event.lap == displayedLap {
            let bests = followLapTiming.sectorBests(sector: event.sector, driver: driver,
                before: event.time - 0.000001)
            let personal = bests.personal
            let global = bests.global
            let status: CircuitSectorColour = !event.eligible ? .yellow
                : event.duration <= global + 0.0005 ? .purple
                : event.duration < personal - 0.0005 ? .green : .yellow
            sectors[event.sector] = CircuitExpandedSector(duration: event.duration, colour: status, eventTime: event.time)
        }
        if !nativeEvents.isEmpty {
            // Enrich the cursor-visible lap timings with native segments.
            // Sparse native patches may contain bars without a sector Value:
            // retain the already available time so completion still triggers.
            // Native values override it only at their receive timestamp.
            var tiles: [Int: [Int: Int]] = [:]
            for event in nativeEvents where event.row.lap_number == displayedLap {
                guard let number = event.row.sector_number, (1...3).contains(number) else { continue }
                let index = number - 1
                if event.row.kind == "segment", let segment = event.row.segment_index,
                   (0..<128).contains(segment), let status = event.row.status {
                    let previous = tiles[index]?[segment]
                    let previousHasColour = previous == 2048 || previous == 2049 || previous == 2051
                    // A later non-comparative 2064 must not erase an explicit
                    // colour already received for this SAME lap and segment.
                    if status == 2064 && previousHasColour { continue }
                    if sectors[index].duration == nil || status != 0 {
                        tiles[index, default: [:]][segment] = status
                    }
                } else if event.row.kind == "sector", let duration = event.row.sector_duration,
                          duration.isFinite && duration > 0 {
                    sectors[index].duration = duration
                    sectors[index].colour = CircuitSectorColour(rawValue: event.row.colour ?? "yellow") ?? .yellow
                    sectors[index].eventTime = event.time
                }
            }
            for index in 0..<3 {
                let count = (followMiniSectors[driver] ?? []).compactMap { event -> Int? in
                    guard event.row.sector_number == index + 1, let segment = event.row.segment_index,
                          (0..<128).contains(segment) else { return nil }
                    return segment + 1
                }.max() ?? 0
                sectors[index].miniSectors = (0..<count).map {
                    CircuitMiniSectorTile(id: $0, status: tiles[index]?[$0] ?? 0)
                }
            }
        }
        var result: CircuitSectorColour? = nil
        if holdsResult, let lap = latestCompleted, lap.number == completedLap, let duration = lap.duration, let end = completion {
            let previous = followLapTiming.laps.filter { other in
                guard other.eligible, let d = other.duration else { return false }
                return other.start + d < end - 0.000001 && cleanPaceLap(other, at: time)
            }
            let personal = previous.filter { $0.driver == driver }.compactMap(\.duration).min() ?? .infinity
            let global = previous.compactMap(\.duration).min() ?? .infinity
            result = !cleanPaceLap(lap, at: time) ? .yellow
                : duration <= global + 0.0005 ? .purple
                : duration < personal - 0.0005 ? .green : .yellow
        }
        var pages: [CircuitDriverMetricPage] = []
        if let compound = centre.compound {
            let title = ["S": "SOFT", "M": "MEDIUM", "H": "HARD", "I": "INTERMEDIATE", "W": "WET"][compound] ?? compound
            let age = centre.tyreAge.map(CircuitL10n.laps) ?? CircuitL10n.text("Age unavailable")
            let stint = centre.stint.map { CircuitL10n.format("Stint %lld", $0) } ?? CircuitL10n.text("Unknown stint")
            pages.append(CircuitDriverMetricPage(id: "tyres", title: "Tyres", value: title, detail: age + " · " + stint + (centre.tyreIsNew.map { " · " + CircuitL10n.text($0 ? "new at fit" : "used at fit") } ?? ""), compound: compound))
        }
        let race = ["race", "sprint"].contains(selectedCircuitSession?.session_name.lowercased() ?? "")
        let ownPace = stintPaceLaps(driver: driver, lap: centre.lap, at: time)
        if race, let last = ownPace.last, let duration = last.duration, ownPace.count >= 3 {
            let baseline = ownPace.dropLast().compactMap(\.duration)
            let mean = baseline.reduce(0, +) / Double(baseline.count)
            let delta = duration - mean
            pages.append(CircuitDriverMetricPage(id: "stintPace", title: "Last lap / stint",
                value: String(format: "%+.3f s", delta),
                detail: CircuitL10n.format("L%lld · average of %lld previous laps", last.number, baseline.count),
                tone: delta < 0 ? .gain : .loss))
        }
        if race {
            if let ahead, let page = neighbourPacePage(centre: centre, neighbour: ahead, time: time, ahead: true) { pages.append(page) }
            if let behind, let page = neighbourPacePage(centre: centre, neighbour: behind, time: time, ahead: false) { pages.append(page) }
            pages += undercutPages(centre: centre, ahead: ahead, behind: behind, time: time)
        }
        if let last = ownLaps.last(where: { $0.duration.map { $0 > 0 } == true && ($0.start + ($0.duration ?? 0)) <= time }),
           let duration = last.duration {
            let millis = Int((duration * 1000).rounded())
            pages.append(CircuitDriverMetricPage(id: "lastLap", title: CircuitL10n.format("Last lap · L%lld", last.number),
                value: String(format: "%d:%02d.%03d", millis / 60000, millis / 1000 % 60, millis % 1000),
                detail: centre.pitStops.map(CircuitL10n.pitStops) ?? CircuitL10n.text("Recorded time")))
        }
        if pages.isEmpty { pages = [CircuitDriverMetricPage(id: "waiting", title: "Driver race information", value: "—", detail: "Waiting for data")] }
        return CircuitExpandedDriverInfo(driver: driver, fullName: centre.name, position: centre.position,
            teamColour: centre.teamColour ?? "777777", displayedLap: displayedLap, sectors: sectors,
            lapResult: result, completedAt: holdsResult ? completion : nil, cursor: time, pages: pages)
    }

    func cleanPaceLap(_ lap: CircuitTimedLap, at time: TimeInterval) -> Bool {
        guard lap.eligible, let duration = lap.duration, duration.isFinite, duration > 0, lap.start + duration <= time else { return false }
        // Exclude both out-laps (API) and laps on which pit entry is recorded.
        return !sessionPits.contains { pit in
            guard pit.driver == lap.driver, let entry = pit.entryTime, entry <= time else { return false }
            return pit.lap == lap.number || (entry >= lap.start && entry <= lap.start + duration)
        }
    }

    func stintPaceLaps(driver: Int, lap: Int?, at time: TimeInterval) -> [CircuitTimedLap] {
        guard let lap, let stint = sessionStints.filter({ $0.driver_number == driver && ($0.lap_start ?? Int.max) <= lap })
            .max(by: { $0.stint_number < $1.stint_number }), let start = stint.lap_start else { return [] }
        return (followLapTiming.lapsByDriver[driver] ?? []).filter {
            $0.number >= start && $0.number <= min(lap, stint.lap_end ?? lap) && cleanPaceLap($0, at: time)
        }.sorted { $0.number < $1.number }
    }

    func neighbourPacePage(centre: CircuitReplayStanding, neighbour: CircuitReplayStanding,
                                   time: TimeInterval, ahead: Bool) -> CircuitDriverMetricPage? {
        let own = stintPaceLaps(driver: centre.driverNumber, lap: centre.lap, at: time)
        let other = stintPaceLaps(driver: neighbour.driverNumber, lap: neighbour.lap, at: time)
        var durations: [Int: Double] = [:]
        for lap in other { durations[lap.number] = lap.duration }
        // Pair the SAME lap numbers, confined to BOTH current tyre stints.
        let deltas = own.compactMap { lap -> Double? in
            guard let a = lap.duration, let b = durations[lap.number] else { return nil }
            return b - a // positive = observed driver gains time
        }.suffix(CIRCUIT_PACE_LAP_WINDOW)
        guard deltas.count >= 2 else { return nil }
        let gain = deltas.reduce(0, +) / Double(deltas.count)
        guard abs(gain) >= 0.075 else { return nil }
        let side = ahead ? "ahead" : "behind"
        return CircuitDriverMetricPage(id: ahead ? "paceAhead" : "paceBehind",
            title: CircuitL10n.format(gain > 0 ? "Gaining on %@" : "Losing to %@", neighbour.acronym),
            value: String(format: "%.3f s/lap", abs(gain)),
            detail: CircuitL10n.format("Driver %@ · %lld shared laps", CircuitL10n.text(side), deltas.count),
            tone: gain > 0 ? .gain : .loss)
    }

    /// Pit-lane duration median, with the user's +10% upper-tail rejection.
    /// This is not the net time lost versus staying on the racing line.
    func competitivePitMedian(at time: TimeInterval) -> Double? {
        let values = sessionPits.filter { $0.time <= time && $0.stopped != false }
            .compactMap(\.laneDuration).filter { $0.isFinite && $0 > 0 }.sorted()
        func median(_ values: [Double]) -> Double? {
            guard !values.isEmpty else { return nil }
            let mid = values.count / 2
            return values.count % 2 == 0 ? (values[mid - 1] + values[mid]) / 2 : values[mid]
        }
        guard let initial = median(values) else { return nil }
        return median(values.filter { $0 <= initial * 1.10 })
    }

    func tyreWindowApproaches(_ row: CircuitReplayStanding) -> Bool {
        guard let age = row.tyreAge, let compound = row.compound else { return false }
        // Advisory ranges supplied by the user, not an inferred optimum.
        switch compound {
        case "S": return (13...20).contains(age)
        case "M": return (23...30).contains(age)
        case "H": return (33...40).contains(age)
        default: return false
        }
    }

    func undercutPages(centre: CircuitReplayStanding, ahead: CircuitReplayStanding?,
                               behind: CircuitReplayStanding?, time: TimeInterval) -> [CircuitDriverMetricPage] {
        guard let session = selectedCircuitSessionKey, let lap = centre.lap else { return [] }
        var seen = Set<String>()
        return strategyForecasts.sorted { $0.computed_at > $1.computed_at }.compactMap { forecast -> CircuitDriverMetricPage? in
            let attack = forecast.kind == "attack"
            guard attack || forecast.kind == "risk",
                  let neighbour = attack ? ahead : behind else { return nil }
            let attacker = attack ? centre : neighbour
            guard forecast.session_key == session, forecast.driver_number == centre.driverNumber,
                  forecast.neighbour_driver_number == neighbour.driverNumber, forecast.lap_number == lap,
                  let date = CircuitSessionOption.parseDate(forecast.computed_at), date.timeIntervalSince1970 <= time,
                  time - date.timeIntervalSince1970 <= 120,
                  forecast.team_separated, forecast.team_pace_samples >= 3,
                  forecast.predicted_gap_seconds.isFinite, forecast.predicted_gap_seconds < 2,
                  let team = attacker.teamName,
                  TeamNameHelper.normalized(team) == TeamNameHelper.normalized(forecast.team_name) else { return nil }
            if let expiry = forecast.valid_until,
               let date = CircuitSessionOption.parseDate(expiry), time > date.timeIntervalSince1970 { return nil }
            let equalPitLoss = forecast.pit_loss_mode == "equal_cancelled"
                && (forecast.model_version == "equal-pit-loss-projection-v1"
                    || forecast.model_version == "equal-pit-loss-sector-projection-v2")
            if equalPitLoss {
                guard let horizon = forecast.projection_laps, (1...5).contains(horizon),
                      forecast.uncertainty_rule_enabled == true,
                      let upperGap = forecast.projected_gap_upper_seconds, upperGap.isFinite,
                      upperGap >= forecast.predicted_gap_seconds, upperGap < 2 else { return nil }
                if forecast.model_version == "equal-pit-loss-sector-projection-v2" {
                    guard let sectors = forecast.projection_sectors, (1...15).contains(sectors),
                          (sectors + 2) / 3 == horizon else { return nil }
                }
            } else {
                guard forecast.calibrated_pit_loss, forecast.pit_samples >= 3,
                      forecast.pit_median_filtered_seconds.isFinite, forecast.pit_median_filtered_seconds > 0,
                      tyreWindowApproaches(attacker) else { return nil }
                if let observedMedian = competitivePitMedian(at: time),
                   abs(observedMedian - forecast.pit_median_filtered_seconds) > observedMedian * 0.10 { return nil }
            }
            guard seen.insert(forecast.kind).inserted else { return nil }
            // The source gap is attacker minus defender. In the risk page the
            // observed driver is the defender, so reverse it for their perspective.
            let observedGap = attack ? forecast.predicted_gap_seconds : -forecast.predicted_gap_seconds
            let horizonDescription: String
            if forecast.model_version == "equal-pit-loss-sector-projection-v2",
               let sectors = forecast.projection_sectors {
                horizonDescription = CircuitL10n.sectors(sectors)
            } else {
                horizonDescription = CircuitL10n.laps(forecast.projection_laps ?? 1)
            }
            return CircuitDriverMetricPage(id: attack ? "undercutAttack" : "undercutRisk",
                title: equalPitLoss ? (attack ? "Potential undercut" : "Potential undercut risk")
                    : (attack ? "Undercut opportunity" : "Undercut risk"),
                value: equalPitLoss
                    ? String(format: "Δ %+.3f s", observedGap)
                    : (forecast.predicted_gap_seconds <= 0 ? "Ahead after pit stops" : CircuitL10n.format("%.1f s behind after stops", forecast.predicted_gap_seconds)),
                detail: equalPitLoss
                    ? CircuitL10n.format("If %@ stays out for %@", attack ? neighbour.acronym : centre.acronym, horizonDescription)
                    : CircuitL10n.format("Projection · %@", neighbour.acronym), tone: attack ? .gain : .loss)
        }
    }

    func refreshStrategyForecasts(session: Int) async {
        if CIRCUIT_STRATEGY_FORECAST_URL_TEMPLATE == nil {
            strategyForecasts = CircuitUndercutForecastLibrary.forecasts.filter { $0.session_key == session }
        } else if strategyForecasts.contains(where: { $0.session_key != session }) {
            // Resume keeps the current card populated while its request restarts.
            strategyForecasts = strategyForecasts.filter { $0.session_key == session }
        }
        refreshReplayPresentation()
        guard let template = CIRCUIT_STRATEGY_FORECAST_URL_TEMPLATE else { return }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var lastRequestID: String?
        var lastAttempt = Date.distantPast
        while !Task.isCancelled {
            guard selectedCircuitSessionKey == session, isCircuitPageVisible, scenePhase == .active else { return }
            guard ["race", "sprint"].contains(selectedCircuitSession?.session_name.lowercased() ?? "") else { return }
            // No strategy card is visible in overview: suspend its requests.
            guard followedDriverNumber != nil, isFollowCardExpanded else {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                continue
            }
            if let cursor = visiblePlaybackDate(at: Date()) {
                // A 5-second cursor bucket triggers a new historical request,
                // including sector progress within the same lap and backwards seeks.
                let bucket = Int(floor(cursor.timeIntervalSince1970 / 5))
                let followed = driverFollowStandings.first { $0.driverNumber == followedDriverNumber }
                    ?? driverFollowStandings.first { $0.position == 1 }
                var address = template.replacingOccurrences(of: "{session_key}", with: String(session))
                address = address.replacingOccurrences(of: "{at}", with: formatter.string(from: cursor))
                if let lap = followed?.lap, let driver = followed?.driverNumber {
                    address = address.replacingOccurrences(of: "{lap}", with: String(lap))
                    address = address.replacingOccurrences(of: "{driver_number}", with: String(driver))
                }
                let requestID = template.contains("{at}") ? "\(session)|\(bucket)" : address
                let periodicRefresh = Date().timeIntervalSince(lastAttempt) >= max(5, CIRCUIT_STRATEGY_REFRESH_SECONDS)
                if (requestID != lastRequestID || periodicRefresh),
                   !address.contains("{"), let url = URL(string: address) {
                    lastRequestID = requestID
                    lastAttempt = Date()
                    do {
                        let latest = try await CircuitUndercutForecastLibrary.fetch(from: url)
                        try Task.checkCancellation()
                        guard selectedCircuitSessionKey == session, isCircuitPageVisible, scenePhase == .active else { return }
                        // The card admission checks timestamp, lap and expiry
                        // against the current cursor, including a seek during fetch.
                        strategyForecasts = latest.filter { $0.session_key == session }
                        refreshReplayPresentation()
                    } catch {
                        if Task.isCancelled { return }
                        print("⚠️ Strategy forecasts: \(error.localizedDescription)")
                    }
                }
            }
            // Check playback/seek progress frequently without issuing an HTTP
            // request on every animation frame. Paused/static URLs use the timer.
            do { try await Task.sleep(for: .seconds(1)) }
            catch { return }
        }
    }

}
