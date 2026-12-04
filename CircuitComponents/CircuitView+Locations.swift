// CircuitView+Locations.swift — extracted from CircuitView(3).swift
import os
import SwiftUI
import Foundation
import UIKit
import CryptoKit

extension CircuitView {

    var carColours: [Int: String] {
        var colours: [Int: String] = [:]
        for driver in replayDrivers { colours[driver.id] = driver.team_colour ?? "FFFFFF" }
        return colours
    }

    var latestCarSampleDate: Date? {
        carSamples.values.compactMap { $0.last?.time }.max().map { Date(timeIntervalSince1970: $0) }
    }

    var earliestCarSampleDate: Date? {
        carSamples.values.compactMap { $0.first?.time }.min().map { Date(timeIntervalSince1970: $0) }
    }

    func livePlaybackDate(at now: Date) -> Date? {
        guard let start = replayDataStart,
              let end = isLiveFeedActive ? replayDataEnd : latestCarSampleDate else { return nil }
        return min(end, max(start, now.addingTimeInterval(-liveDelay)))
    }

    /// Completed requests cover an interval even when no driver has a sample
    /// in it (red flag, retired car, etc.). This separates missing data from
    /// periods that have not been downloaded yet.
    func bufferedPlaybackEnd(from cursor: Date) -> Date? {
        carLoadedRanges.first(where: {
            cursor >= $0.start.addingTimeInterval(-0.001) && cursor <= $0.end.addingTimeInterval(0.001)
        })?.end
    }

    var isCarPlaybackBuffering: Bool {
        guard let cursor = playbackDate, let end = replayDataEnd else { return isLoadingCars }
        guard let loadedEnd = bufferedPlaybackEnd(from: cursor) else { return true }
        return isSessionPlaying && !isScrubbingSession && !followsSessionLive
            && cursor >= loadedEnd.addingTimeInterval(-0.01) && loadedEnd < end
    }

    var carAnimationEnd: Date? {
        // En direct, le bord du flux borne l'affichage, même sans position (drapeau rouge, calage en cours).
        if followsSessionLive, isLiveFeedActive, let end = replayDataEnd { return end }
        guard let cursor = playbackDate, let end = replayDataEnd,
              let loadedEnd = bufferedPlaybackEnd(from: cursor) else { return playbackDate }
        if followsSessionLive { return min(end, min(loadedEnd, latestCarSampleDate ?? cursor)) }
        return min(end, loadedEnd)
    }

    func visiblePlaybackDate(at now: Date) -> Date? {
        guard let cursor = playbackDate else { return nil }
        if followsSessionLive, isSessionPlaying, !isScrubbingSession, !isLoadingCars,
           let end = carAnimationEnd {
            return min(end, max(cursor, now.addingTimeInterval(-liveDelay)))
        }
        guard isSessionPlaying, !isScrubbingSession, !isLoadingCars, !followsSessionLive,
              let end = replayDataEnd, let loadedEnd = bufferedPlaybackEnd(from: cursor) else { return cursor }
        return min(cursor.addingTimeInterval(max(0, now.timeIntervalSince(playbackWallClock)) * playbackSpeed), min(end, loadedEnd))
    }

    func registerCarRange(from start: Date, to end: Date) {
        guard end > start else { return }
        let ordered = (carLoadedRanges + [DateInterval(start: start, end: end)]).sorted { $0.start < $1.start }
        var merged: [DateInterval] = []
        for interval in ordered {
            if let previous = merged.last, interval.start <= previous.end.addingTimeInterval(0.001) {
                merged[merged.count - 1] = DateInterval(start: previous.start, end: max(previous.end, interval.end))
            } else { merged.append(interval) }
        }
        carLoadedRanges = merged
    }

