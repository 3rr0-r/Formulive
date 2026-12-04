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
                        baseURL: CircuitLiveTimingConfig.baseURL,
                        countsTrackLimits: session.isRace)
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
        let baseURL = CircuitLiveTimingConfig.baseURL
        let origin = session.startDate ?? Date()
        let race = session.isRace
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
                    let timing = try await followTimingService.laps(session: session.id, baseURL: baseURL)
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
                                after: start, before: end, baseURL: baseURL)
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
                                driver: driver, after: start, before: end, baseURL: baseURL)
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
            if (!nativeTyresLoaded || session.isRace) && (!stintsLoaded || (stillArriving && now.timeIntervalSince(lastStintsFetch) >= 30)
                || timingErrors["stints"] != nil || (!stillArriving && lastStintsFetch < finalDate))
                && now.timeIntervalSince(lastStintsFetch) >= 5 {
                do {
                    let values = try await followTimingService.stints(session: session.id, baseURL: baseURL)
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
                    let values = try await followTimingService.pits(session: session.id, baseURL: baseURL)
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
            // Cas courant du direct : valeurs plus récentes, ajoutées sans reconstruire l'historique.
            let incoming = values.sorted { $0.time < $1.time }
            if let last = sessionIntervals[driver]?.last?.time, let first = incoming.first?.time, last < first,
               zip(incoming, incoming.dropFirst()).allSatisfy({ $0.time < $1.time }) {
                sessionIntervals[driver]?.append(contentsOf: incoming)
                continue
            }
            var merged = Dictionary((sessionIntervals[driver] ?? []).map { ($0.time, $0) }, uniquingKeysWith: { _, new in new })
            for value in values { merged[value.time] = value }
            sessionIntervals[driver] = merged.values.sorted { $0.time < $1.time }
        }
    }

    func mergeTimingTelemetry(_ updates: [CircuitTelemetryEvent]) {
        let performanceSpan = CircuitPerformanceDiagnostics.shared.begin("TelemetryMerge")
        defer { CircuitPerformanceDiagnostics.shared.end(performanceSpan) }
        for (driver, values) in Dictionary(grouping: updates, by: \.driver) {
            // Cas courant du direct : valeurs plus récentes, ajoutées sans reconstruire l'historique.
            let incoming = values.sorted { $0.time < $1.time }
            if let last = sessionTelemetry[driver]?.last?.time, let first = incoming.first?.time, last < first,
               zip(incoming, incoming.dropFirst()).allSatisfy({ $0.time < $1.time }) {
                sessionTelemetry[driver]?.append(contentsOf: incoming)
                continue
            }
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

    func bestLapDurations(at time: TimeInterval) -> [Int: Double] {
        followLapTiming.bestLaps(at: time)
    }

    func driverDecisionMessages(_ number: Int) -> [CircuitPenaltyMessage] {
        guard let date = visiblePlaybackDate(at: Date()) else { return [] }
        return raceControlHistory.messages(driver: number, at: date.timeIntervalSince1970)
    }

    var visibleDriverDecisionMessages: [Int: [CircuitPenaltyMessage]] {
        guard let date = visiblePlaybackDate(at: Date()) else { return [:] }
        return raceControlHistory.driverMessages(at: date.timeIntervalSince1970)
    }

    func refreshRaceControlState() {
        let span = CircuitPerformanceDiagnostics.shared.begin("RaceControlState")
        defer { CircuitPerformanceDiagnostics.shared.end(span) }
        let time = visiblePlaybackDate(at: Date())?.timeIntervalSince1970
        if let time, let newest = raceControlHistory.incidents(at: time).last, newest.id != lastPenaltyID {
            if lastPenaltyID == nil || newest.time >= (raceControlHistory.messages.first { $0.id == lastPenaltyID }?.time ?? 0) {
                if !newest.resolved { penaltiesUnread = !isPenaltiesPresented }
            }
            lastPenaltyID = newest.id
        }
        let next = time.map { raceControlHistory.state(at: $0) } ?? CircuitRaceControlState()
        if next != raceControlState { raceControlState = next }
    }
}
