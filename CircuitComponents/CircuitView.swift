// CircuitView.swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

nonisolated let CIRCUIT_DEBUG_PERFORMANCE = true
nonisolated let CIRCUIT_DEBUG_PERFORMANCE_LOGS = true
nonisolated let CIRCUIT_TARGET_FPS: Double = 120
nonisolated let circuitComparisonLeadIn: TimeInterval = 10

struct CircuitView: View {
    @Environment(\.circuitLapComparison) private var lapComparison
    @State private var lapComparisonSamples: [Int: [CircuitLocationSample]] = [:]
    @State private var lapComparisonBounds: CGRect = .null
    @State private var lapComparisonError: String?
    @State private var lapComparisonRetry = 0
    @State private var lapComparisonCircuit: FIACircuit?
    @State private var lapComparisonGPSError: String?
    @State private var lapComparisonGPSRetry = 0
    @State private var lapComparisonZoom: Double? = 1
    @Environment(\.appBottomMenuTrailingSpace) private var appBottomMenuTrailingSpace
    @Environment(\.appBottomMenuBottomSpace) private var appBottomMenuBottomSpace
    @Environment(\.appBottomControlsOffset) private var appBottomControlsOffset
    @Environment(\.appBottomFilterPadding) private var appBottomFilterPadding
    @Environment(\.horizontalSizeClass) private var circuitHorizontalSizeClass
    @State var usesVerticalCircuitToolbar = false
    @State var duoCircuitFooterHeight: CGFloat = 44
    @State var duoCircuitRailBottom: CGFloat = 0
    @StateObject private var duoFactsNavigation = CircuitDuoFactsRouter()
    @Environment(\EnvironmentValues.appDuoControlsMargin) private var duoControlsMargin: CGFloat
    private var topControlsHorizontalMargin: CGFloat { usesVerticalCircuitToolbar ? duoControlsMargin : 8 }
    private var topControlsVerticalMargin: CGFloat { usesVerticalCircuitToolbar ? duoControlsMargin : 4 }

    @AppStorage("prototype3DEnabled") var prototype3DEnabled = true
    @State var circuitSceneMode: CircuitSceneMode = .twoD
    @State var circuitSwitchWas3D = false
    @State var circuit3DExitFinished = false
    @State var prototype3DError: String?
    @State var prototype2DMapError: String?
    @State var prototype3DWasRequested = false
    @Environment(\.scenePhase) var scenePhase
    @State var isCircuitPageVisible = false
    // Jouée une seule fois après le premier chargement, jamais réinitialisée
    // par une sélection de circuit ou par l'ouverture du menu global.
    @State private var haveCircuitControlsAppeared = false
    @AppStorage("appLanguage") var circuitAppLanguage = "system"
    @Environment(F1Selection.self) var f1Selection

    @AppStorage("circuitRealisticSunlight") var realisticSunlight = false
    @State var solarClock = M3DSolarClock()
    @State var isSolarTimePresented = false
    @State private var downloadedAssetsRevision = UUID()
    @State var availableCircuits: [FIACircuit] = []
    @State var circuitCalendarDates: [Int: [String: Date]] = [:]

    var chronologicalCircuits: [FIACircuit] {
        let dates: [String: Date] = circuitCalendarDates[circuitBrowsingYear] ?? [:]
        var entries: [(circuit: FIACircuit, index: Int, date: Date)] = []
        for (index, circuit) in availableCircuits.enumerated() {
            let identifier: String = circuitIdentifier(circuit)
            let date: Date = dates[identifier] ?? Date.distantFuture
            entries.append((circuit: circuit, index: index, date: date))
        }
        entries.sort { first, second in
            if first.date == second.date { return first.index < second.index }
            return first.date < second.date
        }
        return entries.map { $0.circuit }
    }

    @MainActor
    func loadCircuitCalendar() async {
        let year = circuitBrowsingYear
        var delay: Double = 10
        while !Task.isCancelled, isCircuitPageVisible, scenePhase == .active, year == circuitBrowsingYear {
            if await loadCircuitCalendarPass() { return }
            guard !Task.isCancelled, year == circuitBrowsingYear else { return }
            #if DEBUG
            print("Circuit calendar \(year): new attempt in \(Int(delay)) s")
            #endif
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            delay = min(delay * 2, CIRCUIT_METADATA_RETRY_MAX_SECONDS)
        }
    }

    @MainActor
    func loadCircuitCalendarPass() async -> Bool {
        let year = circuitBrowsingYear
        guard !availableCircuits.isEmpty else { return true }
        var requestsFailed = false
        var dates = circuitCalendarDates[year] ?? [:]
        do {
            let meetings = try await fetchCircuitSessionOptions([CircuitMeetingOption].self,
                endpoint: "meetings", filters: ["year": String(year)])
            try Task.checkCancellation()
            for meeting in meetings where meeting.is_cancelled != true {
                guard normalizedSessionEvent(meeting.meeting_name).contains("grandprix"),
                      let date = meeting.startDate else { continue }
                let event = normalizedSessionEvent(meeting.meeting_name)
                let exactEvent = availableCircuits.filter { normalizedSessionEvent($0.metadata.event) == event }
                let matched: FIACircuit?
                if let sameYear = exactEvent.first(where: { $0.metadata.year == year }) { matched = sameYear }
                else if let first = exactEvent.first { matched = first }
                else { matched = circuitForMeeting(meeting, year: year) }
                guard let matched else { continue }
                for circuit in availableCircuits where
                    CircuitIdentityResolver.normalized(circuit.metadata.circuit)
                        == CircuitIdentityResolver.normalized(matched.metadata.circuit) {
                    let id = circuitIdentifier(circuit)
                    dates[id] = min(dates[id] ?? date, date)
                }
            }
        } catch {
            if Task.isCancelled { return true }
            requestsFailed = true
            print("Circuit calendar \(year): \(error)")
        }
        if dates.count < availableCircuits.count {
            do {
                let annual: [CircuitSessionOption] = try await fetchCircuitSessionOptions([CircuitSessionOption].self,
                    endpoint: "sessions", filters: ["year": String(year)])
                try Task.checkCancellation()
                let groups: [Int: [CircuitSessionOption]] = Dictionary(grouping: annual, by: { $0.meeting_key })
                for group in groups.values {
                    guard group.contains(where: { $0.session_name.lowercased() == "race" }),
                          let date = group.compactMap({ $0.startDate }).min() else { continue }
                    let query = CircuitIdentityDescriptor(
                        names: group.flatMap { [$0.location, $0.circuit_short_name].compactMap { $0 } },
                        circuitKey: group.first?.circuit_key, meetingKey: group.first?.meeting_key, year: year)
                    for circuit in availableCircuits where dates[circuitIdentifier(circuit)] == nil {
                        let identity = CircuitCalibrationLibrary.identity(for: circuit, year: year)
                        if CircuitIdentityResolver.score(query, identity) != nil {
                            dates[circuitIdentifier(circuit)] = date
                        }
                    }
                }
            } catch {
                if Task.isCancelled { return true }
                requestsFailed = true
                print("Circuit session calendar \(year): \(error)")
            }
        }
        guard !Task.isCancelled, year == circuitBrowsingYear else { return true }
        if !dates.isEmpty { circuitCalendarDates[year] = dates }
        print("Circuit calendar \(year): \(dates.count)/\(availableCircuits.count) dated circuits")
        for circuit in availableCircuits where dates[circuitIdentifier(circuit)] == nil {
            print("Circuit calendar missing date: \(circuit.metadata.event) / \(circuit.metadata.circuit)")
        }
        return !requestsFailed
    }

    @State var selectedCircuitID: String?
    enum SessionPanel: Equatable { case media }
    @State var activeSessionPanel: SessionPanel?
    @State var mediaControlsRect: CGRect = .zero
    @State var playbackDate: Date?
    @State var playbackWallClock = Date()
    @State var isSessionPlaying = false
    @State var playbackSpeed: Double = 1
    @StateObject var sessionWeather = CircuitSessionWeatherStore()
    @State var isSessionWeatherPresented = false
    @State var isSessionWeatherVisible = false
    @State var circuitBottomSelectorsHeight: CGFloat = 44
    @State var isSpeedEditorOpen = false
    @State var followsSessionLive = false
    @State var isScrubbingSession = false
    @State var resumeAfterScrubbing = false
    @State var replayDrivers: [CircuitReplayDriver] = []
    @State var replayPositions: [Int: [CircuitReplayPosition]] = [:]
    @State var areCircuitControlsVisible = true
    @State var replayStartingGrid: [Int: Int] = [:]
    @State var replayRaceStart: Date?
    @State var replayStandings: [CircuitReplayStanding] = []
    @State var replayMapPositions: [Int: Int] = [:]
    @State var driverFollowStandings: [CircuitReplayStanding] = []
    @State var isLoadingReplay = false
    @State var replayError: String?
    @State var replayLastUpdate: Date?
    @State var replayRetryGeneration = 0
    @State var playbackSessionIdentity: Int?
    @State var playbackSourceSessionIdentity: Int?
    @State var playbackSourceSelection = UUID()
    @State var driverRetirementHistory: [Int: [CircuitDriverRetirementEvent]] = [:]
    @State var driverRetirementScopeID = ""
    @State var carSamples: [Int: [CircuitLocationSample]] = [:]
    @State var replayDataStart: Date?
    @State var replayDataEnd: Date?
    @State var replayScrubRange: DateInterval?
    @State var replayScrubShowsReturnToLive = false
    @State var isLoadingCars = false
    @State var carLoadProgress: String?
    @State var carReplayError: String?
    @State var carLoadedRanges: [DateInterval] = []
    @State var carLoadedMinuteIndices: Set<Int> = []
    @State var carDownloadComplete = false
    @State var hasPlaybackInteraction = false

    @AppStorage("circuitDriverFollowZoom") var driverFollowZoom = 4.0
    @State var sceneHitMap = CircuitSceneHitMap()
    @State var focusProgress: Double = 0
    @State var focusPoint: CGPoint = .zero
    @State var focusScale: Double = 4
    @State var followedDriverNumber: Int?
    @State var pendingFollowDriver: Int?
    @State var focusedMarkerLabel: String?
    @State var telemetryPanelHeight: CGFloat = 104
    @State var isPenaltiesPresented = false
    @State var penaltiesUnread = false
    @State var lastPenaltyID: String?
    @State var lapCounterHistory = CircuitLapCounterHistory(laps: [])
    @State var raceControlHistory = CircuitRaceControlHistory(events: [])
    @State var raceControlState = CircuitRaceControlState()
    @State var followLapTiming = CircuitLapTiming(laps: [], sectors: [])
    @State var followMiniSectors: [Int: [CircuitMiniSectorEvent]] = [:]
    @State var lastMiniSectorDiagnostic: String = ""
    @State var sessionIntervals: [Int: [CircuitIntervalEvent]] = [:]
    @State var sessionProgress: [CircuitSessionProgressWire] = []
    @State var sessionTyres: [Int: [CircuitTyreEvent]] = [:]
    @State var nativeTyresLoaded = false
    @State var isDriverTelemetryPresented = false
    @State var sessionStints: [CircuitStintWire] = []
    @State var sessionPits: [CircuitPitEvent] = []
    @StateObject var pitDetails = CircuitPitDetailsStore()
    @State var isPitLanePresented = false
    @State var showsPitLaneHistory = false
    @State var pitLaneContentHeight: CGFloat = 100
    @State var pitLaneSheetBottomInset: CGFloat = 0
    @State var sessionTelemetry: [Int: [CircuitTelemetryEvent]] = [:]
    @State var standingsColumn: CircuitStandingsColumn = .interval
    @State var stintsLoaded = false
    @State var pitsLoaded = false
    @State var followTimingSession: Int?
    @State var followLapsFetchedAt: Date?
    @State var followTimingError: String?
    @State var followCards: [CircuitFollowCard] = []
    @State var isFollowCardExpanded = false
    @State var expandedFollowInfo: CircuitExpandedDriverInfo?
    @State var strategyForecasts: [CircuitUndercutForecast] = CircuitUndercutForecastLibrary.forecasts
    @State var areFollowNeighboursHidden = false
    @State var followExpansionGeneration = UUID()
    @State var followCardTravelDirection: CGFloat = 1
    @State var followCameraStartPoint: CGPoint?
    @State var followCameraTransitionStart: Date?

    @State var playbackRequestScope: CircuitDataRequestScope?
    @State var catalogRequestScope: CircuitDataRequestScope?
    @State var circuitSessionsRetryGeneration = 0
    @State var circuitSessionsLoadedRequestID: String?
    @State var circuitSessionsLoadedGeneration = -1
    @State var gridPresentation = CircuitGridPresentation()
    @State var selectedCircuitSessionKey: Int?
    @State var circuitSessions: [CircuitSessionOption] = []
    @State var isLoadingCircuitSessions = false
    @State var circuitSessionsError: String?
    @State var circuitBrowsingYear = PrototypeArchiveMode.year

    var selectedCircuitSession: CircuitSessionOption? {
        circuitSessions.first { $0.session_key == selectedCircuitSessionKey }
    }