    func finishInitialCarLoadIfReady(at now: Date) {
        guard isLoadingCars, let first = earliestCarSampleDate else { return }
        // Release playback after ONE useful window, rather than the whole session.
        if !hasPlaybackInteraction {
            playbackDate = followsSessionLive ? livePlaybackDate(at: now) : first
            playbackWallClock = now
        }
        isLoadingCars = false
    }

    @MainActor
    func runSessionLocationFeed(_ session: CircuitSessionOption, scope: CircuitDataRequestScope,
        service: CircuitLocationService) async {
        guard !Task.isCancelled, playbackRequestScope?.id == scope.id else { return }
        let locationService = service
        if carDownloadComplete, !session.isLive(at: Date()), carReplayError == nil {
            isLoadingCars = false
            return
        }
        isLoadingCars = carSamples.isEmpty
        carReplayError = nil
        carDownloadComplete = false
        do {
            guard let circuit = displayedCircuit ?? selectedCircuit,
                  let scheduledStart = session.startDate, let advertisedEnd = session.endDate,
                  advertisedEnd > scheduledStart else {
                throw CircuitLocationError.message("Session dates unavailable.")
            }
            var transform: CircuitCalibrationRecord.Transform
            var pendingTransform: CircuitCalibrationRecord.Transform?
            var calibrationError: Error?
            var calibrationUpdates: Task<Void, Never>?
            defer { calibrationUpdates?.cancel() }
            if circuit.metadata.year == 2026 && !PrototypeArchiveMode.enabled { carLoadProgress = "Calage de la session…" }
            var iterator = try sessionCalibrations(session, circuit: circuit, scope: scope,
                service: locationService).makeAsyncIterator()
            guard let first = try await iterator.next(isolation: #isolation) else {
                throw CircuitLocationError.message("Calibration serveur indisponible.")
            }
            transform = first
            calibrationUpdates = Task { @MainActor in
                do {
                    // Repli, provisoire, définitif : tous les calages suivants comptent.
                    while let next = try await iterator.next(isolation: #isolation) { pendingTransform = next }
                } catch {
                    if !Task.isCancelled { calibrationError = error }
                }
            }
            try Task.checkCancellation()
            // Driver metadata is already fetched by runSessionPositionFeed.
            // Scheduled dates only organise requests. The slider uses actual
            // location samples from this session, never scheduled placeholders.
            let minute: TimeInterval = 60
            var scheduledEnd = max(advertisedEnd, recordedTimingEnd ?? advertisedEnd)
            var total = max(1, Int(ceil(scheduledEnd.timeIntervalSince(scheduledStart) / minute)))
            var queriedBeginning = false
            var queriedEnding = false
            var endingProbeDate: Date?
            var foundEndingWindow = false
            var tailSearchIndex = total - 1
            var lastLiveRefresh = Date.distantPast
            var liveTailFinished = false

            while !Task.isCancelled && selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id {
                if let upgrade = pendingTransform {
                    reprojectCarSamples(from: transform, to: upgrade)
                    transform = upgrade
                    pendingTransform = nil
                }
                if let error = calibrationError {
                    if let routing = error as? CircuitSourceRoutingError, case .sourceChanged = routing { throw error }
                    #if DEBUG
                    print("[CircuitCalibration] Final calibration unavailable: \(error.localizedDescription)")
                    #endif
                    calibrationError = nil
                }
                let now = Date()
                let live = session.isLive(at: now)
                // A weather interruption can push recorded laps beyond the advertised end.
                if let actualEnd = recordedTimingEnd, actualEnd > scheduledEnd {
                    scheduledEnd = actualEnd
                    total = max(1, Int(ceil(scheduledEnd.timeIntervalSince(scheduledStart) / minute)))
                    foundEndingWindow = false
                }
                // There is never a request for a future minute of a live session.
                let availableEnd = min(scheduledEnd, now)
                let scheduledCount = min(total, max(1, Int(ceil(max(0, availableEnd.timeIntervalSince(scheduledStart)) / minute))))
                let firstIndex = queriedBeginning ? min(scheduledCount - 1, max(0,
                    Int(floor((replayDataStart ?? scheduledStart).timeIntervalSince(scheduledStart) / minute)))) : 0
                let availableCount: Int
                if !live, foundEndingWindow, let last = replayDataEnd {
                    availableCount = min(scheduledCount, max(firstIndex + 1,
                        Int(floor(last.timeIntervalSince(scheduledStart) / minute)) + 1))
                } else { availableCount = scheduledCount }
                // Boundary queries already downloaded some entire windows. Do
                // not request them again or scan the empty hours outside t0/tfin.
                if queriedBeginning {
                    for value in firstIndex..<availableCount where !carLoadedMinuteIndices.contains(value) {
                        let start = scheduledStart.addingTimeInterval(Double(value) * minute)
                        let end = !live && foundEndingWindow
                            ? min(start.addingTimeInterval(minute), replayDataEnd ?? scheduledEnd)
                            : min(start.addingTimeInterval(minute), availableEnd)
                        if let loaded = bufferedPlaybackEnd(from: start), loaded >= end,
                           !live || end <= now.addingTimeInterval(-10) {
                            carLoadedMinuteIndices.insert(value)
                        }
                    }
                }
                let firstLapHint = followLapTiming.laps.first(where: {
                    $0.start >= scheduledStart.timeIntervalSince1970 && $0.start <= scheduledEnd.timeIntervalSince1970
                }).map { Date(timeIntervalSince1970: $0.start) }
                let desiredDate = followsSessionLive ? now.addingTimeInterval(-liveDelay)
                    : (carSamples.isEmpty ? (firstLapHint ?? scheduledStart) : (playbackDate ?? scheduledStart))
                let desiredIndex = min(availableCount - 1, max(firstIndex, Int(floor(desiredDate.timeIntervalSince(scheduledStart) / minute))))
                let currentLiveIndex = availableCount - 1
                let liveRefreshDue = live && now.timeIntervalSince(lastLiveRefresh) >= 2
                var index: Int?
                // A seek gets priority at the next request. We download its entire
                // minute for ALL drivers, plus one second of interpolation overlap.
                if !carLoadedMinuteIndices.contains(desiredIndex)
                    && (!live || desiredIndex != currentLiveIndex || liveRefreshDue) {
                    index = desiredIndex
                } else if liveRefreshDue && followsSessionLive {
                    index = currentLiveIndex
                } else if desiredIndex + 1 < availableCount,
                          !carLoadedMinuteIndices.contains(desiredIndex + 1),
                          (!live || desiredIndex + 1 != currentLiveIndex) {
                    index = desiredIndex + 1
                } else {
                    index = (firstIndex..<availableCount).first {
                        !carLoadedMinuteIndices.contains($0) && (!live || $0 != currentLiveIndex)
                    }
                }

                if let index {
                    let start = scheduledStart.addingTimeInterval(Double(index) * minute)
                    let end = min(start.addingTimeInterval(minute),
                        !live && foundEndingWindow ? (replayDataEnd ?? scheduledEnd) : scheduledEnd)
                    let requestEnd = min(end.addingTimeInterval(1), now)
                    let requestStart: Date
                    if live, index == currentLiveIndex,
                       let loadedEnd = bufferedPlaybackEnd(from: start), loadedEnd > start,
                       let newest = latestCarSampleDate {
                        requestStart = max(start.addingTimeInterval(-1), newest.addingTimeInterval(-10))
                    } else { requestStart = start.addingTimeInterval(-1) }
                    carLoadProgress = "\(carLoadedMinuteIndices.filter { $0 >= firstIndex && $0 < availableCount }.count)/\(availableCount - firstIndex) min"
                    let values = try await locationService.fetch(session: session.id, driver: nil,
                        after: requestStart, before: requestEnd.addingTimeInterval(0.001),
                        transform: transform, baseURL: CircuitLiveTimingConfig.baseURL)
                    try Task.checkCancellation()
                    guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                    mergeCarSamples(values)
                    registerCarRange(from: requestStart, to: requestEnd)
                    if !live || end <= now.addingTimeInterval(-10) {
                        carLoadedMinuteIndices.insert(index)
                    }
                    carLoadProgress = "\(carLoadedMinuteIndices.filter { $0 >= firstIndex && $0 < availableCount }.count)/\(availableCount - firstIndex) min"
                    if index == currentLiveIndex { lastLiveRefresh = now }
                    finishInitialCarLoadIfReady(at: Date())
                    carReplayError = nil
                    // Start with two playable minutes before the boundary checks.
                    if carLoadedMinuteIndices.count < 2 && index + 1 < availableCount { continue }
                }

                if !live, let _ = index,
                   (firstIndex..<availableCount).contains(where: { !carLoadedMinuteIndices.contains($0) }) {
                    await Task.yield()
                    continue
                }
                if !live, (firstIndex..<availableCount).allSatisfy({ carLoadedMinuteIndices.contains($0) }),
                   let last = latestCarSampleDate {
                    queriedEnding = true
                    foundEndingWindow = true
                    endingProbeDate = last
                }

                // No first/last endpoint exists locally. Boundary requests are
                // bounded to one minute around each probe and
                // always expanded into sequential per-driver requests. Slider
                // bounds remain the first/last observed points in that envelope.
                // They run AFTER the first playable minute; interior windows are 60s.
                if !queriedBeginning {
                    // Start from the first observed useful window when the
                    // scheduled date is far earlier than the actual telemetry.
                    let openingProbe = max(scheduledStart, earliestCarSampleDate ?? firstLapHint ?? scheduledStart)
                    let prefix = try await locationService.fetch(session: session.id, driver: nil,
                        after: openingProbe.addingTimeInterval(-60), before: openingProbe.addingTimeInterval(0.001),
                        transform: transform, baseURL: CircuitLiveTimingConfig.baseURL)
                    try Task.checkCancellation()
                    guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                    mergeCarSamples(prefix)
                    queriedBeginning = true
                    if let first = earliestCarSampleDate {
                        registerCarRange(from: max(first, openingProbe.addingTimeInterval(-60)), to: openingProbe)
                    }
                    finishInitialCarLoadIfReady(at: Date())
                    continue
                }
                let lastLapHint = followLapTiming.laps.compactMap { lap -> Date? in
                    guard let duration = lap.duration,
                          lap.start >= scheduledStart.timeIntervalSince1970,
                          lap.start <= scheduledEnd.timeIntervalSince1970 else { return nil }
                    return Date(timeIntervalSince1970: lap.start + duration)
                }.max()
                // If lap timing arrived later, move an empty tail probe closer
                // to the measured finish instead of scanning hours of no data.
                if !live, !foundEndingWindow, let hint = lastLapHint,
                   let previous = endingProbeDate, hint < previous.addingTimeInterval(-60) {
                    queriedEnding = false
                }
                if !live && !queriedEnding {
                    let endingProbe = lastLapHint ?? scheduledEnd
                    endingProbeDate = endingProbe
                    tailSearchIndex = min(total - 1, max(0,
                        Int(floor(endingProbe.timeIntervalSince(scheduledStart) / minute))))
                    let suffix = try await locationService.fetch(session: session.id, driver: nil,
                        after: endingProbe.addingTimeInterval(-0.001), before: min(endingProbe.addingTimeInterval(60), Date()),
                        transform: transform, baseURL: CircuitLiveTimingConfig.baseURL)
                    try Task.checkCancellation()
                    guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                    mergeCarSamples(suffix)
                    queriedEnding = true
                    if let last = latestCarSampleDate {
                        registerCarRange(from: endingProbe, to: min(last, endingProbe.addingTimeInterval(60)))
                        foundEndingWindow = last >= endingProbe.addingTimeInterval(-0.001)
                    }
                    finishInitialCarLoadIfReady(at: Date())
                    continue
                }
                // An empty suffix means the final point is before the probe.
                // Fetch backwards in small windows until that real final point
                // is known, then resume the normal minute prefetching.
                if !live, !foundEndingWindow, tailSearchIndex >= 0 {
                    let start = scheduledStart.addingTimeInterval(Double(tailSearchIndex) * minute)
                    let end = min(start.addingTimeInterval(minute), endingProbeDate ?? scheduledEnd)
                    if end > start {
                        let values = try await locationService.fetch(session: session.id, driver: nil,
                            after: start.addingTimeInterval(-1), before: end.addingTimeInterval(0.001),
                            transform: transform, baseURL: CircuitLiveTimingConfig.baseURL)
                        try Task.checkCancellation()
                        guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                        mergeCarSamples(values)
                        registerCarRange(from: start.addingTimeInterval(-1), to: end)
                        if end >= start.addingTimeInterval(minute) { carLoadedMinuteIndices.insert(tailSearchIndex) }
                        foundEndingWindow = values.values.contains { !$0.isEmpty }
                        finishInitialCarLoadIfReady(at: Date())
                    }
                    tailSearchIndex -= 1
                    continue
                }

                if !live, queriedBeginning, queriedEnding, foundEndingWindow,
                   (firstIndex..<availableCount).allSatisfy({ carLoadedMinuteIndices.contains($0) }) {
                    // After a live session, refresh its final minute once more to
                    // accept delayed telemetry. This query remains bounded.
                    if !liveTailFinished && now.timeIntervalSince(scheduledEnd) < 30 {
                        try await Task.sleep(for: .seconds(3))
                        let tail = try await locationService.fetch(session: session.id, driver: nil,
                            after: scheduledEnd.addingTimeInterval(-60), before: scheduledEnd.addingTimeInterval(1),
                            transform: transform, baseURL: CircuitLiveTimingConfig.baseURL)
                        try Task.checkCancellation()
                        guard selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
                        mergeCarSamples(tail)
                        liveTailFinished = true
                    }
                    guard let first = earliestCarSampleDate, let last = latestCarSampleDate else {
                        throw CircuitLocationError.message("No positions available for this session.")
                    }
                    replayDataStart = first
                    replayDataEnd = last
                    carDownloadComplete = true
                    carLoadProgress = nil
                    isLoadingCars = false
                    if let cursor = playbackDate {
                        playbackDate = min(last, max(first, cursor))
                        playbackWallClock = Date()
                    }
                    // Le calage définitif peut arriver après les positions chargées avec le repli.
                    if let updates = calibrationUpdates {
                        await withTaskCancellationHandler { await updates.value } onCancel: { updates.cancel() }
                        if let upgrade = pendingTransform, !Task.isCancelled,
                           selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id {
                            reprojectCarSamples(from: transform, to: upgrade)
                        }
                    }
                    return
                }
                if index == nil { try await Task.sleep(for: .milliseconds(200)) }
            }
        } catch {
            guard !Task.isCancelled, selectedCircuitSessionKey == session.id && playbackRequestScope?.id == scope.id else { return }
            carReplayError = error.localizedDescription
            isLoadingCars = false
            carLoadProgress = nil
        }
    }

    /// Calage de la séance : transformation provisoire puis définitive (2026), sinon celle livrée avec l'app.
    /// `fallback` : tant que le serveur n'a rien donné, le calage de repli (année précédente) est émis d'abord.
    func sessionCalibrations(_ session: CircuitSessionOption, circuit: FIACircuit, scope: CircuitDataRequestScope,
        service: CircuitLocationService, fallback: Bool = true) throws -> AsyncThrowingStream<CircuitCalibrationRecord.Transform, Error> {
        if circuit.metadata.year == 2026 && !PrototypeArchiveMode.enabled {
            let points = BSplineEvaluator.sample(spline: circuit.track.spline,samples: 1200)
                .map { SIMD2<Double>(Double($0.x),Double($0.y)) }
            guard let trackLength = circuit.track.officialLengthMeters ?? (circuit.circuitData?.circuitCentrelineLengthKm).map({ $0 * 1000 }),
                  trackLength.isFinite, trackLength > 0 else {
                throw CircuitLocationError.message("Longueur officielle absente des données FIA du serveur.")
            }
            return AsyncThrowingStream { continuation in
                let delivered = OSAllocatedUnfairLock(initialState: false)
                let substitute = Task {
                    guard fallback else { return }
                    do {
                        let value = try await CircuitFallbackCalibration.transform(session: session,
                            circuit: circuit, target: points, trackLengthMeters: trackLength)
                        delivered.withLock { if !$0 { continuation.yield(value) } }
                    } catch {
                        #if DEBUG
                        print("[CircuitCalibration] Fallback unavailable session=\(session.id): \(error)")
                        #endif
                    }
                }
                let task = Task {
                    do {
                        let validated = try await PrototypeSessionCalibration.shared.resolve(
                            session: session, target: points, trackLengthMeters: trackLength,
                            network: scope.network, service: service,
                            onProvisional: { value in delivered.withLock { $0 = true; continuation.yield(value) } })
                        delivered.withLock { $0 = true; continuation.yield(validated) }
                        substitute.cancel()
                        continuation.finish()
                    } catch {
                        await substitute.value
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel(); substitute.cancel() }
            }
        }
        let calibration = try CircuitCalibrationLibrary.nearest(
            circuit: circuit,year: circuitBrowsingYear,circuitKey: session.circuit_key)
        guard let value = calibration.transform else {
            throw CircuitLocationError.message("Calibration transform unavailable.")
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(value)
            continuation.finish()
        }
    }

    @MainActor
    func reprojectCarSamples(
        from old: CircuitCalibrationRecord.Transform,
        to new: CircuitCalibrationRecord.Transform
    ) {
        let a = old.matrix
        let b = new.matrix
        let determinant = a[0][0] * a[1][1] - a[0][1] * a[1][0]
        let xx = (b[0][0] * a[1][1] - b[0][1] * a[1][0]) / determinant
        let xy = (b[0][1] * a[0][0] - b[0][0] * a[0][1]) / determinant
        let yx = (b[1][0] * a[1][1] - b[1][1] * a[1][0]) / determinant
        let yy = (b[1][1] * a[0][0] - b[1][0] * a[0][1]) / determinant
        carSamples = carSamples.mapValues { samples in
            samples.map { sample in
                let x = sample.x - old.translation[0]
                let y = sample.y - old.translation[1]
                return CircuitLocationSample(time: sample.time,
                    x: xx * x + xy * y + new.translation[0],
                    y: yx * x + yy * y + new.translation[1])
            }
        }
        historicalProgress.reset()
        for driver in carSamples.keys { overtakeDetectionCache.invalidate(driver: driver) }
    }

    /// The server can attach telemetry from a different activity block to a
    /// session_key. A key alone does not identify the relevant time span.
    /// Keep the measured block(s) touching this session's scheduled window and
    /// their continuous extensions. Interior gaps/red flags remain on the timeline.
    /// A 30-minute gap OUTSIDE that window separates unrelated recording blocks.
    func isolateSessionLocationBlock() {
        guard let session = selectedCircuitSession,
              let start = session.startDate?.timeIntervalSince1970,
              let advertisedEnd = session.endDate?.timeIntervalSince1970 else { return }
        let end = max(advertisedEnd, recordedTimingEnd?.timeIntervalSince1970 ?? advertisedEnd)
        let separation: TimeInterval = 30 * 60
        var intervals: [(start: TimeInterval, end: TimeInterval)] = []
        for samples in carSamples.values {
            guard let first = samples.first else { continue }
            var a = first.time, b = first.time
            for sample in samples.dropFirst() {
                if sample.time - b > separation { intervals.append((a, b)); a = sample.time }
                b = sample.time
            }
            intervals.append((a, b))
        }
        intervals.sort { $0.start < $1.start }
        var blocks: [(start: TimeInterval, end: TimeInterval)] = []
        for interval in intervals {
            if let previous = blocks.last, interval.start - previous.end <= separation {
                blocks[blocks.count - 1] = (previous.start, max(previous.end, interval.end))
            } else { blocks.append(interval) }
        }
        let relevant = blocks.filter { $0.end >= start && $0.start <= end }
        // An empty result must not start a replay using the preceding day's data.
        guard let first = relevant.first, let last = relevant.last else {
            carSamples = [:]
            replayDataStart = nil; replayDataEnd = nil
            return
        }
        for number in Array(carSamples.keys) {
            carSamples[number] = carSamples[number]?.filter { $0.time >= first.start && $0.time <= last.end }
        }
    }

    func mergeCarSamples(_ updates: [Int: [CircuitLocationSample]]) {
        let performanceSpan = CircuitPerformanceDiagnostics.shared.begin("LocationMerge")
        defer { CircuitPerformanceDiagnostics.shared.end(performanceSpan) }
        for (number, incoming) in updates where !incoming.isEmpty {
            historicalProgress.invalidate(driver: number, samples: incoming)
            overtakeDetectionCache.invalidate(driver: number)
            // Cas courant (minutes qui s'enchaînent) : ajout en place, sans recopier l'historique.
            if let lastTime = carSamples[number]?.last?.time, let firstNew = incoming.first?.time, lastTime < firstNew {
                carSamples[number]?.append(contentsOf: incoming)
                continue
            }
            let old = carSamples[number] ?? []
            var merged: [CircuitLocationSample] = []
            merged.reserveCapacity(old.count + incoming.count)
            // Copy the unchanged prefix in bulk. Only the overlapping tail needs
            // a point-by-point merge when a new minute arrives.
            var lower = 0, upper = old.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if old[middle].time < incoming[0].time { lower = middle + 1 }
                else { upper = middle }
            }
            merged.append(contentsOf: old.prefix(lower))
            var i = lower, j = 0
            while i < old.count || j < incoming.count {
                if j == incoming.count || (i < old.count && old[i].time < incoming[j].time) {
                    merged.append(old[i]); i += 1
                } else if i == old.count || incoming[j].time < old[i].time {
                    if merged.last?.time != incoming[j].time { merged.append(incoming[j]) }
                    j += 1
                } else {
                    if merged.last?.time != incoming[j].time { merged.append(incoming[j]) }
                    i += 1; j += 1
                }
            }
            carSamples[number] = merged
        }
        // Ordinary minute windows inside the session cannot introduce a block
        // from another day. Avoid scanning/copying the entire cache for them.
        // Jamais pendant le direct : une séance prolongée rebalaierait tout le cache à chaque seconde.
        if !isLiveFeedActive, let session = selectedCircuitSession, let start = session.startDate?.timeIntervalSince1970,
           let end = session.endDate?.timeIntervalSince1970,
           updates.values.contains(where: { samples in
               (samples.first.map { $0.time < start } ?? false) || (samples.last.map { $0.time > end } ?? false)
           }) {
            isolateSessionLocationBlock()
        }
        if let first = earliestCarSampleDate, let last = latestCarSampleDate {
            let now = Date()
            let cursor = visiblePlaybackDate(at: now) ?? playbackDate
            replayDataStart = first
            let end = isLiveFeedActive ? max(last, replayDataEnd ?? last) : last
            replayDataEnd = end
            if !isScrubbingSession, let cursor, cursor < first || cursor > end {
                playbackDate = min(end, max(first, cursor))
                playbackWallClock = now
            }
        }
    }

    @ViewBuilder
    var carFeedStatus: some View {
        if selectedCircuitSession != nil {
            HStack(spacing: 6) {
                if let error = carReplayError {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(verbatim: CircuitL10n.text(error))
                    Button {
                        replayRetryGeneration += 1
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(CircuitL10n.text("Retry positions"))
                } else {
                    CircuitLoadingIndicator(diameter: 20, label: "Loading car positions",
                        isLoading: isLoadingCars || !carDownloadComplete || isCarPlaybackBuffering)
                    if CIRCUIT_DEBUG_LOADING && (isLoadingCars || !carDownloadComplete || isCarPlaybackBuffering) {
                        Text(CircuitL10n.format("Cars: %.1f min available", loadedTimelineMinutes))
                            .monospacedDigit()
                    }
                }
            }
            .font(.system(size: 10))
            .foregroundStyle(.white.opacity(0.8))
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    func mergeReplayPositions(_ updates: [CircuitReplayPosition]) {
        let performanceSpan = CircuitPerformanceDiagnostics.shared.begin("PositionsMerge")
        defer { CircuitPerformanceDiagnostics.shared.end(performanceSpan) }
        let grouped = Dictionary(grouping: updates, by: \.driverNumber)
        for (number, values) in grouped {
            let incoming = values.sorted { $0.timestamp < $1.timestamp }
            if let last = replayPositions[number]?.last?.timestamp, let first = incoming.first?.timestamp, last < first,
               zip(incoming, incoming.dropFirst()).allSatisfy({ $0.timestamp < $1.timestamp }) {
                replayPositions[number]?.append(contentsOf: incoming)
                continue
            }
            var byTimestamp: [Date: CircuitReplayPosition] = [:]
            for value in replayPositions[number] ?? [] { byTimestamp[value.timestamp] = value }
            for value in values { byTimestamp[value.timestamp] = value }
            replayPositions[number] = byTimestamp.values.sorted { $0.timestamp < $1.timestamp }
        }
    }

    var raceStartTimestamp: TimeInterval? {
        if let start = replayRaceStart { return start.timeIntervalSince1970 }
        guard let scheduled = selectedCircuitSession?.startDate?.timeIntervalSince1970 else { return nil }
        // Actual timed laps are a fallback if race-control data is unavailable.
        // The scheduled start alone cannot distinguish a delayed start or formation lap.
        return followLapTiming.firstEligibleStart(onOrAfter: scheduled)
    }

    var recordedStartingOrder: [Int: Int] {
        if !replayStartingGrid.isEmpty { return replayStartingGrid }
        guard let session = selectedCircuitSession else { return [:] }
        let cutoff = raceStartTimestamp.map { Date(timeIntervalSince1970: $0) }
            ?? session.startDate
        var initial: [Int: Int] = [:]
        for (driver, events) in replayPositions {
            if let cutoff, let before = timingSample(in: events,
                at: cutoff.timeIntervalSince1970 - 0.001,
                timestamp: { $0.timestamp.timeIntervalSince1970 }) {
                initial[driver] = before.position
            } else if let cutoff, let first = events.first,
                      first.timestamp <= cutoff.addingTimeInterval(30) {
                // An initial message just after the start can fill a missing
                // pre-start record. Later race positions cannot define a grid.
                initial[driver] = first.position
            }
        }
        // Duplicate positions cannot describe a grid. Retain only unambiguous
        // recorded places until the remaining initial messages arrive.
        let frequencies = Dictionary(grouping: initial.keys, by: { initial[$0]! })
        return initial.filter { frequencies[$0.value]?.count == 1 }
    }

    var visiblePenaltyMessages: [CircuitPenaltyMessage] {
        guard let date = visiblePlaybackDate(at: Date()) else { return [] }
        return Array(raceControlHistory.messages(at: date.timeIntervalSince1970))
    }

}
