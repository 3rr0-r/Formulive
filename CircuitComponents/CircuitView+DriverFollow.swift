// CircuitView+DriverFollow.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

// One diagnostic per driver/session at most every two wall-clock seconds,
// plus one recovery line. No console output/state writes when logs are off.
@MainActor
private enum CircuitGDiagnosticLog {
    private struct State {
        var lastPrint: TimeInterval
        var missing: Bool
    }
    private static var states: [String: State] = [:]

    static func record(session: Int?, driver: Int, date: Date?,
                       sample: CircuitAccelerationDisplay?, reasons: [String]) {
        guard CIRCUIT_DEBUG_PERFORMANCE_LOGS else { return }
        let key = "\(session ?? -1)|\(driver)"
        let missing = sample?.longitudinalG == nil || sample?.lateralG == nil
        let previous = states[key]
        let now = ProcessInfo.processInfo.systemUptime
        if let previous, now - previous.lastPrint < 2 { return }
        guard missing || previous?.missing == true else { return }
        func value(_ g: Double?) -> String { g.map { String(format: "%.3f", $0) } ?? "indisponible" }
        let position = date.map { String(format: "%.3f", $0.timeIntervalSince1970) } ?? "aucun"
        let details = reasons.isEmpty ? (missing ? "raison non fournie" : "calcul rétabli") : reasons.joined(separator: " | ")
        print("[CircuitG] \(missing ? "MISSING" : "RECOVERY") session=\(session ?? -1) pilote=\(driver) replay=\(position) xG(long)=\(value(sample?.longitudinalG)) yG(lat)=\(value(sample?.lateralG)) | \(details)")
        if states.count > 64 { states.removeAll(keepingCapacity: true) }
        states[key] = State(lastPrint: now, missing: missing)
    }
}