    var circuitBrowsingYears: [Int] {
        let currentYear = Calendar.current.component(.year, from: Date())
        let latestJSONYear = availableCircuits.map(\.metadata.year).max() ?? currentYear
        return Array(2023...min(2026, max(currentYear, latestJSONYear))).sorted(by: >)
    }

    var circuitSessionsRequestID: String {
        "\(selectedCircuitID ?? "")|\(circuitBrowsingYear)"
    }

    // Circuit installé, distinct de la sélection pendant le changement.
    @State var displayedCircuitID: String?
    @State var isCircuitTransitioning = false
    @State var circuitSwitchPresentation = CircuitSwitchPresentation()
    @State var circuitSwitchTask: Task<Void, Never>?

    @State var activeFilters: Set<CircuitOverlayFilter> = []
    @State var isFilterPopoverPresented = false
    @State var sectorProgress: Double = 0
    @State var straightModeProgress: Double = 0
    @State var controlLineProgress: Double = 0
    @State var cornerProgress: Double = 0
    @State var speedTrapProgress: Double = 0
    @State var overtakeProgress: Double = 0
    @State var teamColoursHex: [String: String] = [:]

    @State var geographicMap: CircuitPreparedMap?
    @State var geographicMapOpacity: Double = 0
    @State var geographicMapReveal: Double = 0
    @State var circuitGeometryRevision = UUID()
    @State var historicalProgress = CircuitHistoricalProgressCache()
    @State var overtakeDetectionCache = CircuitOvertakeDetectionCache()
    @State var trackPoints: [CGPoint] = []
    @State var trackGapProjector: CircuitTrackProgressProjector?
    @State var circuitRaceDirection: Double = 1
    @State var pitLanePoints: [CGPoint] = []
    @State var pitFacilities: PitFacilities?
    @State var garageGroups: [GarageGroup] = []
    @State var garageDisplayOffset: CGSize = .zero

    @State var sectorGeometries: [SectorOverlayGeometry] = []
    @State var straightModeGeometries: [StraightModeOverlayGeometry] = []
    @State var controlLineGeometry: MarkerOverlayGeometry?
    @State var cornerGeometries: [MarkerOverlayGeometry] = []
    @State var speedTrapGeometry: MarkerOverlayGeometry?
    @State var overtakeGeometries: [MarkerOverlayGeometry] = []

    @State var trackDrawProgress: Double = 0
    @State var pitLaneDrawProgress: Double = 0
    @State var paddockOpacity: Double = 0
    @State var isPaddockExpanded = false
    @State var zoomProgress: Double = 0
    @State var paddockPanX: CGFloat = 0
    @State var dragStartPanX: CGFloat = 0
    @State var isDraggingPaddock = false
    @State var garageOpacity: Double = 0
    @State var pitstopOpacity: Double = 0
    @State var errorMessage: String?

    @State var isCircuitInfoPresented = false
    @State var circuitInfoDetent: PresentationDetent = .medium
    @State var circuitViewportSize: CGSize = .zero
    @State var circuitInfoSceneRect: CGRect?
    @State var circuitFactsCatalog: CircuitFactsCollection?
    @State var circuitFactsByID: [String: CircuitFactsSnapshot] = [:]
    @State var circuitFactsError: String?

    var pitLaneStartTimeFraction: Double {
        circuitDrawingTimeFraction(for: 0.8)
    }

    func circuitDrawingTimeFraction(for target: Double) -> Double {
        let targetProgress = min(1, max(0, target))
        var lower = 0.0
        var upper = 1.0
        for _ in 0..<32 {
            let t = (lower + upper) / 2
            let progress = 3 * t * t - 2 * t * t * t
            if progress < targetProgress { lower = t } else { upper = t }
        }
        let t = (lower + upper) / 2
        let u = 1 - t
        return 3 * u * u * t * 0.42 + 3 * u * t * t * 0.58 + t * t * t
    }

    func circuitDrawingAnimation(duration: Double) -> Animation {
        .timingCurve(0.42, 0, 0.58, 1, duration: duration)
    }

    func animateGeographicBackground(trackDuration: Double) {
        let startTime = trackDuration * CIRCUIT_MAP_REVEAL_START_TIME_FRACTION
        let endTime = trackDuration * CIRCUIT_MAP_COMPLETE_TIME_FRACTION
        withAnimation(.linear(duration: max(0.01, endTime - startTime)).delay(startTime)) {
            geographicMapReveal = 1
        }
    }

    let trackAnimationDuration: Double = 3
    let pitLaneAnimationDuration: Double = 0.5
    let paddockAnimationDuration: Double = 0.25
    let circuitSwitchOldCircuitOutDuration: Double = 0.55
    let circuitSwitchNewTrackDuration: Double = 1.40
    let circuitSwitchNewPitLaneDuration: Double = 0.20
    let circuitSwitchNewPaddockDuration: Double = 0.10
    let circuitSwitchDataInDuration: Double = 0.40

    var body: some View {
        if let lapComparison {
            lapComparisonPresentation(lapComparison)
        } else {
            standardCircuitPresentation
        }
    }

    private var standardCircuitPresentation: some View {
        circuitPresentation
            .circuitDuoToolbar(isVertical: $usesVerticalCircuitToolbar,
                               isActive: isCircuitPageVisible,
                               revision: circuitDuoToolbarRevision) {
                circuitDuoToolbarControls
            }
            .task(id: pitDetailsFeedID) { await runPitDetailsFeed() }
            .task(id: pitDetailsFeedID) { await runDriverRetirementFeed() }
            .task(id: pitDetailsFeedID) { await runSessionWeatherFeed() }
            .task(id: pitDetailsFeedID) { await runSessionPrecipitationFeed() }
            .task(id: pitTelemetryFeedID) { await runPitTelemetryFeed() }
            .onChange(of: selectedCircuitSessionKey) { _, _ in
                isPitLanePresented = false
                isSessionWeatherPresented = false
            }
            .sheet(isPresented: Binding(get: { !usesVerticalCircuitToolbar && isSessionWeatherPresented },
                                       set: { isSessionWeatherPresented = $0 })) {
                sessionWeatherCharts
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackground(.clear)
            }
            .sheet(isPresented: Binding(get: { !usesVerticalCircuitToolbar && isPitLanePresented },
                                       set: { isPitLanePresented = $0 })) {
                VStack(spacing: 0) {
                    pitLaneHeader
                    pitLanePanel
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.circuitDuoClearGlass, true)
                .onGeometryChange(for: CGFloat.self) { geometry in
                    geometry.safeAreaInsets.bottom
                } action: { pitLaneSheetBottomInset = $0 }
                .presentationDetents([.height(min(pitLaneContentHeight + 56,
                    max(100, circuitViewportSize.height * 0.5 - pitLaneSheetBottomInset)))])
                .presentationContentInteraction(.scrolls)
                .presentationDragIndicator(.visible)
                .presentationBackground {
                    CircuitFactsMenuGlassBackground().environment(\.circuitDuoClearGlass, true)
                }
                .preferredColorScheme(.dark)
            }
    }

