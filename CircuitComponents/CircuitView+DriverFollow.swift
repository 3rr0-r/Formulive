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
        #if DEBUG
        print("[CircuitG] \(missing ? "MISSING" : "RECOVERY") session=\(session ?? -1) pilote=\(driver) replay=\(position) xG(long)=\(value(sample?.longitudinalG)) yG(lat)=\(value(sample?.lateralG)) | \(details)")
        #endif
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
        guard isCircuitPageVisible, scenePhase != .background, !isCircuitTransitioning,
              let session = selectedCircuitSession, let scope = playbackRequestScope,
              liveStatus?.session != session.id else { return } // en direct : alimenté par le flux
        while !Task.isCancelled {
            do {
                let url = try CircuitLocalURL.make(base: CircuitLiveTimingConfig.baseURL, endpoint: "driver_status",
                    filters: [URLQueryItem(name: "session_key", value: String(session.id))])
                let rows = try await CircuitLocalHTTP.shared.archivePitDetails([CircuitDriverRetirementWire].self,
                    url: url, network: scope.network)
                try Task.checkCancellation()
                guard selectedCircuitSessionKey == session.id, playbackRequestScope?.id == scope.id else { return }
                if let rows {
                    var history: [Int: [CircuitDriverRetirementEvent]] = [:]
                    for row in rows {
                        guard let retired = row.retired,
                              let date = AppISO8601.parse(row.date) else { continue }
                        history[row.driver_number, default: []].append(.init(time: date.timeIntervalSince1970, retired: retired))
                    }
                    for driver in Array(history.keys) { history[driver]?.sort { $0.time < $1.time } }
                    driverRetirementHistory = history
                    if !selectedSessionIsLive { return }
                }
            } catch {
                if Task.isCancelled { return }
                if CIRCUIT_DEBUG_PERFORMANCE_LOGS { appLog("[CircuitRetired] session=\(session.id): \(error)") }
            }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    var circuitSceneReplay: CircuitSceneReplay? {
        guard let session = selectedCircuitSession, let cursor = playbackDate, let end = carAnimationEnd else { return nil }
        let positions = replayMapPositions
        let teams = Dictionary(lastWins: replayDrivers.map { driver in
            (driver.id, driver.team_name.map { TeamNameHelper.normalized($0) } ?? "driver-\(driver.id)")
        })
        return CircuitSceneReplay(session: session.id, positions: positions, teams: teams,
            samples: carSamples, colours: carColours, cursor: cursor,
            anchor: playbackWallClock, end: end,
            playing: isSessionPlaying && !isScrubbingSession && !isLoadingCars && !isCarPlaybackBuffering,
            followingLive: followsSessionLive, speed: playbackSpeed,
            retirementHistory: driverRetirementHistory, liveDelay: liveDelay)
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

    /// Appui long (0,5 s) sur une pastille de la carte : vibration, léger zoom, puis déplacement
    /// limité à quelques points autour de sa position d'origine.
    var markerDragGesture: some Gesture {
        LongPressGesture(minimumDuration: 0.5)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .onChanged { value in
                guard case .second(true, let drag?) = value, !isCircuitTransitioning else { return }
                if markerGrab == nil {
                    let snapshot = sceneHitMap.snapshot()
                    let point = CGPoint(x: drag.startLocation.x - snapshot.origin.x, y: drag.startLocation.y - snapshot.origin.y)
                    guard let marker = snapshot.markers.reversed().first(where: { $0.isLabel && $0.rect.contains(point) }) else { return }
                    markerGrab = (marker.label, sceneHitMap.offset(marker.label), drag.startLocation)
                    sceneHitMap.setGrabbed(marker.label)
                    AppHaptics.shared.play(.snap)
                }
                guard let grab = markerGrab else { return }
                sceneHitMap.setOffset(grab.key, CGSize(
                    width: grab.startOffset.width + drag.location.x - grab.startPoint.x,
                    height: grab.startOffset.height + drag.location.y - grab.startPoint.y), maxRadius: .infinity)
                markerRevision &+= 1
            }
            .onEnded { _ in
                guard markerGrab != nil else { return }
                markerGrab = nil
                sceneHitMap.setGrabbed(nil)
                markerRevision &+= 1
            }
    }

    func handleCircuitTap(_ screenPoint: CGPoint) {
        if activeSessionPanel == .media && circuitCommandsAreVisible {
            dismissSessionMedia()
            return
        }
        guard !isCircuitTransitioning else { return }
        // Le relâchement d'un déplacement de pastille ne doit pas compter comme un tap.
        if CACurrentMediaTime() - sceneHitMap.lastGrabEnd < 0.4 { return }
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
              session.isRace,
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
        let race = (selectedCircuitSession?.isRace ?? false)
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
        let race = (selectedCircuitSession?.isRace ?? false)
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
            guard selectedCircuitSessionKey == session, isCircuitPageVisible, scenePhase != .background else { return }
            guard (selectedCircuitSession?.isRace ?? false) else { return }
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
                        guard selectedCircuitSessionKey == session, isCircuitPageVisible, scenePhase != .background else { return }
                        // The card admission checks timestamp, lap and expiry
                        // against the current cursor, including a seek during fetch.
                        strategyForecasts = latest.filter { $0.session_key == session }
                        refreshReplayPresentation()
                    } catch {
                        if Task.isCancelled { return }
                        #if DEBUG
                        print("⚠️ Strategy forecasts: \(error.localizedDescription)")
                        #endif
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