extension CircuitView {
    func runDriverRetirementFeed() async {
        let identity = "\(selectedCircuitSessionKey ?? -1)|\(String(describing: playbackRequestScope?.id))"
        if driverRetirementScopeID != identity {
            driverRetirementScopeID = identity
            driverRetirementHistory = [:]
        }
        guard isCircuitPageVisible, scenePhase == .active, !isCircuitTransitioning,
              let session = selectedCircuitSession, let scope = playbackRequestScope else { return }
        while !Task.isCancelled {
            do {
                let url = try CircuitLocalURL.make(base: CircuitOpenF1Config.baseURL, endpoint: "driver_status",
                    filters: [URLQueryItem(name: "session_key", value: String(session.id))])
                let rows = try await CircuitLocalHTTP.shared.archivePitDetails([CircuitDriverRetirementWire].self,
                    url: url, network: scope.network)
                try Task.checkCancellation()
                guard selectedCircuitSessionKey == session.id, playbackRequestScope?.id == scope.id else { return }
                if let rows {
                    let fractional = ISO8601DateFormatter()
                    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    let whole = ISO8601DateFormatter()
                    var history: [Int: [CircuitDriverRetirementEvent]] = [:]
                    for row in rows {
                        guard let retired = row.retired,
                              let date = fractional.date(from: row.date) ?? whole.date(from: row.date) else { continue }
                        history[row.driver_number, default: []].append(.init(time: date.timeIntervalSince1970, retired: retired))
                    }
                    for driver in Array(history.keys) { history[driver]?.sort { $0.time < $1.time } }
                    driverRetirementHistory = history
                    if !selectedSessionIsLive { return }
                }
            } catch {
                if Task.isCancelled { return }
                if CIRCUIT_DEBUG_PERFORMANCE_LOGS { print("[CircuitRetired] session=\(session.id): \(error)") }
            }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    var circuitSceneReplay: CircuitSceneReplay? {
        guard let session = selectedCircuitSession, let cursor = playbackDate, let end = carAnimationEnd else { return nil }
        let positions = replayMapPositions
        let teams = Dictionary(uniqueKeysWithValues: replayDrivers.map { driver in
            (driver.id, driver.team_name.map { TeamNameHelper.normalized($0) } ?? "driver-\(driver.id)")
        })
        return CircuitSceneReplay(session: session.id, positions: positions, teams: teams,
            samples: carSamples, colours: carColours, cursor: cursor,
            anchor: playbackWallClock, end: end,
            playing: isSessionPlaying && !isScrubbingSession && !isLoadingCars && !isCarPlaybackBuffering,
            followingLive: followsSessionLive, speed: playbackSpeed,
            retirementHistory: driverRetirementHistory)
    }

    var availableFollowDrivers: Set<Int> {
        guard let date = visiblePlaybackDate(at: Date()) else { return [] }
        return Set(carSamples.keys.filter { number in
            CircuitCarInterpolator.point(in: carSamples[number] ?? [], at: date.timeIntervalSince1970) != nil
        })
    }

    func requestDriverFollow(_ number: Int) {
        guard availableFollowDrivers.contains(number) else { return }
        CircuitPerformanceDiagnostics.shared.noteTransition("StandingsToFollow", expectedDuration: 1.2)
        pendingFollowDriver = number
        // Sheet dismissal completes before the follow camera starts moving.
        isCircuitInfoPresented = false
    }

    func beginDriverFollow(_ number: Int) {
        pendingFollowDriver = nil
        guard selectedCircuitSession != nil, let date = visiblePlaybackDate(at: Date()),
              let values = carSamples[number] else { return }
        let point = CircuitCarInterpolator.point(in: values, at: date.timeIntervalSince1970)
            ?? values.last(where: { $0.time <= date.timeIntervalSince1970 }).map { CGPoint(x: $0.x, y: $0.y) }
        guard let point else { return }
        let diagnostics = CircuitPerformanceDiagnostics.shared
        diagnostics.noteTransition(followedDriverNumber == nil ? "FollowEnter" : "FollowSwitch", expectedDuration: 0.8)
        let setup = diagnostics.begin("FollowSetup")
        defer { diagnostics.end(setup) }
        synchronizeReplayAnchor(at: Date())
        // Start from the currently displayed camera, including an unfinished
        // switch, instead of jumping straight to the new driver's position.
        if let previous = followedDriverNumber, previous != number {
            let now = Date()
            let oldTarget = CircuitCarInterpolator.point(in: carSamples[previous] ?? [], at: date.timeIntervalSince1970) ?? focusPoint
            var origin = oldTarget
            if let start = followCameraTransitionStart, let oldOrigin = followCameraStartPoint {
                let t = CGFloat(min(max(now.timeIntervalSince(start) / 0.55, 0), 1))
                let progress = t * t * (3 - 2 * t)
                origin = CGPoint(x: oldOrigin.x + (oldTarget.x - oldOrigin.x) * progress,
                                 y: oldOrigin.y + (oldTarget.y - oldOrigin.y) * progress)
            }
            followCameraStartPoint = origin
            followCameraTransitionStart = now
        } else {
            followCameraStartPoint = nil
            followCameraTransitionStart = nil
        }
        activeSessionPanel = nil
        isFilterPopoverPresented = false
        focusedMarkerLabel = nil
        if followedDriverNumber == nil { isDriverTelemetryPresented = false }
        isFollowCardExpanded = false
        areFollowNeighboursHidden = false
        followExpansionGeneration = UUID()
        followedDriverNumber = number
        focusPoint = point
        zoomProgress = 0
        paddockPanX = 0
        isPaddockExpanded = false
        garageOpacity = 0
        pitstopOpacity = 0
        withAnimation(.easeInOut(duration: 0.55)) {
            focusScale = min(max(driverFollowZoom, 2), 12)
            focusProgress = 1
        }
        refreshReplayPresentation()
    }

    func focusOnMarker(_ marker: CircuitMarkerHit) {
        // A fixed source position: the cars keep running, the camera never follows.
        if let number = followedDriverNumber, let date = visiblePlaybackDate(at: Date()),
           let point = CircuitCarInterpolator.point(in: carSamples[number] ?? [], at: date.timeIntervalSince1970) {
            focusPoint = point
        }
        isDriverTelemetryPresented = false
        isFollowCardExpanded = false
        areFollowNeighboursHidden = false
        followExpansionGeneration = UUID()
        followedDriverNumber = nil
        expandedFollowInfo = nil
        followCameraStartPoint = nil
        followCameraTransitionStart = nil
        pendingFollowDriver = nil
        followCards = []
        focusedMarkerLabel = marker.label
        isFilterPopoverPresented = false
        withAnimation(.easeInOut(duration: 0.5)) {
            isPaddockExpanded = false
            zoomProgress = 0
            paddockPanX = 0
            garageOpacity = 0
            pitstopOpacity = 0
            focusPoint = marker.source
            focusScale = 4
            focusProgress = 1
        }
    }

    func returnToCircuitOverview(animated: Bool = true) {
        if followedDriverNumber != nil {
            CircuitPerformanceDiagnostics.shared.noteTransition("FollowExit", expectedDuration: animated ? 0.8 : 0.1)
        }
        let setup = CircuitPerformanceDiagnostics.shared.begin("OverviewSetup")
        defer { CircuitPerformanceDiagnostics.shared.end(setup) }
        if let number = followedDriverNumber, let date = visiblePlaybackDate(at: Date()),
           let point = CircuitCarInterpolator.point(in: carSamples[number] ?? [], at: date.timeIntervalSince1970) {
            focusPoint = point
        }
        isDriverTelemetryPresented = false
        isFollowCardExpanded = false
        areFollowNeighboursHidden = false
        followExpansionGeneration = UUID()
        followedDriverNumber = nil
        expandedFollowInfo = nil
        followCameraStartPoint = nil
        followCameraTransitionStart = nil
        pendingFollowDriver = nil
        focusedMarkerLabel = nil
        followCards = []
        followTimingError = nil
        if isPaddockExpanded {
            if animated { closePaddock() }
            else {
                isPaddockExpanded = false
                zoomProgress = 0
                paddockPanX = 0
                garageOpacity = 0
                pitstopOpacity = 0
            }
        }
        if animated {
            withAnimation(.easeInOut(duration: 0.55)) { focusProgress = 0 }
        } else { focusProgress = 0 }
    }

    func dismissSessionMedia() {
        guard activeSessionPanel == .media else { return }
        withAnimation(.easeInOut(duration: 0.2)) { activeSessionPanel = nil }
    }

    func circuitTapGesture(mediaWasOpen: Bool) -> some Gesture {
        // Capture the panel state in this gesture, before either simultaneous
        // tap callback executes. The outer dismissal must not let this same tap
        // also reset the followed-driver camera.
        SpatialTapGesture().onEnded { value in
            if mediaWasOpen {
                dismissSessionMedia()
                return
            }
            handleCircuitTap(value.location)
        }
    }

    func handleCircuitTap(_ screenPoint: CGPoint) {
        if activeSessionPanel == .media && circuitCommandsAreVisible {
            dismissSessionMedia()
            return
        }
        guard !isCircuitTransitioning else { return }
        let snapshot = sceneHitMap.snapshot()
        let point = CGPoint(x: screenPoint.x - snapshot.origin.x, y: screenPoint.y - snapshot.origin.y)
        if let marker = snapshot.markers.reversed().first(where: { $0.contains(point) }) {
            focusOnMarker(marker)
            return
        }
        let onTrack = snapshot.track.strokedPath(StrokeStyle(lineWidth: max(24, snapshot.trackWidth + 14))).contains(point)
        let onPitLane = snapshot.pitLane.strokedPath(StrokeStyle(lineWidth: max(24, snapshot.pitWidth + 14))).contains(point)
        let onGarages = snapshot.garages.contains(point)
        if !isPaddockExpanded && focusProgress < 0.01 && (onGarages || onPitLane) {
            openPaddock()
        } else if !onTrack && !onPitLane && !onGarages {
            returnToCircuitOverview()
        }
    }

    var followZoomMenu: some View {
        AppHapticMenu(items: [2.0, 3.0, 4.0, 6.0, 8.0, 12.0].map { value in
            AppHapticMenuItem(id: String(value), title: CircuitL10n.text("×\(Int(value))"),
                selected: driverFollowZoom == value) { driverFollowZoom = value }
        },
            accessibilityTitle: CircuitL10n.text("Driver follow zoom")) {
            Image(systemName: "arrow.up.left.and.down.right.magnifyingglass")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .modifier(CircuitControlGlass(shape: Circle()))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CircuitL10n.text("Adjust driver follow zoom"))
    }

    var classicFollowCardsNeedRaisedMenu: Bool {
        !usesVerticalCircuitToolbar && isCircuitPageVisible
            && followedDriverNumber != nil
            && (isFollowCardExpanded || followCards.filter { $0.driverNumber >= 0 }.count == 3)
    }

    var driverFollowBubbles: some View {
        VStack(spacing: 6) {
            if let error = followTimingError {
                Text(verbatim: CircuitL10n.text(error))
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .lineLimit(2)
            }
            GeometryReader { geometry in
                followCardsRow(in: geometry.size)
            }
            .frame(height: 94)
        }
        .padding(.horizontal, 12)
        .padding(.trailing, activeSessionPanel == .media && circuitCommandsAreVisible ? 64 : 0)
        .animation(.easeInOut(duration: 0.25), value: activeSessionPanel)
        .animation(.easeInOut(duration: 0.35), value: isFollowCardExpanded)
        .animation(.easeInOut(duration: 0.4), value: followedDriverNumber)
        .animation(.easeInOut(duration: 0.35), value: followCards.map(\.driverNumber))
        .preference(key: AppBottomMenuLiftKey.self,
                    value: classicFollowCardsNeedRaisedMenu ? 110 : 0)
    }

    func followCardsRow(in size: CGSize) -> some View {
        let cards: [CircuitFollowCard] = followCards.filter { $0.driverNumber >= 0 }
        let centreIndex: Int = cards.firstIndex { $0.driverNumber == followedDriverNumber } ?? 0
        return ZStack(alignment: .topLeading) {
            ForEach(cards) { card in
                let index: Int = cards.firstIndex { $0.id == card.id } ?? 0
                let layout = CircuitFollowCardLayout(index: index, centreIndex: centreIndex,
                    count: cards.count, containerWidth: size.width,
                    selected: card.driverNumber == followedDriverNumber, expanded: isFollowCardExpanded,
                    fixedSlots: !usesVerticalCircuitToolbar)
                followCardButton(card, layout: layout, containerWidth: size.width)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    func followCardButton(_ card: CircuitFollowCard, layout: CircuitFollowCardLayout,
                                  containerWidth: CGFloat) -> some View {
        let label: String = followCardAccessibilityLabel(card, selected: layout.selected)
        let transition: AnyTransition = followCardTransition(containerWidth: containerWidth)
        return ZStack(alignment: .bottomLeading) {
            followCardButtonLabel(card, layout: layout)
                .contentShape(RoundedRectangle(cornerRadius: 18))
                .onTapGesture { AppHaptics.shared.play(.tap); handleFollowCardTap(card, selected: layout.selected, isAhead: layout.isAhead) }
                .accessibilityLabel(CircuitL10n.text(label))
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { AppHaptics.shared.play(.tap); handleFollowCardTap(card, selected: layout.selected, isAhead: layout.isAhead) }
            if layout.selected && isFollowCardExpanded {
                HStack(spacing: 0) {
                    Button {
                        AppHaptics.shared.play(.tap)
                        withAnimation(.easeInOut(duration: 0.25)) { isDriverTelemetryPresented.toggle() }
                    } label: {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(isDriverTelemetryPresented ? Color.green : Color.white)
                            .frame(width: 30, height: 30)
                            .contentShape(Circle())
                    }
                    .accessibilityLabel(CircuitL10n.text(isDriverTelemetryPresented ? "Close driver telemetry" : "Show driver telemetry"))
                    Spacer(minLength: 0)
                    CircuitDriverAlertBadge(alert: raceControlState.drivers[card.driverNumber], interactive: true,
                        driverNumber: card.driverNumber,
                        trackLimitCount: raceControlState.trackLimitCounts[card.driverNumber] ?? 0,
                        messages: driverDecisionMessages(card.driverNumber))
                        .frame(width: 30, height: 30)
                }
                .frame(width: max(60, (layout.width - 32) * 0.29))
                .padding(.leading, 12).padding(.bottom, 6)
            }
        }
        .buttonStyle(.plain)
        .zIndex(layout.selected ? 2.0 : 0.0)
        .position(layout.position)
        .allowsHitTesting(!isFollowCardExpanded || layout.selected)
        .accessibilityHidden(isFollowCardExpanded && !layout.selected)
        .transition(transition)
    }

    @ViewBuilder
    func followCardButtonLabel(_ card: CircuitFollowCard, layout: CircuitFollowCardLayout) -> some View {
        if layout.selected || !areFollowNeighboursHidden {
            followDriverBubble(card, role: layout.role, selected: layout.selected)
                .frame(width: layout.width, height: 94)
        } else {
            Color.clear.frame(width: layout.width, height: 94)
        }
    }

    func followCardAccessibilityLabel(_ card: CircuitFollowCard, selected: Bool) -> String {
        if !selected { return CircuitL10n.format("Follow %@", card.acronym) }
        if isDriverTelemetryPresented { return "Collapse driver information and close telemetry" }
        return isFollowCardExpanded ? "Collapse followed driver information" : "Expand followed driver information"
    }

    func followCardTransition(containerWidth: CGFloat) -> AnyTransition {
        let distance: CGFloat = followCardTravelDirection * (containerWidth + 32)
        let insertion: AnyTransition = .offset(x: distance).combined(with: .opacity)
        let removal: AnyTransition = .offset(x: -distance).combined(with: .opacity)
        return .asymmetric(insertion: insertion, removal: removal)
    }

    func handleFollowCardTap(_ card: CircuitFollowCard, selected: Bool, isAhead: Bool) {
        if !selected {
            guard availableFollowDrivers.contains(card.driverNumber) else { return }
            followCardTravelDirection = isAhead ? 1 : -1
            withAnimation(.easeInOut(duration: 0.4)) { beginDriverFollow(card.driverNumber) }
            return
        }
        let expand: Bool = !isFollowCardExpanded
        let generation = UUID()
        followExpansionGeneration = generation
        areFollowNeighboursHidden = false
        withAnimation(.easeInOut(duration: 0.35), completionCriteria: .removed) {
            if !expand { isDriverTelemetryPresented = false }
            isFollowCardExpanded = expand
            // Populate before the expanded card's first animated frame.
            if expand { rebuildFollowCards() }
        } completion: {
            guard followExpansionGeneration == generation, isFollowCardExpanded, expand else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) { areFollowNeighboursHidden = true }
        }
    }

    @ViewBuilder
    func followDriverBubble(_ card: CircuitFollowCard?, role: String, selected: Bool) -> some View {
        if selected && isFollowCardExpanded, let info = expandedFollowInfo, info.driver == card?.driverNumber {
            expandedDriverBubble(info)
        } else {
            VStack(spacing: 4) {
                HStack(alignment: .bottom, spacing: 4) {
                    CircuitTrackLimitDots(
                        count: card.map { raceControlState.trackLimitCounts[$0.driverNumber] ?? 0 } ?? 0,
                        teamColour: Color(uiColor: UIColor(hex: card?.teamColour ?? "777777")))
                        .frame(width: 5, height: 23, alignment: .bottom)
                        .padding(.bottom, 4)
                    VStack(spacing: 4) {
                        HStack(spacing: 2) {
                            Text(verbatim: CircuitL10n.text(role)).font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.55))
                                .lineLimit(1).minimumScaleFactor(0.6)
                            Spacer(minLength: 1)
                            CircuitCompactDriverPenaltyIndicator(
                                alert: card.flatMap { raceControlState.drivers[$0.driverNumber] },
                                seconds: card.map { raceControlState.pendingPenaltySeconds[$0.driverNumber] ?? 0 } ?? 0)
                        }
                        Text(verbatim: CircuitL10n.text(card.map { ($0.position.map { "P\($0) " } ?? "") + $0.acronym } ?? "—"))
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity)
                    }
                }
                if selected {
                    VStack(spacing: 5) {
                        sectorStrip(card?.sectors ?? Array(repeating: .waiting, count: 3), labelled: true)
                            .id("\(card?.driverNumber ?? -1)|\(card?.sectorLap ?? -1)")
                            .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                                    removal: .move(edge: .bottom).combined(with: .opacity)))
                        sectorStrip(card?.secondarySectors ?? Array(repeating: .waiting, count: 3), labelled: false)
                            .id("small|\(card?.driverNumber ?? -1)|\(card?.secondaryLap ?? -1)")
                            .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity),
                                                    removal: .move(edge: .bottom).combined(with: .opacity)))
                    }
                    .frame(height: 27).clipped()
                    .animation(.easeInOut(duration: 0.3), value: card?.sectorLap)
                    .animation(.easeInOut(duration: 0.3), value: card?.secondaryLap)
                } else {
                    Text(verbatim: CircuitL10n.text(card?.gap ?? "—"))
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(verbatim: CircuitL10n.text(card?.gapTitle ?? " ")).font(.system(size: 8)).foregroundStyle(.white.opacity(0.5))
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .frame(maxWidth: .infinity).frame(height: 94)
            .modifier(CircuitControlGlass(shape: RoundedRectangle(cornerRadius: 18)))
        }
    }

    var driverTelemetryIsVisible: Bool {
        followedDriverNumber != nil && isFollowCardExpanded && isDriverTelemetryPresented
    }

    var recordedTimingEnd: Date? {
        followLapTiming.laps.compactMap { lap -> TimeInterval? in
            guard let duration = lap.duration, duration > 0 else { return nil }
            return lap.start + duration
        }.max().map { Date(timeIntervalSince1970: $0).addingTimeInterval(60) }
    }

    /// Latch the gap at the last reconstructed OT D crossing. Evaluate the
    /// historical interval at that line, never the instantaneous current gap.
    func driverOvertakeEstimate(driver: Int, at now: Date) -> Bool? {
        guard let session = selectedCircuitSession,
              ["race", "sprint"].contains(session.session_name.lowercased()),
              let circuit = displayedCircuit ?? selectedCircuit,
              let start = raceStartTimestamp,
              let marker = overtakeGeometries.first(where: { $0.id == "overtake-detection" }),
              let cursor = visiblePlaybackDate(at: now) else { return nil }
        overtakeDetectionCache.configure(session: session.id, geometry: circuitGeometryRevision,
            start: start, marker: marker, track: trackPoints,
            lengthKm: circuit.circuitData?.circuitCentrelineLengthKm)
        return overtakeDetectionCache.availability(driver: driver, samples: carSamples[driver] ?? [],
            at: cursor.timeIntervalSince1970) { crossing in
                let position = timingSample(in: replayPositions[driver] ?? [], at: crossing,
                    timestamp: { $0.timestamp.timeIntervalSince1970 })?.position
                let interval = intervalAtCursor(for: driver, time: crossing)
                if let interval, interval.time < start { return nil }
                return CircuitOvertakeEstimate.available(position: position, gap: interval?.gap?.number)
            }
    }

    func driverTelemetrySample(driver: Int, at now: Date) -> CircuitTelemetryDisplay? {
        guard let date = visiblePlaybackDate(at: now) else { return nil }
        return CircuitTelemetryInterpolation.sample(sessionTelemetry[driver] ?? [], at: date.timeIntervalSince1970)
    }

    func driverAccelerationSample(driver: Int, at now: Date) -> CircuitAccelerationDisplay? {
        guard let date = visiblePlaybackDate(at: now) else {
            CircuitGDiagnosticLog.record(session: selectedCircuitSession?.id, driver: driver,
                date: nil, sample: nil, reasons: ["xG/yG: aucun curseur de lecture disponible"])
            return nil
        }
        let circuit = displayedCircuit ?? selectedCircuit
        let length = circuit?.track.officialLengthMeters
            ?? (circuit?.circuitData?.circuitCentrelineLengthKm).map { $0 * 1000 }
        var reasons: [String] = []
        let diagnostic: ((String) -> Void)?
        if CIRCUIT_DEBUG_PERFORMANCE_LOGS { diagnostic = { reasons.append($0) } }
        else { diagnostic = nil }
        let result = CircuitAccelerationEstimator.sample(telemetry: sessionTelemetry[driver] ?? [],
            locations: carSamples[driver] ?? [], at: date.timeIntervalSince1970,
            track: trackPoints, pitLane: pitLanePoints,
            trackLengthMetres: length, diagnostic: diagnostic)
        CircuitGDiagnosticLog.record(session: selectedCircuitSession?.id, driver: driver,
            date: date, sample: result, reasons: reasons)
        return result
    }

    func expandedDriverBubble(_ info: CircuitExpandedDriverInfo) -> some View {
        GeometryReader { geometry in
            let available = max(1, geometry.size.width - 32)
            let identityWidth = available * 0.29
            let sectorWidth = available * 0.28
            HStack(spacing: 8) {
                VStack(spacing: 4) {
                    HStack(spacing: 5) {
                        Circle().fill(Color(uiColor: UIColor(hex: info.teamColour))).frame(width: 6, height: 6)
                        Text(verbatim: CircuitL10n.text(info.position.map { "P\($0)" } ?? "—"))
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                    }
                    Text(verbatim: info.fullName)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(2).minimumScaleFactor(0.35).allowsTightening(true)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
                .frame(width: identityWidth, height: 50, alignment: .top)
                .frame(height: 74, alignment: .top)
                .overlay(alignment: .bottom) {
                    Text(verbatim: CircuitL10n.text("#\(info.driver)"))
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.bottom, 4)
                }
                Divider().frame(height: 62)
                CircuitExpandedSectorSection(info: info)
                    .frame(width: sectorWidth, height: 74)
                Divider().frame(height: 62)
                CircuitDriverMetricCarousel(driver: info.driver, pages: info.pages)
                    .id(info.driver)
                    .frame(maxWidth: .infinity).frame(height: 74)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .foregroundStyle(.white)
        }
        .frame(height: 94)
        .modifier(CircuitControlGlass(shape: RoundedRectangle(cornerRadius: 18)))
    }

    func sectorStrip(_ sectors: [CircuitSectorColour], labelled: Bool) -> some View {
        HStack(spacing: labelled ? 4 : 2) {
            ForEach(0..<3, id: \.self) { index in
                let status = sectors.indices.contains(index) ? sectors[index] : .waiting
                Capsule().fill(status.colour)
                    .frame(maxWidth: .infinity).frame(height: labelled ? 17 : 4)
                    .overlay {
                        if labelled {
                            Text(verbatim: CircuitL10n.text("S\(index + 1)")).font(.system(size: 8, weight: .bold))
                                .foregroundStyle(status == .waiting ? Color.white.opacity(0.6) : Color.black)
                        }
                    }
                    .animation(.easeInOut(duration: 0.35), value: status)
                    .accessibilityLabel(CircuitL10n.format("Sector %lld : %@", index + 1, CircuitL10n.text(status.title)))
            }
        }
    }

}