    var haveCircuitDuoControlsAppeared: Bool { haveCircuitControlsAppeared }
    var duoInfoPanelMargin: CGFloat { duoControlsMargin }
    var circuitDuoIsCompact: Bool { circuitHorizontalSizeClass != .regular }
    private var circuitDecisionDriverNames: [Int: String] {
        var names: [Int: String] = [:]
        for driver in replayDrivers {
            let name = (driver.full_name ?? driver.name_acronym ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { names[driver.driver_number] = name }
        }
        for row in replayStandings where names[row.driverNumber] == nil {
            names[row.driverNumber] = row.name
        }
        return names
    }

    var usesDuoInfoPanel: Bool {
        usesVerticalCircuitToolbar && circuitHorizontalSizeClass == .regular
    }

    @MainActor
    private func revealCircuitControlsIfNeeded() async {
        guard !haveCircuitControlsAppeared else { return }
        await Task.yield()
        guard !Task.isCancelled else { return }
        haveCircuitControlsAppeared = true
    }

    private var circuitSceneContent: some View {
        ZStack {
            Group {
                if trackPoints.isEmpty {
                    CircuitHalftoneBackground(isVisible: isCircuitPageVisible)
                } else {
                    CIRCUIT_HALFTONE_BACKGROUND_ENABLED ? CIRCUIT_HALFTONE_BACKGROUND_COLOR : Color.black
                }
            }
            .ignoresSafeArea()

            if !trackPoints.isEmpty {
                GeometryReader { viewport in
                    let sceneRect = circuitDisplaySceneRect(in: viewport.size)
                    let bottomClearance: CGFloat = appBottomMenuBottomSpace
                    let railTop: CGFloat = driverTelemetryIsVisible
                        ? max(160, topControlsVerticalMargin + telemetryPanelHeight + 12)
                        : topControlsVerticalMargin
                    let railHeight = max(100, viewport.size.height - bottomClearance - railTop - 68)
                    ZStack {
                        ZStack {
                            Color.clear
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 4)
                                        .onChanged { value in
                                            if isPaddockExpanded { updatePaddockDrag(value, size: sceneRect.size) }
                                        }
                                        .onEnded { value in
                                            if isPaddockExpanded { endPaddockDrag(value, size: sceneRect.size) }
                                        }, including: isPaddockExpanded ? .all : .none
                                )
                                .simultaneousGesture(circuitTapGesture(mediaWasOpen: activeSessionPanel == .media && circuitCommandsAreVisible))
                                .allowsHitTesting(!prototype3DPresented)
                        }
                        .frame(width: viewport.size.width, height: viewport.size.height)
                        .background {
                            GeometryReader { drawingViewport in
                                let drawingOrigin = drawingViewport.frame(in: .named("circuitMediaSurface")).origin
                                ZStack {
                                    ZoomableCircuitCanvas(
                                        geographicMap: geographicMap,
                                        geographicMapOpacity: geographicMapOpacity,
                                        geographicMapReveal: geographicMapReveal,
                                        geometryRevision: circuitGeometryRevision,
                                        wallpaperIsVisible: isCircuitPageVisible && circuitSceneMode != .threeD && circuitSceneMode != .returningToTwoD,
                                        isRendering: isCircuitPageVisible && circuitSceneMode != .threeD
                                            && circuitSceneMode != .returningToTwoD && circuitSceneMode != .exitingForSwitch,
                                        drawingOrigin: drawingOrigin,
                                        trackPoints: trackPoints,
                                        pitLanePoints: pitLanePoints,
                                        pitFacilities: pitFacilities,
                                        garageGroups: garageGroups,
                                        teamColoursHex: teamColoursHex,
                                        garageDisplayOffset: garageDisplayOffset,
                                        sectorGeometries: sectorGeometries,
                                        straightModeGeometries: straightModeGeometries,
                                        controlLineGeometry: controlLineGeometry,
                                        cornerGeometries: cornerGeometries,
                                        speedTrapGeometry: speedTrapGeometry,
                                        overtakeGeometries: overtakeGeometries,
                                        trackProgress: trackDrawProgress,
                                        pitLaneProgress: pitLaneDrawProgress,
                                        paddockOpacity: paddockOpacity,
                                        zoomProgress: zoomProgress,
                                        panX: Double(paddockPanX),
                                        garageOpacity: garageOpacity,
                                        pitstopOpacity: pitstopOpacity,
                                        sectorProgress: sectorProgress,
                                        straightModeProgress: straightModeProgress,
                                        controlLineProgress: controlLineProgress,
                                        cornerProgress: cornerProgress,
                                        speedTrapProgress: speedTrapProgress,
                                        overtakeProgress: overtakeProgress,
                                        replay: circuitSceneReplay,
                                        followedDriver: followedDriverNumber,
                                        followCameraStartPoint: followCameraStartPoint,
                                        followCameraTransitionStart: followCameraTransitionStart,
                                        hitMap: sceneHitMap,
                                        focusProgress: focusProgress,
                                        focusX: Double(focusPoint.x), focusY: Double(focusPoint.y),
                                        focusScale: focusScale,
                                        sceneRect: sceneRect.offsetBy(dx: -drawingOrigin.x, dy: -drawingOrigin.y)
                                    )
                                    .environment(\.circuitSessionWeatherStore,
                                        isSessionWeatherVisible ? sessionWeather : nil)
                                    .background(Color.black)
                                    .opacity(prototype3DPresented ? 0 : 1)
                                    .zIndex(1)
                                    if prototype3DWasRequested && circuit3DIsAvailable, let activeCircuit = displayedCircuit {
                                        CircuitPrototype3DCanvas(
                                            circuit: activeCircuit,
                                            sessionDate: gridPresentation.session?.startDate ?? selectedCircuitSession?.startDate,
                                            grid: gridPresentation.snapshot,
                                            onGridDriver: { gridPresentation.legacy.tapDriver($0) },
                                            onGridFailure: { gridPresentation.preparing = false; gridPresentation.error = CircuitL10n.text($0) },
                                            onGridReady: { gridPresentation.preparing = false },
                                            solarClock: solarClock,
                                            onSceneLoading: { sceneWillPrepare(for: activeCircuit) },
                                            onSceneReady: { sceneDidPrepare(for: activeCircuit) },
                                            onSceneFlat: { sceneDidReturnToFlat(for: activeCircuit) },
                                            wantsThreeD: prototype3DRequested,
                                            canMorph: circuitSceneMode == .revealingThreeD || circuitSceneMode == .threeD,
                                            isCircuitSwitchExit: circuitSceneMode == .exitingForSwitch,
                                            inputIsReturning: circuitSceneMode == .returningToTwoD || circuitSceneMode == .revealingTwoD || circuitSceneMode == .exitingForSwitch,
                                            onSceneFailure: { sceneDidFail($0, for: activeCircuit) },
                                            geographicMap: geographicMap,
                                            geographicMapOpacity: geographicMapOpacity,
                                            geographicMapReveal: geographicMapReveal,
                                            geometryRevision: circuitGeometryRevision,
                                            wallpaperIsVisible: isCircuitPageVisible,
                                            drawingOrigin: drawingOrigin,
                                            trackPoints: trackPoints,
                                            pitLanePoints: pitLanePoints,
                                            pitFacilities: pitFacilities,
                                            garageGroups: garageGroups,
                                            teamColoursHex: teamColoursHex,
                                            garageDisplayOffset: garageDisplayOffset,
                                            sectorGeometries: sectorGeometries,
                                            straightModeGeometries: straightModeGeometries,
                                            controlLineGeometry: controlLineGeometry,
                                            cornerGeometries: cornerGeometries,
                                            speedTrapGeometry: speedTrapGeometry,
                                            overtakeGeometries: overtakeGeometries,
                                            trackProgress: trackDrawProgress,
                                            pitLaneProgress: pitLaneDrawProgress,
                                            paddockOpacity: paddockOpacity,
                                            zoomProgress: zoomProgress,
                                            panX: Double(paddockPanX),
                                            garageOpacity: garageOpacity,
                                            pitstopOpacity: pitstopOpacity,
                                            sectorProgress: sectorProgress,
                                            straightModeProgress: straightModeProgress,
                                            controlLineProgress: controlLineProgress,
                                            cornerProgress: cornerProgress,
                                            speedTrapProgress: speedTrapProgress,
                                            overtakeProgress: overtakeProgress,
                                            replay: circuitSceneReplay,
                                            followedDriver: followedDriverNumber,
                                            followCameraStartPoint: followCameraStartPoint,
                                            followCameraTransitionStart: followCameraTransitionStart,
                                            hitMap: sceneHitMap,
                                            focusProgress: focusProgress,
                                            focusX: Double(focusPoint.x), focusY: Double(focusPoint.y),
                                            focusScale: focusScale,
                                            sceneRect: sceneRect.offsetBy(dx: -drawingOrigin.x, dy: -drawingOrigin.y),
                                            onTap: { [mediaWasOpen = activeSessionPanel == .media, commandsWereHidden = !circuitCommandsAreVisible] point in
                                                handleCircuit3DTap(point, mediaWasOpen: mediaWasOpen, commandsWereHidden: commandsWereHidden)
                                            },
                                            onDriver: { [mediaWasOpen = activeSessionPanel == .media, commandsWereHidden = !circuitCommandsAreVisible] number in
                                                handleCircuit3DDriverTap(number, mediaWasOpen: mediaWasOpen, commandsWereHidden: commandsWereHidden)
                                            }
                                        )
                                        .zIndex(0)
                                        .allowsHitTesting(circuitSceneMode == .threeD)
                                    }
                                }
                            }
                            .ignoresSafeArea(.container, edges: .all)
                        }
                        .position(x: viewport.size.width / 2, y: viewport.size.height / 2)
                        .animation(.easeInOut(duration: 0.25), value: selectedCircuitSessionKey)
                        .animation(.easeInOut(duration: 0.3), value: circuitInfoSceneRect)
                        .animation(.easeInOut(duration: 0.3), value: isCircuitInfoPresented)
                        .animation(.easeInOut(duration: 0.3), value: followedDriverNumber != nil)
                        .animation(.easeInOut(duration: 0.35), value: areCircuitControlsVisible)

                        // MARK: - Commandes
                        if !isPaddockExpanded, !availableCircuits.isEmpty {
                            VStack {
                                HStack {
                                    if followedDriverNumber == nil {
                                        VStack(alignment: .leading, spacing: 7) {
                                            circuitSessionSelector
                                                .appControlEntrance(isVisible: haveCircuitControlsAppeared, index: 0)
                                            sessionProgressBadge
                                                .appControlEntrance(isVisible: haveCircuitControlsAppeared, index: 1)
                                        }
                                        .frame(maxWidth: max(140, viewport.size.width - 100), alignment: .leading)
                                    }
                                    Spacer(minLength: 0)
                                }
                                if followedDriverNumber == nil {
                                    carFeedStatus
                                        .padding(.trailing, 60)
                                        .appControlEntrance(isVisible: haveCircuitControlsAppeared, index: 1)
                                }
                                Spacer()
                            }
                            .padding(.horizontal, topControlsHorizontalMargin)
                            .padding(.top, topControlsVerticalMargin)
                            .offset(y: circuitCommandsAreVisible ? 0 : -110)
                            .opacity(circuitCommandsAreVisible ? 1 : 0)
                            .allowsHitTesting(circuitCommandsAreVisible)
                            .accessibilityHidden(!circuitCommandsAreVisible)
                            .animation(.easeInOut(duration: 0.35), value: circuitCommandsAreVisible)
                            .zIndex(30)

                            VStack {
                                Spacer()
                                HStack(spacing: 8) {
                                    if followedDriverNumber == nil {
                                        circuitYearMenu
                                            .fixedSize(horizontal: true, vertical: false)
                                            .appControlEntrance(isVisible: haveCircuitControlsAppeared, index: 2)
                                        circuitMenu
                                            .layoutPriority(1)
                                            .appControlEntrance(isVisible: haveCircuitControlsAppeared, index: 3)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .onGeometryChange(for: CGFloat.self) { geometry in
                                    geometry.size.height
                                } action: { height in
                                    if height > 0 { circuitBottomSelectorsHeight = height }
                                }
                            }
                            .padding(.trailing, usesVerticalCircuitToolbar ? 0 : (selectedCircuitSession != nil ? 60 : 0) + appBottomMenuTrailingSpace)
                            .padding(.horizontal, usesVerticalCircuitToolbar ? duoControlsMargin : 16)
                            .padding(.bottom, usesVerticalCircuitToolbar
                                ? duoControlsMargin
                                : bottomClearance + 16)
                            .offset(y: (circuitCommandsAreVisible ? 0 : 100) + (usesVerticalCircuitToolbar ? 0 : appBottomControlsOffset))
                            .opacity(circuitCommandsAreVisible ? 1 : 0)
                            .allowsHitTesting(circuitCommandsAreVisible)
                            .accessibilityHidden(!circuitCommandsAreVisible)
                            .animation(.easeInOut(duration: 0.35), value: circuitCommandsAreVisible)
                            .zIndex(30)
                        }

                        if !usesVerticalCircuitToolbar, !isPaddockExpanded, selectedCircuitSession != nil {
                            VStack {
                                Spacer()
                                HStack {
                                    Spacer()
                                    filterMenu
                                        .appControlEntrance(isVisible: haveCircuitControlsAppeared, index: 4)
                                }
                            }
                            .padding(.leading, 16)
                            .padding(.trailing, 16 + appBottomMenuTrailingSpace)
                            .padding(.bottom, followedDriverNumber != nil
                                ? (appBottomFilterPadding ?? bottomClearance + 118)
                                : bottomClearance + 16)
                            .offset(y: (circuitCommandsAreVisible ? 0 : 100) + appBottomControlsOffset)
                            .opacity(circuitCommandsAreVisible ? 1 : 0)
                            .allowsHitTesting(circuitCommandsAreVisible)
                            .accessibilityHidden(!circuitCommandsAreVisible)
                            .animation(.easeInOut(duration: 0.35), value: followedDriverNumber)
                            .animation(.spring(response: 0.42, dampingFraction: 0.86), value: appBottomFilterPadding)
                            .animation(.easeInOut(duration: 0.25), value: activeSessionPanel)
                            .animation(.easeInOut(duration: 0.35), value: circuitCommandsAreVisible)
                            .zIndex(35)
                        }

                        if !usesVerticalCircuitToolbar, !isPaddockExpanded, selectedCircuitSession != nil {
                            VStack {
                                HStack(alignment: .top) {
                                    Spacer(minLength: 0)
                                    ZStack(alignment: .topTrailing) {
                                        boundedSessionControlRail(in: viewport.size, height: railHeight,
                                            bounds: (railTop + 54)...(railTop + railHeight))
                                            .padding(.top, 54)
                                            .appControlEntrance(isVisible: haveCircuitControlsAppeared, index: 6, anchor: .top)
                                        circuitControlsToggle
                                            .appControlEntrance(isVisible: haveCircuitControlsAppeared, index: 5)
                                            .zIndex(10)
                                    }
                                    .coordinateSpace(name: "circuitCommandRetractionSpace")
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, topControlsHorizontalMargin)
                            .padding(.top, railTop)
                            .animation(.easeInOut(duration: 0.25), value: driverTelemetryIsVisible)
                            .zIndex(32)
                        }

                        if let driver = followedDriverNumber, isFollowCardExpanded, isDriverTelemetryPresented {
                            VStack(alignment: usesVerticalCircuitToolbar ? .leading : .center) {
                                TimelineView(.animation(minimumInterval: CircuitFramePolicy.animationInterval,
                                    paused: !isSessionPlaying || isScrubbingSession)) { timeline in
                                    CircuitDriverTelemetryPanel(
                                        sample: driverTelemetrySample(driver: driver, at: timeline.date),
                                        seasonYear: (displayedCircuit ?? selectedCircuit)?.metadata.year ?? 0,
                                        overtakeEstimatedAvailable: ((displayedCircuit ?? selectedCircuit)?.metadata.year ?? 0) >= 2026
                                            ? driverOvertakeEstimate(driver: driver, at: timeline.date) : nil,
                                        acceleration: driverAccelerationSample(driver: driver, at: timeline.date),
                                        pitStop: driverPitSnapshot(driver: driver, at: timeline.date))
                                        .background {
                                            GeometryReader { panel in
                                                Color.clear.preference(key: CircuitTelemetryHeightPreferenceKey.self, value: panel.size.height)
                                            }
                                        }
                                }
                                .id(driver)
                                .contentShape(RoundedRectangle(cornerRadius: 18))
                                .onTapGesture {
                                    AppHaptics.shared.play(.tap)
                                    withAnimation(.easeInOut(duration: 0.25)) { isDriverTelemetryPresented = false }
                                }
                                .accessibilityHint(CircuitL10n.text("Tap to close telemetry"))
                                .frame(maxWidth: usesVerticalCircuitToolbar ? 360 : nil, alignment: .leading)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, alignment: usesVerticalCircuitToolbar ? .leading : .center)
                            .padding(.top, topControlsVerticalMargin)
                            .padding(.horizontal, topControlsHorizontalMargin)
                            .transition(.move(edge: .top).combined(with: .opacity))
                            .zIndex(34)
                        }
                        if followedDriverNumber != nil {
                            VStack(alignment: .leading) {
                                HStack { sessionProgressBadge; Spacer() }
                                Spacer()
                            }
                            .padding(.horizontal, topControlsHorizontalMargin)
                            .padding(.top, driverTelemetryIsVisible
                                ? (usesVerticalCircuitToolbar
                                    ? topControlsVerticalMargin + telemetryPanelHeight + 12
                                    : telemetryPanelHeight + 20)
                                : topControlsVerticalMargin)
                            .animation(.easeInOut(duration: 0.25), value: driverTelemetryIsVisible)
                            .allowsHitTesting(false)
                            .zIndex(34)
                        }
                        if followedDriverNumber != nil {
                            VStack(alignment: .leading) {
                                Spacer()
                                if usesVerticalCircuitToolbar {
                                    circuitDuoDriverFollowBubbles
                                        .frame(width: max(1, min(420, viewport.size.width - 2 * duoControlsMargin)))
                                        .padding(.leading, duoControlsMargin)
                                } else {
                                    driverFollowBubbles
                                }
                            }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.bottom, usesVerticalCircuitToolbar ? duoControlsMargin
                                    : (classicFollowCardsNeedRaisedMenu ? 0 : bottomClearance) + 12)
                                .offset(y: appBottomControlsOffset)
                                .zIndex(33)
                        }

                        if isSessionWeatherVisible, selectedCircuitSession != nil, !isPaddockExpanded, !isCircuitTransitioning {
                            VStack(alignment: .leading) {
                                Spacer(minLength: 0)
                                sessionWeatherBubble(width: max(1,
                                    ((usesVerticalCircuitToolbar
                                        ? min(420, viewport.size.width - 2 * duoControlsMargin)
                                        : viewport.size.width - 32) - 16) / 3 * 2 + 8))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, usesVerticalCircuitToolbar ? duoControlsMargin : 16)
                            .padding(.bottom, followedDriverNumber != nil
                                ? (usesVerticalCircuitToolbar ? duoControlsMargin + 106
                                    : (classicFollowCardsNeedRaisedMenu ? 0 : bottomClearance) + 118)
                                : (usesVerticalCircuitToolbar ? duoControlsMargin : bottomClearance + 16)
                                    + (circuitCommandsAreVisible ? circuitBottomSelectorsHeight + 12 : 0))
                            .offset(y: appBottomControlsOffset)
                            .transition(.scale(scale: 0.05, anchor: .bottomLeading)
                                .combined(with: .offset(y: 28)).combined(with: .opacity))
                            .animation(.easeInOut(duration: 0.25), value: circuitCommandsAreVisible)
                            .animation(.easeInOut(duration: 0.25), value: circuitBottomSelectorsHeight)
                            .zIndex(31)
                        }

                        if usesVerticalCircuitToolbar, isSessionWeatherPresented {
                            VStack {
                                Spacer(minLength: 0)
                                sessionWeatherCharts
                                    .frame(width: max(1, (circuitDuoIsCompact ? viewport.size.width
                                        : viewport.size.width / 2) - 2 * duoControlsMargin),
                                        height: viewport.size.height * 0.5)
                                    .clipShape(RoundedRectangle(cornerRadius: 28))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, duoControlsMargin)
                            .padding(.bottom, duoControlsMargin)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                            .zIndex(50)
                        }

                        // MARK: - Indicateur d'informations
                        if !isPaddockExpanded, gridPresentation.session == nil,
                           followedDriverNumber == nil, !isCircuitTransitioning,
                           (displayedCircuit ?? selectedCircuit) != nil {
                            VStack {
                                Spacer()
                                Button { AppHaptics.shared.play(.tap); presentCircuitInfo() } label: {
                                    Image(systemName: "chevron.up")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.72))
                                        .frame(width: 72, height: 42)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .appControlEntrance(isVisible: haveCircuitControlsAppeared, index: 4)
                                .padding(.bottom, bottomClearance + (selectedCircuitSession != nil && isSessionWeatherVisible
                                    ? 120 + (circuitCommandsAreVisible ? circuitBottomSelectorsHeight + 12 : 0)
                                    : (circuitCommandsAreVisible ? 68 : 12)))
                            }
                            .frame(width: usesDuoInfoPanel ? viewport.size.width / 2 : viewport.size.width)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .offset(y: appBottomControlsOffset)
                            .animation(.easeInOut(duration: 0.35), value: circuitCommandsAreVisible)
                            .zIndex(31)
                        }

                        if isPaddockExpanded {
                            VStack {
                                HStack {
                                    Button { AppHaptics.shared.play(.tap); closePaddock() } label: {
                                        Image(systemName: "chevron.backward")
                                            .font(.system(size: 18, weight: .semibold))
                                            .frame(width: 44, height: 44)
                                            .background(.ultraThinMaterial, in: Circle())
                                    }
                                    .foregroundStyle(.white)
                                    Spacer()
                                }
                                Spacer()
                            }
                            .padding(.horizontal, topControlsHorizontalMargin)
                            .padding(.top, topControlsVerticalMargin)
                            .zIndex(50)
                        }
                    }
                    .frame(width: viewport.size.width, height: viewport.size.height)
                    .coordinateSpace(name: "circuitMediaSurface")
                    .onPreferenceChange(CircuitMediaBoundsPreferenceKey.self) { rect in mediaControlsRect = rect }
                    .simultaneousGesture(
                        SpatialTapGesture(coordinateSpace: .named("circuitMediaSurface"))
                            .onEnded { tap in
                                // Sur Duo, les taps du circuit sont déjà traités
                                // par le moteur. Ne pas fermer le lecteur depuis
                                // le geste d'un ancêtre de ses propres boutons.
                                if usesVerticalCircuitToolbar { return }
                                guard circuitCommandsAreVisible, activeSessionPanel == .media,
                                      !(selectedCircuitSession != nil && CGRect(
                                        x: viewport.size.width - topControlsHorizontalMargin - 44,
                                        y: railTop, width: 44, height: 44).contains(tap.location)),
                                      !mediaControlsRect.isEmpty,
                                      !mediaControlsRect.contains(tap.location) else { return }
                                dismissSessionMedia()
                            },
                        including: usesVerticalCircuitToolbar ? .gesture : .all
                    )
                    .onAppear { circuitViewportSize = viewport.size }
                    .task { await revealCircuitControlsIfNeeded() }
                    .onChange(of: viewport.size) { _, newSize in circuitViewportSize = newSize }
                    .simultaneousGesture(
                        circuitInfoRevealGesture,
                        including: (
                            !isPaddockExpanded && !prototype3DPresented && !isCircuitTransitioning
                            && !isCircuitInfoPresented && activeSessionPanel == nil
                        ) ? .all : .none
                    )
                }
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").font(.largeTitle)
                    Text(verbatim: CircuitL10n.text(errorMessage)).multilineTextAlignment(.center)
                }
                .foregroundStyle(.red)
                .padding()
            } else {
                Color.clear
            }
        }
        .overlay(alignment: .topLeading) {
            CircuitLoadingIndicator(diameter: 20, label: "Loading circuit",
                isLoading: trackPoints.isEmpty && errorMessage == nil && isCircuitPageVisible)
                .padding(.leading, topControlsHorizontalMargin)
                .padding(.top, topControlsVerticalMargin)
        }
        .overlay {
            if selectedCircuitSession != nil && isCircuitPageVisible {
                if #available(iOS 27.1, *), usesVerticalCircuitToolbar {
                    CircuitDuoRaceFlagGlow(flag: raceControlState.flag,
                                          includesCamera: circuitHorizontalSizeClass != .regular)
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                } else {
                    CircuitRaceFlagOrb(flag: raceControlState.flag)
                }
            }
        }
        .overlay {
            CircuitSwitchCover(presentation: circuitSwitchPresentation, pageVisible: isCircuitPageVisible)
        }
        .overlay(alignment: .topLeading) {
            if (CIRCUIT_DEBUG_PERFORMANCE || CIRCUIT_DEBUG_PERFORMANCE_LOGS) && isCircuitPageVisible {
                CircuitPerformanceOverlay()
                    .opacity(CIRCUIT_DEBUG_PERFORMANCE ? 1 : 0)
                    .padding(.leading, 8).padding(.top, 8)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private var circuitInteractions: some View {
        circuitSceneContent
            .environment(\.locale, CircuitL10n.locale(language: circuitAppLanguage))
            .onChange(of: circuitAppLanguage) { _, _ in refreshReplayPresentation(force: true) }
            .onPreferenceChange(CircuitTelemetryHeightPreferenceKey.self) { height in
                if height > 0, abs(height - telemetryPanelHeight) > 0.5 { telemetryPanelHeight = height }
            }
            .sheet(isPresented: Binding(
                get: { isPenaltiesPresented && !usesVerticalCircuitToolbar },
                set: { value in
                    if !usesVerticalCircuitToolbar { isPenaltiesPresented = value }
                })) {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    CircuitRaceDecisionsSheet(items: visiblePenaltyMessages,
                        driverNames: circuitDecisionDriverNames)
                }
                .presentationDetents([.medium, .large])
            }
            .contentShape(Rectangle())
            .highPriorityGesture(
                TapGesture().onEnded {
                    AppHaptics.shared.play(.tap)
                    withAnimation(.easeInOut(duration: 0.35)) { areCircuitControlsVisible = true }
                }, including: circuitCommandsAreVisible || gridPresentation.session != nil ? .none : .all
            )
            .overlay(alignment: .topTrailing) {
                VStack(alignment: .trailing, spacing: 8) {
                    if !usesVerticalCircuitToolbar, circuit3DIsAvailable, selectedCircuitSession == nil || isPaddockExpanded {
                        circuitSceneModeButton.appHapticTap()
                            .appControlEntrance(isVisible: haveCircuitControlsAppeared, index: 1)
                            .opacity(circuitCommandsAreVisible ? 1 : 0)
                            .allowsHitTesting(circuitCommandsAreVisible)
                    }
                    if let error = prototype3DError ?? prototype2DMapError {
                        Text(error).font(.caption).foregroundStyle(.orange).frame(maxWidth: 260)
                    }
                }
                .padding(.trailing, topControlsHorizontalMargin)
                .padding(.top, topControlsVerticalMargin)
            }
    }

    private var circuitSceneLifecycle: some View {
        circuitInteractions
            .overlay(alignment: .bottom) {
                circuitGridControls
                    .padding(.bottom, appBottomMenuBottomSpace)
                    .offset(y: appBottomControlsOffset)
                    .appControlEntrance(isVisible: haveCircuitControlsAppeared, index: 6)
            }
            .task(id: "grid|\(gridPresentation.selectionID)|\(gridPresentation.session?.id ?? -1)|\(gridPresentation.retry)|\(isCircuitPageVisible)|\(String(describing: scenePhase))|\(isCircuitTransitioning)") {
                guard isCircuitPageVisible, scenePhase == .active, !isCircuitTransitioning else { return }
                await loadCircuitGrid()
            }
            .task(id: circuitSceneMode) { await finishSceneHandoff() }
            .onChange(of: displayedCircuitID) { _, _ in
                solarClock.reset()
                isSolarTimePresented = false
                resetCircuitSceneMode()
            }
            .onChange(of: isCircuitTransitioning) { _, switching in
                if switching && circuitSceneMode != .exitingForSwitch { resetCircuitSceneMode() }
            }
            .onChange(of: circuitBrowsingYear) { _, _ in resetCircuitSceneMode() }
            .onReceive(NotificationCenter.default.publisher(for: Notification.Name("Circuit3DDownloadsRemoved"))) { _ in
                resetCircuitSceneMode()
            }
            .onReceive(NotificationCenter.default.publisher(for: .appResourcesUpdated)) { _ in
                circuitFactsCatalog = nil
                loadInfographicStatistics(for: availableCircuits)
                CircuitCalibrationLibrary.invalidate()
            }
            .onReceive(NotificationCenter.default.publisher(for: .appFIAResourcesUpdated)) { _ in
                downloadedAssetsRevision = UUID()
            }
            .onReceive(NotificationCenter.default.publisher(for: .appCircuitCatalogueUpdated)) { _ in
                resetCircuitSceneMode()
                Task { await loadCircuitCollection(refresh: true) }
            }
            .onReceive(NotificationCenter.default.publisher(for: .appDownloadsRemoved)) { _ in
                resetCircuitSceneMode()
                geographicMap = nil
                prototype2DMapError = nil
                circuitFactsCatalog = nil
                loadInfographicStatistics(for: availableCircuits)
                CircuitCalibrationLibrary.invalidate()
            }
            .onChange(of: prototype3DEnabled) { _, enabled in
                if !enabled { resetCircuitSceneMode() }
            }
            .task {
                guard availableCircuits.isEmpty || displayedCircuitID == nil else { return }
                if (try? CircuitLoader.loadCollection()) == nil {
                    _ = await PrototypeMapServer.shared.synchronize()
                }
                await loadCircuitCollection()
            }
            .task(id: downloadedAssetsRevision) {
                guard geographicMap != nil, let circuit = displayedCircuit,
                      !isCircuitTransitioning, circuit.metadata.year == 2026 else { return }
                do {
                    let map = try await PrototypeMapServer.shared.background(for: circuit)
                    try Task.checkCancellation()
                    guard displayedCircuit?.menuID == circuit.menuID,
                          geographicMap?.id != map.id else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { geographicMap = map }
                } catch is CancellationError {} catch {
                    prototype2DMapError = error.localizedDescription
                }
            }
    }

    private var circuitPlaybackLifecycle: some View {
        circuitSceneLifecycle
            .task(id: "calendar|\(circuitBrowsingYear)|\(availableCircuits.count)|\(isCircuitPageVisible)|\(String(describing: scenePhase))") {
                await loadCircuitCalendar()
            }
            .task(id: "\(circuitSessionsRequestID)|\(circuitSessionsRetryGeneration)|\(isCircuitPageVisible)|\(String(describing: scenePhase))|\(isCircuitTransitioning)") {
                guard !isCircuitTransitioning else { return }
                await loadCircuitSessions()
            }
            .onAppear {
                playbackWallClock = Date()
                isCircuitPageVisible = true
            }
            .onDisappear {
                circuitSwitchTask?.cancel()
                circuitSwitchTask = nil
                circuitSwitchPresentation.reset()
                setSessionTimelineEditing(false)
                synchronizeReplayAnchor(at: Date())
                cancelCircuitDataLoads()
                isCircuitPageVisible = false
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { playbackWallClock = Date() }
                else {
                    gridPresentation.scope?.cancel()
                    setSessionTimelineEditing(false)
                    synchronizeReplayAnchor(at: Date())
                    cancelPlaybackLoads()
                }
            }
            .task(id: "\(circuitSessionsRequestID)|\(selectedCircuitSessionKey ?? -1)|\(replayRetryGeneration)|\(isCircuitPageVisible)|\(String(describing: scenePhase))|\(isCircuitTransitioning)") {
                guard isCircuitPageVisible, scenePhase == .active, !isCircuitTransitioning else { return }
                await runSessionPlayback()
            }
            .task(id: "\(selectedCircuitSessionKey ?? -1)|\(isCircuitPageVisible)|\(String(describing: scenePhase))") {
                guard isCircuitPageVisible, scenePhase == .active, let session = selectedCircuitSessionKey else { return }
                await refreshStrategyForecasts(session: session)
            }
            .onChange(of: isFollowCardExpanded) { _, expanded in
                if !expanded { withAnimation(.easeInOut(duration: 0.25)) { isDriverTelemetryPresented = false } }
            }
            .onChange(of: driverFollowZoom) { _, value in
                if followedDriverNumber != nil {
                    withAnimation(.easeInOut(duration: 0.25)) { focusScale = min(max(value, 2), 12) }
                }
            }
            .onChange(of: selectedCircuitID) { _, _ in returnToCircuitOverview(animated: false) }
            .onChange(of: isPaddockExpanded) { _, expanded in
                if expanded { activeSessionPanel = nil }
            }
            .onChange(of: activeSessionPanel) { _, panel in
                if panel == .media { synchronizeReplayAnchor(at: Date()) }
                if panel != .media { isSpeedEditorOpen = false }
            }
            .task(id: "overview-colours|\(displayedCircuitID ?? "")|\(circuitBrowsingYear)|\(circuitSessions.count)|\(selectedCircuitSessionKey ?? -1)|\(f1Selection.selectedSessionKey ?? -1)|\(isCircuitTransitioning)") {
                guard selectedCircuitSession == nil, gridPresentation.session == nil, !isCircuitTransitioning else { return }
                await loadTeamColours(preferredSessionKey: circuitSessions.last(where: { $0.isAvailable(at: Date()) })?.session_key ?? f1Selection.selectedSessionKey)
            }
    }

    private var circuitPresentation: some View {
        circuitPlaybackLifecycle
            .onChange(of: replayDriverColourIdentity) { _, _ in
                if selectedCircuitSession != nil { updateTeamColoursFromReplay() }
            }
            .onChange(of: activeFilters) { _, _ in updateOverlayAnimationTargets(animated: true) }
            .onChange(of: isCircuitInfoPresented) { _, isPresented in
                if isPresented {
                    isPitLanePresented = false
                    isPenaltiesPresented = false
                    refreshReplayPresentation()
                }
                if !isPresented {
                    duoFactsNavigation.page = nil
                    duoFactsNavigation.tyreDriver = nil
                    circuitInfoDetent = .medium
                    withAnimation(.easeInOut(duration: 0.3)) { circuitInfoSceneRect = nil }
                }
            }
            .onChange(of: isPitLanePresented) { _, presented in
                if presented {
                    isCircuitInfoPresented = false
                    isPenaltiesPresented = false
                    circuitInfoDetent = .medium
                }
            }
            .onChange(of: isPenaltiesPresented) { _, presented in
                if presented {
                    isPitLanePresented = false
                    penaltiesUnread = false
                    isCircuitInfoPresented = false
                    duoFactsNavigation.page = nil
                    duoFactsNavigation.tyreDriver = nil
                } else {
                    circuitInfoDetent = .medium
                }
            }
            .overlay(alignment: .leading) {
                GeometryReader { geometry in
                    if usesVerticalCircuitToolbar, isCircuitInfoPresented || isPenaltiesPresented || isPitLanePresented {
                        Group {
                            if usesDuoInfoPanel {
                                if isPitLanePresented {
                                    VStack(spacing: 0) {
                                        Spacer(minLength: 0)
                                        circuitDuoInfoPanel
                                            .frame(height: min(pitLaneContentHeight + 64,
                                                max(0, geometry.size.height * 0.5 - duoControlsMargin)))
                                            .padding(duoControlsMargin)
                                    }
                                    .frame(width: geometry.size.width / 2, height: geometry.size.height)
                                } else {
                                    circuitDuoInfoPanel
                                        .padding(duoControlsMargin)
                                        .frame(width: geometry.size.width / 2, height: geometry.size.height)
                                }
                            } else {
                                let availableHeight = max(0, geometry.size.height - 2 * duoControlsMargin)
                                let fraction: CGFloat = circuitInfoDetent == .large ? 0.92 : 0.58
                                let panelHeight = isPitLanePresented
                                    ? min(pitLaneContentHeight + 85, availableHeight,
                                        max(0, geometry.size.height * 0.5 - duoControlsMargin))
                                    : min(availableHeight, max(220, geometry.size.height * fraction))
                                VStack(spacing: 0) {
                                    Spacer(minLength: 0)
                                    circuitDuoInfoPanel
                                        .frame(height: panelHeight)
                                        .padding(duoControlsMargin)
                                }
                                // Cette géométrie exclut la toolbar latérale.
                                // Le panneau ne présente aucun contrôleur modal.
                                .frame(width: geometry.size.width, height: geometry.size.height)
                            }
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .onDisappear { resumePendingDriverFollow() }
                    }
                }
                .animation(.easeInOut(duration: 0.3), value: isCircuitInfoPresented)
                .animation(.easeInOut(duration: 0.3), value: isPenaltiesPresented)
                .animation(.easeInOut(duration: 0.25), value: pitLaneContentHeight)
                .animation(.easeInOut(duration: 0.3), value: circuitInfoDetent)
            }
            .sheet(isPresented: Binding(
                get: { isCircuitInfoPresented && !usesVerticalCircuitToolbar },
                set: { value in
                    if !usesVerticalCircuitToolbar { isCircuitInfoPresented = value }
                }), onDismiss: resumePendingDriverFollow) {
                circuitDetailsSheet
            }
    }

    private func resumePendingDriverFollow() {
        if let driver = pendingFollowDriver { beginDriverFollow(driver) }
    }

    private var circuitDetailsSheet: some View {
        circuitDetailsContent
            .presentationDetents([.medium, .large], selection: $circuitInfoDetent)
            .presentationDragIndicator(.visible)
            .presentationBackground(.clear)
            .presentationBackgroundInteraction(.enabled(upThrough: .medium))
            .presentationCornerRadius(30)
            .presentationContentInteraction(.scrolls)
    }

    private var circuitDuoCompactHandle: some View {
        Capsule()
            .fill(Color.white.opacity(0.4))
            .frame(width: 36, height: 5)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                AppHaptics.shared.play(.tap)
                withAnimation(.easeInOut(duration: 0.3)) {
                    if !isPitLanePresented {
                        circuitInfoDetent = circuitInfoDetent == .large ? .medium : .large
                    }
                }
            }
            .gesture(DragGesture(minimumDistance: 12).onEnded { value in
                if abs(value.translation.height) > 30 { AppHaptics.shared.play(.snap) }
                withAnimation(.easeInOut(duration: 0.3)) {
                    if isPitLanePresented {
                        if value.translation.height > 30 { isPitLanePresented = false }
                    } else if value.translation.height < -30 { circuitInfoDetent = .large }
                    else if value.translation.height > 30 {
                        if circuitInfoDetent == .large { circuitInfoDetent = .medium }
                        else { isCircuitInfoPresented = false; isPenaltiesPresented = false; isPitLanePresented = false }
                    }
                }
            })
            .accessibilityLabel(CircuitL10n.text("Expand circuit information"))
            .accessibilityAddTraits(.isButton)
    }

    private var circuitDuoPresentedContent: some View {
        Group {
            if isPitLanePresented {
                pitLanePanel
            } else if isPenaltiesPresented {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    CircuitRaceDecisionsContent(items: visiblePenaltyMessages,
                        driverNames: circuitDecisionDriverNames)
                }
            } else {
                circuitDuoPanelContent
            }
        }
    }

    private var circuitDuoStandingsFilter: some View {
        AppHapticMenu(items: CircuitStandingsColumn.allCases.map { option in
            AppHapticMenuItem(id: String(describing: option), title: CircuitL10n.text(option.title),
                symbol: option.icon, selected: standingsColumn == option) { standingsColumn = option }
        },
            accessibilityTitle: CircuitL10n.text("Filter standings information")) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .modifier(CircuitControlGlass(shape: Circle()))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CircuitL10n.text("Filter standings information"))
        
    }

    private var circuitDuoInfoPanel: some View {
        circuitDuoPresentedContent
            .environment(\.circuitDuoClearGlass, true)
            .environment(\.circuitDuoFactsRouter, duoFactsNavigation)
            // Le fond existant de l'infographie s'étend sous cet inset.
            // Aucun deuxième fond/verre n'est ajouté autour de la fermeture.
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if !usesDuoInfoPanel { circuitDuoCompactHandle }
                    HStack(spacing: 10) {
                        if isPitLanePresented {
                            pitLaneHistoryButton
                            Text(verbatim: CircuitL10n.text(showsPitLaneHistory ? "Previous pit stops" : "Pit lane"))
                                .font(.headline).foregroundStyle(.white)
                        } else if isPenaltiesPresented {
                            Text(verbatim: CircuitL10n.text("Race decisions"))
                                .font(.headline).foregroundStyle(.white)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        } else if let driver = duoFactsNavigation.tyreDriver {
                            Button {
                                AppHaptics.shared.play(.tap)
                                withAnimation(.easeInOut(duration: 0.3)) { duoFactsNavigation.tyreDriver = nil }
                            } label: {
                                Image(systemName: "chevron.backward")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 36, height: 36)
                                    .modifier(CircuitControlGlass(shape: Circle()))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(CircuitL10n.text("Back"))
                            Text(verbatim: driver.name)
                                .font(.headline).foregroundStyle(.white)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        } else if let page = duoFactsNavigation.page {
                            Button {
                                AppHaptics.shared.play(.tap)
                                withAnimation(.easeInOut(duration: 0.3)) { duoFactsNavigation.page = nil }
                            } label: {
                                Image(systemName: "chevron.backward")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .frame(width: 36, height: 36)
                                    .modifier(CircuitControlGlass(shape: Circle()))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(CircuitL10n.text("Back"))
                            Text(verbatim: CircuitL10n.text(page.detail.title))
                                .font(.headline).foregroundStyle(.white)
                                .lineLimit(1).minimumScaleFactor(0.7)
                        } else if selectedCircuitSession != nil {
                            circuitDuoStandingsFilter
                        }
                        Spacer(minLength: 0)
                        Button {
                            AppHaptics.shared.play(.tap)
                            withAnimation(.easeInOut(duration: 0.3)) { isCircuitInfoPresented = false; isPenaltiesPresented = false; isPitLanePresented = false }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .modifier(CircuitControlGlass(shape: Circle()))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(CircuitL10n.text("Close"))
                    }
                    .padding(.horizontal, 12).padding(.top, 8)
                }
            }
            // Réserve réelle dans le viewport : même en cours de défilement,
            // les cellules ne viennent plus toucher le bord inférieur du panneau.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear.frame(height: 20)
            }
            .background {
                if isPitLanePresented {
                    CircuitFactsMenuGlassBackground().ignoresSafeArea()
                } else if selectedCircuitSession == nil {
                    if #available(iOS 26.0, *) {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .fill(Color.black.opacity(CircuitDuoGlassStyle.panelBackdropOpacity))
                            .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .fill(.ultraThinMaterial)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .accessibilityAction(.escape) {
                AppHaptics.shared.play(.tap)
                withAnimation(.easeInOut(duration: 0.3)) { isCircuitInfoPresented = false; isPenaltiesPresented = false; isPitLanePresented = false }
            }
    }

    private var circuitDuoPanelContent: some View {
        ZStack {
            // La racine reste montée pour retrouver son défilement au retour.
            circuitDuoRootPanelContent
                .opacity(duoFactsNavigation.page == nil && duoFactsNavigation.tyreDriver == nil ? 1 : 0)
                .allowsHitTesting(duoFactsNavigation.page == nil && duoFactsNavigation.tyreDriver == nil)
                .accessibilityHidden(duoFactsNavigation.page != nil || duoFactsNavigation.tyreDriver != nil)
            if let driver = duoFactsNavigation.tyreDriver, let session = selectedCircuitSession {
                CircuitWeekendTyreSheet(driver: driver, sessionKey: session.id,
                    replayDate: visiblePlaybackDate(at: playbackWallClock), network: playbackRequestScope?.network)
                    .id("tyres-\(session.id)-\(driver.driverNumber)")
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if let page = duoFactsNavigation.page {
                CircuitFactsDetailView(facts: page.facts, detail: page.detail)
                    .id(page.detail.rawValue)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.3), value: duoFactsNavigation.page?.detail.rawValue)
        .animation(.easeInOut(duration: 0.3), value: duoFactsNavigation.tyreDriver?.driverNumber)
        .onChange(of: selectedCircuitSession?.id) { _, _ in
            duoFactsNavigation.tyreDriver = nil
        }
    }

    @ViewBuilder
    private var circuitDuoRootPanelContent: some View {
        if selectedCircuitSession != nil {
            circuitDetailsContent
        } else if let circuit = displayedCircuit ?? selectedCircuit {
            // Même en-tête et mêmes cellules ; le fond régulier de la feuille
            // n'est pas empilé sous le verre clair du panneau Duo.
            NavigationStack {
                VStack(spacing: 0) {
                    circuitInfoGrabHeader(circuit)
                    ScrollView(.vertical, showsIndicators: true) {
                        circuitInfoCard(circuit)
                            .padding(.top, 8)
                            .padding(.bottom, 12)
                    }.appScrollHaptics(axis: .vertical)
                    .scrollBounceBehavior(.always)
                    .scrollIndicators(.visible)
                    .scrollClipDisabled(false)
                }
                .toolbar(.hidden, for: .navigationBar)
            }
            .tint(.white)
            .preferredColorScheme(.dark)
        }
    }

    @ViewBuilder
    private var circuitDetailsContent: some View {
        if let circuit = displayedCircuit ?? selectedCircuit {
            Group {
                if let session = selectedCircuitSession {
                    CircuitSessionStandingsSheet(
                        circuitName: circuit.metadata.circuit,
                        sessionTitle: session.title,
                        elapsed: sessionElapsedDescription,
                        followsLive: selectedSessionIsLive && followsSessionLive,
                        rows: $replayStandings,
                        column: $standingsColumn,
                        isLoading: isLoadingReplay,
                        error: replayError ?? followTimingError,
                        detent: $circuitInfoDetent,
                        retry: { replayRetryGeneration += 1 },
                        followableDrivers: availableFollowDrivers,
                        followDriver: requestDriverFollow,
                        sessionKey: session.id,
                        replayDate: visiblePlaybackDate(at: playbackWallClock),
                        driverAlerts: raceControlState.drivers,
                        trackLimitCounts: raceControlState.trackLimitCounts,
                        driverDecisionMessages: visibleDriverDecisionMessages,
                        penaltyMessages: visiblePenaltyMessages,
                        penaltiesUnread: $penaltiesUnread,
                        network: playbackRequestScope?.network
                    )
                } else {
                    circuitInfoSheet(circuit)
                }
            }
        }
    }
}

#Preview {
    CircuitView()
        .environment(F1Selection())
        .environment(AppMenuInteractionCoordinator())
}

// The results screen owns the playback controls. CircuitView owns the map,
// calibration, camera and car markers in both presentation modes.
nonisolated struct CircuitComparisonClock: Sendable {
    let gpsStart: TimeInterval
    let rate: Double

    func replayTime(forGPS time: TimeInterval) -> TimeInterval { (time - gpsStart) * rate }
    func gpsTime(forReplay time: TimeInterval) -> TimeInterval { gpsStart + time / rate }
}

nonisolated struct CircuitComparisonSpeedSample: Sendable {
    let time: TimeInterval
    let kilometresPerHour: Double
}

struct CircuitLapComparison {
    struct Lap {
        let driver: Int
        let code: String
        let colour: String?
        let duration: TimeInterval
        let sectors: [TimeInterval?]
        let speedSamples: [CircuitComparisonSpeedSample]
        let rawSamples: [CircuitLocationSample]
    }

    let year: Int
    let eventTitle: String
    let archiveURL: URL
    let session: CircuitSessionOption
    let laps: [Lap]
    let visibleDrivers: Set<Int>
    let duelOrder: [Int]
    let cursor: TimeInterval
    let duration: TimeInterval
    let playbackAnchor: Date?
    let playbackStartCursor: TimeInterval
    var playing: Bool { playbackAnchor != nil }
    let duelPanelVisible: Bool
    let seek: (TimeInterval) -> Void
    let togglePlayback: () -> Void
    let onReady: ([Int: CircuitComparisonClock]?) -> Void
}

nonisolated private struct CircuitLapComparisonKey: EnvironmentKey {
    static var defaultValue: CircuitLapComparison? { nil }
}

extension EnvironmentValues {
    var circuitLapComparison: CircuitLapComparison? {
        get { self[CircuitLapComparisonKey.self] }
        set { self[CircuitLapComparisonKey.self] = newValue }
    }
}

private extension CircuitView {
    func lapComparisonPresentation(_ input: CircuitLapComparison) -> some View {
        GeometryReader { viewport in
            if let lapComparisonError {
                VStack(spacing: 10) {
                    Text(lapComparisonError)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    Button("Réessayer") { lapComparisonRetry += 1 }.font(.caption)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if lapComparisonCircuit == nil {
                CircuitLoadingIndicator(diameter: 32, label: "Chargement du circuit…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let scene = circuitDisplaySceneRect(in: viewport.size)
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(SpatialTapGesture().onEnded { tap in
                        if input.duelOrder.isEmpty {
                            observeComparisonDriver(at: tap.location, input: input)
                        }
                    })
                    .background {
                        GeometryReader { drawing in
                            let origin = drawing.frame(in: .named("lapComparisonSurface")).origin
                            lapComparisonCanvas(input, sceneRect: scene.offsetBy(dx: -origin.x, dy: -origin.y),
                                                drawingOrigin: origin)
                        }
                        .ignoresSafeArea(.container, edges: .all)
                    }
                    .overlay(alignment: .topTrailing) {
                        if let lapComparisonGPSError {
                            Button { lapComparisonGPSRetry += 1 } label: {
                                Image(systemName: "location.slash")
                                    .frame(width: 44, height: 44)
                                    .modifier(CircuitControlGlass(shape: Circle()))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Réessayer le calage GPS. " + lapComparisonGPSError)
                            .padding(.trailing, topControlsHorizontalMargin)
                            .padding(.top, topControlsVerticalMargin + 54)
                        } else if input.duration > 0, !lapComparisonSamples.isEmpty {
                            lapComparisonRail(input, height: viewport.size.height)
                                .padding(.trailing, topControlsHorizontalMargin)
                                .padding(.top, topControlsVerticalMargin + (input.duelPanelVisible ? 102 : 54))
                        }
                    }
                    .overlay(alignment: .bottomTrailing) {
                        comparisonBottomControls(input)
                            .padding(.trailing, max(68, appBottomMenuTrailingSpace + 16))
                            .padding(.bottom, appBottomMenuBottomSpace + 16)
                            .offset(y: appBottomControlsOffset)
                    }
                    .transition(.opacity)
            }
        }
        .coordinateSpace(name: "lapComparisonSurface")
        .task(id: "\(input.session.id)|\(lapComparisonRetry)") {
            await prepareLapComparison(input)
        }
        .task(id: "\(lapComparisonCircuit?.menuID ?? "")|\(input.laps.map(\.driver))|\(lapComparisonGPSRetry)") {
            guard let circuit = lapComparisonCircuit, !input.laps.isEmpty else { return }
            await prepareComparisonGPS(input, circuit: circuit)
        }
        .onChange(of: activeFilters) { _, _ in updateOverlayAnimationTargets(animated: true) }
        .onChange(of: input.visibleDrivers) { _, drivers in
            if let followedDriverNumber, !drivers.contains(followedDriverNumber) {
                self.followedDriverNumber = nil
            }
        }
        .onChange(of: input.duelOrder.isEmpty) { _, isOverview in
            lapComparisonZoom = isOverview ? 1 : nil
        }
    }

    func comparisonBottomControls(_ input: CircuitLapComparison) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            if !input.duelPanelVisible,
               let observed = input.laps.first(where: { $0.driver == followedDriverNumber }) {
                followDriverBubble(comparisonFollowCard(observed, at: input.cursor),
                                   role: "FOLLOWING", selected: true)
                    .frame(width: 88)
            }
            HStack(spacing: 8) {
                if !lapComparisonSamples.isEmpty, !input.visibleDrivers.isEmpty {
                    if input.duelOrder.isEmpty {
                        comparisonDriverMenu(input)
                    }
                    comparisonZoomMenu
                }
                filterMenu
            }
        }
    }

    func comparisonFollowCard(_ lap: CircuitLapComparison.Lap, at cursor: TimeInterval) -> CircuitFollowCard {
        let times = lap.sectors.compactMap { $0 }
        let sectors: [CircuitSectorColour] = (0..<3).map { index in
            guard times.count == 3 else { return .waiting }
            let boundary = times.prefix(index + 1).reduce(0.0, +)
            return cursor >= boundary ? .yellow : .waiting
        }
        return CircuitFollowCard(driverNumber: lap.driver, position: nil, acronym: lap.code,
                                 teamColour: lap.colour ?? "FFFFFF", gap: "—", gapTitle: "", sectors: sectors)
    }

    func comparisonDriverMenu(_ input: CircuitLapComparison) -> some View {
        let visibleLaps = input.laps.filter { input.visibleDrivers.contains($0.driver) }
        return Menu {
            Button("Vue d’ensemble") {
                followedDriverNumber = nil
                lapComparisonZoom = 1
            }
            ForEach(visibleLaps, id: \.driver) { lap in
                Button {
                    observeComparisonDriver(lap.driver)
                } label: {
                    if followedDriverNumber == lap.driver {
                        Label(lap.code, systemImage: "checkmark")
                    } else {
                        Text(lap.code)
                    }
                }
            }
        } label: {
            Image(systemName: "scope").font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .modifier(CircuitControlGlass(shape: Circle()))
        }
        .accessibilityLabel("Pilote observé")
    }

    func observeComparisonDriver(_ driver: Int) {
        followedDriverNumber = driver
        if lapComparisonZoom == 1 { lapComparisonZoom = 4 }
    }

    func observeComparisonDriver(at location: CGPoint, input: CircuitLapComparison) {
        let snapshot = sceneHitMap.snapshot()
        guard let transform = snapshot.sourceToScreen else { return }
        let local = CGPoint(x: location.x - snapshot.origin.x, y: location.y - snapshot.origin.y)
        let nearest = lapComparisonSamples.compactMap { driver, samples -> (driver: Int, distance: CGFloat)? in
            guard input.visibleDrivers.contains(driver),
                  let point = CircuitCarInterpolator.point(in: samples, at: input.cursor) else { return nil }
            let screen = point.applying(transform)
            return (driver, hypot(screen.x - local.x, screen.y - local.y))
        }.min { $0.distance < $1.distance }
        if let nearest, nearest.distance <= 26 { observeComparisonDriver(nearest.driver) }
    }

    var comparisonZoomMenu: some View {
        let automatic = AppHapticMenuItem(id: "auto", title: "Auto", selected: lapComparisonZoom == nil) {
            lapComparisonZoom = nil
        }
        let fixed = [1.0, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0].map { value in
            AppHapticMenuItem(id: String(value), title: "×\(Int(value))", selected: lapComparisonZoom == value) {
                lapComparisonZoom = value
            }
        }
        return AppHapticMenu(items: [automatic] + fixed, accessibilityTitle: "Zoom du comparatif") {
            Text(lapComparisonZoom.map { "×\(Int($0))" } ?? "Auto")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .modifier(CircuitControlGlass(shape: Circle()))
        }
        .buttonStyle(.plain)
    }

    func lapComparisonRail(_ input: CircuitLapComparison, height: CGFloat) -> some View {
        let range = input.duration + circuitComparisonLeadIn
        let progress = min(1, max(0, (input.cursor + circuitComparisonLeadIn) / range))
        let rulerHeight = min(310, max(120, height - 260)) * (2.0 / 3.0)
        return VStack(spacing: 10) {
            sessionIconButton(input.playing ? "pause.fill" : "play.fill",
                              label: input.playing ? "Pause" : "Lecture", action: input.togglePlayback)
            Menu {
                Button("Reculer de 0,01 s") { input.seek(input.cursor - 0.01) }
                Button("Avancer de 0,01 s") { input.seek(input.cursor + 0.01) }
            } label: {
                let milliseconds = Int((abs(input.cursor) * 1000).rounded())
                let time = String(format: "%d:%02d.%03d", milliseconds / 60_000,
                                  milliseconds / 1000 % 60, milliseconds % 1000)
                Text(input.cursor < 0 ? "−" + time : time)
                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 30)
                    .modifier(CircuitControlGlass(shape: Capsule()))
            }
            .accessibilityLabel("Ajuster la position de lecture")
            CircuitPlaybackTimeRuler(
                progress: Binding(get: { progress }, set: { input.seek($0 * range - circuitComparisonLeadIn) }),
                displayedProgress: progress, duration: range, axis: .vertical,
                editingChanged: { editing in
                    if editing, input.playing { input.seek(input.cursor) }
                },
                majorTickSeconds: 10, minorTickSeconds: 2, secondsPerPoint: 0.42,
                timeLabelOffset: -circuitComparisonLeadIn, selectionFraction: 1.0 / 3.0
            )
            .frame(width: 52, height: rulerHeight)
        }
        .frame(width: 52)
    }

    func lapComparisonCanvas(_ input: CircuitLapComparison, sceneRect: CGRect, drawingOrigin: CGPoint) -> some View {
        let laps = input.laps.filter { input.visibleDrivers.contains($0.driver) }
        let samples = lapComparisonSamples.filter { input.visibleDrivers.contains($0.key) }
        let positions = Dictionary(uniqueKeysWithValues: laps.enumerated().map { ($0.element.driver, $0.offset + 1) })
        let names = Dictionary(uniqueKeysWithValues: laps.map { ($0.driver, $0.code) })
        let colours = Dictionary(uniqueKeysWithValues: laps.map { lap in
            let colour = input.duelOrder.isEmpty ? lap.colour ?? "FFFFFF"
                : (input.duelOrder.first == lap.driver ? "00C7D9" : "FF9500")
            return (lap.driver, colour)
        })
        let epoch = Date(timeIntervalSince1970: 0)
        let replay = CircuitSceneReplay(session: input.session.id, positions: positions, teams: names,
            samples: samples, colours: colours,
            cursor: epoch.addingTimeInterval(input.playing ? input.playbackStartCursor : input.cursor),
            anchor: input.playbackAnchor ?? .distantPast, end: epoch.addingTimeInterval(input.duration),
            playing: input.playing, followingLive: false, speed: 1)
        let fixedZoom = lapComparisonZoom ?? 1
        let focus = fixedZoom > 1 && !samples.isEmpty
        let trackCenter = CGPoint(x: lapComparisonBounds.midX, y: lapComparisonBounds.midY)
        let focusCenter: CGPoint
        if focus, !input.duelOrder.isEmpty {
            let points = samples.values.compactMap { CircuitCarInterpolator.point(in: $0, at: input.cursor) }
            let sum = points.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
            focusCenter = points.isEmpty ? trackCenter
                : CGPoint(x: sum.x / CGFloat(points.count), y: sum.y / CGFloat(points.count))
        } else {
            focusCenter = trackCenter
        }

        return ZoomableCircuitCanvas(
            geographicMap: geographicMap, geographicMapOpacity: geographicMapOpacity, geographicMapReveal: 1,
            geometryRevision: circuitGeometryRevision, wallpaperIsVisible: true,
            drawingOrigin: drawingOrigin, trackPoints: trackPoints, pitLanePoints: [],
            pitFacilities: nil, garageGroups: [], teamColoursHex: [:],
            garageDisplayOffset: .zero, sectorGeometries: sectorGeometries,
            straightModeGeometries: straightModeGeometries, controlLineGeometry: controlLineGeometry,
            cornerGeometries: cornerGeometries, speedTrapGeometry: speedTrapGeometry, overtakeGeometries: overtakeGeometries,
            trackProgress: 1, pitLaneProgress: 0, paddockOpacity: 0, zoomProgress: 0, panX: 0,
            garageOpacity: 0, pitstopOpacity: 0, sectorProgress: sectorProgress, straightModeProgress: straightModeProgress,
            controlLineProgress: controlLineProgress, cornerProgress: cornerProgress,
            speedTrapProgress: speedTrapProgress, overtakeProgress: overtakeProgress,
            replay: replay, followedDriver: input.duelOrder.isEmpty && lapComparisonZoom != nil ? followedDriverNumber : nil,
            followCameraStartPoint: nil, followCameraTransitionStart: nil,
            hitMap: sceneHitMap, focusProgress: focus ? 1 : 0,
            focusX: Double(focusCenter.x), focusY: Double(focusCenter.y),
            focusScale: fixedZoom, sceneRect: sceneRect,
            fitsReplayDrivers: lapComparisonZoom == nil
        )
        .accessibilityLabel("Carte des meilleurs tours")
    }

    func prepareLapComparison(_ input: CircuitLapComparison) async {
        input.onReady(nil)
        lapComparisonError = nil
        lapComparisonSamples = [:]
        lapComparisonCircuit = nil
        geographicMapOpacity = 0
        geographicMap = nil
        do {
            let query = CircuitIdentityDescriptor(
                names: [input.session.location, input.session.circuit_short_name].compactMap { $0 },
                events: [input.eventTitle], circuitKey: input.session.circuit_key,
                meetingKey: input.session.meeting_key, year: input.year
            )
            func match(in circuits: [FIACircuit]) -> FIACircuit? {
                let annual = circuits.filter { $0.metadata.year == input.year }
                return CircuitIdentityResolver.uniqueMatch(query, in: annual) { circuit in
                    CircuitCalibrationLibrary.identity(for: circuit, year: input.year)
                }
            }
            var selected = match(in: (try? CircuitLoader.loadCollection().circuits) ?? [])
            if selected == nil {
                let url = input.archiveURL.appendingPathComponent("v1/fia/resource/\(input.year)/fia_circuits.json")
                if let (data, response) = try? await URLSession.shared.data(from: url),
                   (response as? HTTPURLResponse)?.statusCode == 200,
                   let collection = try? JSONDecoder().decode(FIACircuitCollection.self, from: data) {
                    selected = match(in: collection.circuits)
                }
            }
            try Task.checkCancellation()
            guard let circuit = selected else {
                throw CircuitLocationError.message("Circuit FIA introuvable pour ce Grand Prix. Synchronise les cartes depuis les réglages.")
            }
            try installCircuitGeometry(circuit)
            var path = Path()
            if let first = trackPoints.first {
                path.move(to: first)
                path.addLines(Array(trackPoints.dropFirst()))
            }
            lapComparisonBounds = path.boundingRect
            circuitSessions = [input.session]
            selectedCircuitSessionKey = input.session.id
            activeFilters.insert(.controlLine)
            updateOverlayAnimationTargets(animated: false)
            withAnimation(.easeInOut(duration: 0.28)) { lapComparisonCircuit = circuit }

            let map = await prepareGeographicBackground(circuit)
            try Task.checkCancellation()
            if let map {
                geographicMap = map
                let clock = ContinuousClock()
                let start = clock.now
                let duration = 0.32
                // Feed the map renderer explicit opacity values. Its Canvas can
                // otherwise receive only the final value of the SwiftUI transaction.
                while geographicMapOpacity < 1 {
                    try await Task.sleep(for: .milliseconds(16))
                    let elapsed = start.duration(to: clock.now).components
                    let fraction = min(1, (Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18) / duration)
                    geographicMapOpacity = fraction * fraction * (3 - 2 * fraction)
                }
            }
        } catch {
            if !Task.isCancelled { lapComparisonError = error.localizedDescription }
        }
    }

    func prepareComparisonGPS(_ input: CircuitLapComparison, circuit: FIACircuit) async {
        input.onReady(nil)
        lapComparisonGPSError = nil
        lapComparisonSamples = [:]
        do {
            let transform = try await comparisonCalibration(input, circuit: circuit)
            try Task.checkCancellation()
            guard transform.isUsable else {
                throw CircuitLocationError.message("Calibration GPS inexploitable.")
            }
            let line = circuit.controlLine.position
            let origin = CGPoint(x: line.x, y: line.y)
            let matrix = transform.matrix
            let translation = transform.translation
            guard let track = CircuitComparisonGPS.Track(points: trackPoints, controlLine: origin) else {
                throw CircuitLocationError.message("Tracé FIA inexploitable pour le recalage GPS.")
            }
            let boundaries = circuit.sectorBoundaries ?? []
            let sectorEnds: [CGPoint] = ["S1", "S2"].compactMap { sector in
                guard let marker = boundaries.first(where: { $0.name.uppercased().contains(sector) }) else {
                    return nil
                }
                return CGPoint(x: marker.position.x, y: marker.position.y)
            }
            let end = input.laps.map(\.duration).max() ?? 0
            var samples: [Int: [CircuitLocationSample]] = [:]
            var clocks: [Int: CircuitComparisonClock] = [:]
            for lap in input.laps {
                let calibrated = lap.rawSamples.map { sample in
                    CircuitLocationSample(time: sample.time,
                        x: matrix[0][0] * sample.x + matrix[0][1] * sample.y + translation[0],
                        y: matrix[1][0] * sample.x + matrix[1][1] * sample.y + translation[1])
                }
                let aligned = await CircuitComparisonGPS.align(
                    calibrated, track: track, duration: lap.duration,
                    speed: lap.speedSamples, sectorTimes: lap.sectors, sectorEnds: sectorEnds
                )
                try Task.checkCancellation()
                guard let aligned, let finish = aligned.samples.last else { continue }
                var normalized = aligned.samples
                if end > lap.duration {
                    for time in stride(from: lap.duration + 1, to: end, by: 1) {
                        normalized.append(CircuitLocationSample(time: time, x: finish.x, y: finish.y))
                    }
                    normalized.append(CircuitLocationSample(time: end, x: finish.x, y: finish.y))
                }
                samples[lap.driver] = normalized
                clocks[lap.driver] = aligned.clock
            }
            guard !samples.isEmpty else {
                throw CircuitLocationError.message("Aucun tour GPS n’a pu être recalé sur le tracé FIA.")
            }
            lapComparisonSamples = samples
            input.onReady(clocks)
        } catch {
            if !Task.isCancelled { lapComparisonGPSError = error.localizedDescription }
        }
    }

    func comparisonCalibration(_ input: CircuitLapComparison, circuit: FIACircuit) async throws
        -> CircuitCalibrationRecord.Transform {
        if circuit.metadata.year == 2026 && !PrototypeArchiveMode.enabled {
            let points = BSplineEvaluator.sample(spline: circuit.track.spline, samples: 1200)
                .map { SIMD2<Double>(Double($0.x), Double($0.y)) }
            if let length = circuit.track.officialLengthMeters ?? (circuit.circuitData?.circuitCentrelineLengthKm).map({ $0 * 1000 }),
               length.isFinite, length > 0, points.count > 1 {
                let network = URLSession(configuration: .ephemeral)
                defer { network.invalidateAndCancel() }
                do {
                    return try await PrototypeSessionCalibration.shared.resolve(
                        session: input.session, target: points, trackLengthMeters: length,
                        network: network, service: CircuitLocationService(network: network)
                    )
                } catch {
                    try Task.checkCancellation()
                    // A validated annual transform can still serve a replay of that same geometry.
                }
            }
        }
        let record = try CircuitCalibrationLibrary.nearest(circuit: circuit, year: input.year,
                                                            circuitKey: input.session.circuit_key)
        guard record.year == circuit.metadata.year, let transform = record.transform else {
            throw CircuitLocationError.message("Calibration GPS indisponible pour ce tracé FIA.")
        }
        return transform
    }
}


nonisolated private enum CircuitComparisonGPS {
    private static let maximumGap: TimeInterval = 0.8

    struct Track: Sendable {
        private let points: [CGPoint]
        private let distances: [Double]
        let length: Double
        private var controlDistance: Double

        init?(points source: [CGPoint], controlLine: CGPoint) {
            guard let first = source.first, source.count > 2 else { return nil }
            var points = [first]
            var distances = [0.0]
            for point in Array(source.dropFirst()) + [first] {
                guard let previous = points.last else { continue }
                let step = hypot(Double(point.x - previous.x), Double(point.y - previous.y))
                guard step.isFinite, step > 0.000001 else { continue }
                points.append(point)
                distances.append(distances[distances.count - 1] + step)
            }
            guard points.count > 3, let length = distances.last, length > 0 else { return nil }
            self.points = points
            self.distances = distances
            self.length = length
            self.controlDistance = 0
            self.controlDistance = project(controlLine, in: 0...length)
        }

        func point(at offset: Double) -> CGPoint {
            let wrapped = (offset + controlDistance).truncatingRemainder(dividingBy: length)
            let distance = wrapped < 0 ? wrapped + length : wrapped
            let i = segment(at: distance)
            let fraction = CGFloat((distance - distances[i]) / (distances[i + 1] - distances[i]))
            let a = points[i], b = points[i + 1]
            return CGPoint(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction)
        }

        func project(_ point: CGPoint, in range: ClosedRange<Double>) -> Double {
            let lower = range.lowerBound + controlDistance
            let upper = range.upperBound + controlDistance
            let firstLap = Int(floor(lower / length))
            let lastLap = Int(floor(upper / length))
            var bestDistance = range.lowerBound
            var bestError = Double.infinity
            for lap in firstLap...lastLap {
                let shift = Double(lap) * length
                let start = max(0, lower - shift)
                let end = min(length, upper - shift)
                guard start <= end else { continue }
                for i in segment(at: start)...segment(at: end) {
                    let a = points[i], b = points[i + 1]
                    let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
                    let x = Double(point.x - a.x), y = Double(point.y - a.y)
                    let step = distances[i + 1] - distances[i]
                    let raw = (x * dx + y * dy) / (step * step)
                    let fraction = min(min(1, (end - distances[i]) / step),
                                       max(max(0, (start - distances[i]) / step), raw))
                    let error = hypot(x - fraction * dx, y - fraction * dy)
                    if error < bestError {
                        bestError = error
                        bestDistance = distances[i] + fraction * step + shift - controlDistance
                    }
                }
            }
            return min(range.upperBound, max(range.lowerBound, bestDistance))
        }

        private func segment(at distance: Double) -> Int {
            var low = 0
            var high = distances.count - 1
            while high - low > 1 {
                let mid = (low + high) / 2
                if distances[mid] <= distance { low = mid } else { high = mid }
            }
            return low
        }
    }

    private struct Progress {
        let time: TimeInterval
        let distance: Double
    }

    @concurrent static func align(_ samples: [CircuitLocationSample], track: Track, duration: TimeInterval,
                                  speed: [CircuitComparisonSpeedSample], sectorTimes: [TimeInterval?],
                                  sectorEnds: [CGPoint]) async -> (samples: [CircuitLocationSample], clock: CircuitComparisonClock)? {
        let valid = samples.filter { $0.time.isFinite && $0.x.isFinite && $0.y.isFinite }
        guard valid.count > 2, duration > 0 else { return nil }
        let radius = track.length * 0.04
        let vicinity = -radius...radius
        let nearStart = valid.filter { abs($0.time) <= 1.8 }
        guard let first = nearStart.first, let last = nearStart.last, first.time < last.time else { return nil }
        let direction = track.project(point(last), in: vicinity) >= track.project(point(first), in: vicinity) ? 1.0 : -1.0
        let gpsStart = crossing(valid, near: 0, track: track, direction: direction) ?? 0
        let gpsFinish = crossing(valid, near: duration, track: track, direction: direction) ?? (gpsStart + duration)
        let gpsDuration = gpsFinish - gpsStart
        let rate = abs(gpsDuration - duration) <= 2 && gpsDuration > 0 ? duration / gpsDuration : 1

        let clock = CircuitComparisonClock(gpsStart: gpsStart, rate: rate)
        var timed: [CircuitLocationSample] = []
        for sample in valid {
            let time = clock.replayTime(forGPS: sample.time)
            guard time > -circuitComparisonLeadIn - 2, time < duration, time != 0,
                  (timed.last?.time ?? -.infinity) < time else { continue }
            timed.append(CircuitLocationSample(time: time, x: sample.x, y: sample.y))
        }

        let start = Progress(time: 0, distance: 0)
        let finish = Progress(time: duration, distance: track.length)
        var before: [Progress] = []
        var previous = start
        for sample in timed.reversed() where sample.time < 0 {
            let reach = track.length * max(0.012, (previous.time - sample.time) * 4 / duration)
            let distance = project(point(sample), on: track, direction: direction,
                                   in: (previous.distance - reach)...previous.distance)
            previous = Progress(time: sample.time, distance: distance)
            before.append(previous)
        }
        var lap = [start]
        previous = start
        for sample in timed where sample.time > 0 {
            if Task.isCancelled { return nil }
            let reach = track.length * max(0.012, (sample.time - previous.time) * 4 / duration)
            let upper = min(track.length, previous.distance + reach)
            let distance = project(point(sample), on: track, direction: direction, in: previous.distance...upper)
            previous = Progress(time: sample.time, distance: distance)
            lap.append(previous)
        }
        // A trace that cannot follow the FIA route should not teleport to the finish.
        guard lap.count > 2, previous.distance >= track.length * 0.95,
              duration - previous.time <= 2 else { return nil }
        lap.append(finish)
        let preroll = Array(before.reversed())
        if let driven = speedTrajectory(speed, clock: clock, track: track, direction: direction,
                                        duration: duration, sectorTimes: sectorTimes, sectorEnds: sectorEnds) {
            let prefix = driven.first.map { $0.time >= 0 } == true && !preroll.isEmpty
                ? Array(render(preroll + [start], on: track, direction: direction, finishTime: duration).dropLast())
                : []
            return (prefix + driven, clock)
        }
        return (render(preroll + lap, on: track, direction: direction, finishTime: duration), clock)
    }

    private struct SpeedIntegral {
        let times: [TimeInterval]
        let speeds: [Double]
        let distances: [Double]

        init?(_ source: [CircuitComparisonSpeedSample], clock: CircuitComparisonClock) {
            var times: [TimeInterval] = []
            var speeds: [Double] = []
            for sample in source {
                let time = clock.replayTime(forGPS: sample.time)
                let speed = sample.kilometresPerHour
                guard time.isFinite, speed.isFinite, (0...430).contains(speed),
                      time > (times.last ?? -.infinity) else { continue }
                times.append(time)
                speeds.append(speed / 3.6)
            }
            guard times.count >= 3 else { return nil }

            var filtered = speeds
            for i in 1..<(speeds.count - 1) {
                let span = times[i + 1] - times[i - 1]
                guard span <= 1 else { continue }
                let fraction = (times[i] - times[i - 1]) / span
                let adjacent = speeds[i - 1] + (speeds[i + 1] - speeds[i - 1]) * fraction
                filtered[i] = (speeds[i] + adjacent) / 2
            }
            var distances = [0.0]
            for i in 1..<times.count {
                distances.append(distances[i - 1] + (times[i] - times[i - 1]) * (filtered[i - 1] + filtered[i]) / 2)
            }
            self.times = times
            self.speeds = filtered
            self.distances = distances
        }

        func covers(from start: TimeInterval, to end: TimeInterval) -> Bool {
            guard start >= times[0], end <= times[times.count - 1] else { return false }
            let first = index(at: start)
            let last = index(at: end)
            return (first..<last).allSatisfy { times[$0 + 1] - times[$0] <= 0.9 }
                && (last == times.count - 1 || times[last] == end || times[last + 1] - times[last] <= 0.9)
        }

        func distance(at time: TimeInterval) -> Double {
            let i = index(at: time)
            guard i + 1 < times.count else { return distances[i] }
            let elapsed = time - times[i]
            let acceleration = (speeds[i + 1] - speeds[i]) / (times[i + 1] - times[i])
            return distances[i] + elapsed * (speeds[i] + acceleration * elapsed / 2)
        }

        private func index(at time: TimeInterval) -> Int {
            var low = 0
            var high = times.count
            while low + 1 < high {
                let middle = (low + high) / 2
                if times[middle] <= time { low = middle } else { high = middle }
            }
            return low
        }
    }

    private static func speedTrajectory(_ speed: [CircuitComparisonSpeedSample], clock: CircuitComparisonClock,
                                        track: Track, direction: Double, duration: TimeInterval,
                                        sectorTimes: [TimeInterval?], sectorEnds: [CGPoint])
        -> [CircuitLocationSample]? {
        guard let integral = SpeedIntegral(speed, clock: clock),
              integral.covers(from: 0, to: duration) else { return nil }
        let startDistance = integral.distance(at: 0)
        let travelled = integral.distance(at: duration) - startDistance
        guard travelled > 0 else { return nil }
        let unitsPerMetre = track.length / travelled
        let start = Progress(time: 0, distance: 0)
        let finish = Progress(time: duration, distance: track.length)
        var anchors = [start, finish]

        let times = sectorTimes.compactMap { $0 }
        if times.count == 3, times.allSatisfy({ $0.isFinite && $0 > 0 }),
           abs(times.reduce(0, +) - duration) < 0.5, sectorEnds.count == 2 {
            let distances = sectorEnds.map { project($0, on: track, direction: direction, in: 0...track.length) }
            let secondTime = times[0] + times[1]
            if distances[0] > 0, distances[1] > distances[0], distances[1] < track.length, secondTime < duration {
                let candidate = [start, Progress(time: times[0], distance: distances[0]),
                                 Progress(time: secondTime, distance: distances[1]), finish]
                // Reject inconsistent sector markers rather than introducing a jump.
                if zip(candidate, candidate.dropFirst()).allSatisfy({ a, b in
                    let integrated = (integral.distance(at: b.time) - integral.distance(at: a.time)) * unitsPerMetre
                    return integrated > 0 && abs((b.distance - a.distance) / integrated - 1) <= 0.25
                }) {
                    anchors = candidate
                }
            }
        }

        func location(time: TimeInterval, distance: Double) -> CircuitLocationSample {
            let point = track.point(at: direction * distance)
            return CircuitLocationSample(time: time, x: Double(point.x), y: Double(point.y))
        }

        var result: [CircuitLocationSample] = []
        if integral.covers(from: -circuitComparisonLeadIn, to: 0) {
            let count = Int(circuitComparisonLeadIn * 60)
            for i in 0..<count {
                let time = -circuitComparisonLeadIn + Double(i) / 60
                result.append(location(time: time, distance: (integral.distance(at: time) - startDistance) * unitsPerMetre))
            }
        }
        for (a, b) in zip(anchors, anchors.dropFirst()) {
            if Task.isCancelled { return nil }
            let base = integral.distance(at: a.time)
            let span = integral.distance(at: b.time) - base
            let correction = b.distance - a.distance - span * unitsPerMetre
            let count = max(1, Int(ceil((b.time - a.time) * 60)))
            for i in 0..<count {
                let time = a.time + Double(i) / Double(count) * (b.time - a.time)
                let distance = integral.distance(at: time) - base
                let fraction = min(1, max(0, distance / span))
                // Match the timing marks while preserving a continuous speed at them.
                let weight = fraction * fraction * (3 - 2 * fraction)
                result.append(location(time: time, distance: a.distance + distance * unitsPerMetre + correction * weight))
            }
        }
        result.append(location(time: duration, distance: track.length))
        return result
    }

    private static func point(_ sample: CircuitLocationSample) -> CGPoint {
        CGPoint(x: sample.x, y: sample.y)
    }

    private static func project(_ point: CGPoint, on track: Track, direction: Double,
                                in range: ClosedRange<Double>) -> Double {
        if direction > 0 { return track.project(point, in: range) }
        return -track.project(point, in: (-range.upperBound)...(-range.lowerBound))
    }

    private static func crossing(_ samples: [CircuitLocationSample], near target: TimeInterval,
                                 track: Track, direction: Double) -> TimeInterval? {
        let radius = track.length * 0.035
        let around = samples.filter { abs($0.time - target) <= 1.8 }.map {
            Progress(time: $0.time, distance: project(point($0), on: track, direction: direction, in: -radius...radius))
        }
        var best: TimeInterval?
        for (a, b) in zip(around, around.dropFirst()) {
            guard a.distance <= 0, b.distance >= 0, b.distance > a.distance,
                  b.time > a.time, b.time - a.time <= maximumGap else { continue }
            let time = a.time + (b.time - a.time) * (-a.distance / (b.distance - a.distance))
            if abs(time - target) < (best.map { abs($0 - target) } ?? .infinity) { best = time }
        }
        return best
    }

    private static func render(_ source: [Progress], on track: Track, direction: Double,
                               finishTime: TimeInterval) -> [CircuitLocationSample] {
        // Smooth distance along the track, then keep it nondecreasing.
        var filtered: [Progress] = []
        for i in source.indices {
            let sample = source[i]
            var radius = 0
            while radius < 5, i - radius > 0, i + radius + 1 < source.count,
                  source[i - radius].time - source[i - radius - 1].time <= maximumGap,
                  source[i + radius + 1].time - source[i + radius].time <= maximumGap {
                radius += 1
            }
            let window = source[(i - radius)...(i + radius)]
            let mean = window.reduce(0.0) { $0 + $1.distance } / Double(window.count)
            let weight = min(1, min(abs(sample.time), abs(sample.time - finishTime)) / 0.65)
            let limit = sample.time < 0 ? 0 : track.length
            let distance = min(limit, max(filtered.last?.distance ?? -.infinity,
                                          sample.distance + (mean - sample.distance) * weight))
            filtered.append(Progress(time: sample.time, distance: distance))
        }

        func location(time: TimeInterval, distance: Double) -> CircuitLocationSample {
            let point = track.point(at: direction * distance)
            return CircuitLocationSample(time: time, x: Double(point.x), y: Double(point.y))
        }
        var result: [CircuitLocationSample] = []
        for i in 0..<(filtered.count - 1) {
            let a = filtered[i], b = filtered[i + 1]
            result.append(location(time: a.time, distance: a.distance))
            let gap = b.time - a.time
            // The renderer must not bridge a gap using a long chord across the track.
            guard gap > 0, gap <= 2 else { continue }
            let slope = (b.distance - a.distance) / gap
            let before = i > 0 ? filtered[i - 1] : nil
            let after = i + 2 < filtered.count ? filtered[i + 2] : nil
            let firstSlope = tangent(before, a, b, fallback: slope)
            let lastSlope = tangent(a, b, after, fallback: slope)
            let steps = Int(ceil(gap * 60))
            for index in 1..<steps {
                let t = Double(index) / Double(steps)
                let squared = t * t, cubed = squared * t
                let distance = (2 * cubed - 3 * squared + 1) * a.distance
                    + (cubed - 2 * squared + t) * gap * firstSlope
                    + (-2 * cubed + 3 * squared) * b.distance
                    + (cubed - squared) * gap * lastSlope
                result.append(location(time: a.time + t * gap,
                                       distance: min(b.distance, max(a.distance, distance))))
            }
        }
        if let last = filtered.last { result.append(location(time: last.time, distance: last.distance)) }
        return result
    }

    private static func tangent(_ before: Progress?, _ point: Progress, _ after: Progress?,
                                fallback: Double) -> Double {
        guard let before, let after else { return fallback }
        let previousGap = point.time - before.time, nextGap = after.time - point.time
        guard previousGap > 0, nextGap > 0, previousGap <= maximumGap, nextGap <= maximumGap else {
            return fallback
        }
        let left = (point.distance - before.distance) / previousGap
        let right = (after.distance - point.distance) / nextGap
        guard left > 0, right > 0 else { return 0 }
        let firstWeight = 2 * nextGap + previousGap
        let secondWeight = nextGap + 2 * previousGap
        return (firstWeight + secondWeight) / (firstWeight / left + secondWeight / right)
    }
}
