// CircuitView.swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

nonisolated var CIRCUIT_DEBUG_PERFORMANCE: Bool { AppDebug.isOn(AppDebug.Key.performance) }
// Journalisation des performances : réservée aux builds DEBUG, afin que les
// builds Release n'exécutent ni l'overlay de mesure invisible ni l'écriture
// du journal sur disque.
#if DEBUG
nonisolated var CIRCUIT_DEBUG_PERFORMANCE_LOGS: Bool { AppDebug.isOn(AppDebug.Key.performanceLogs) }
#else
nonisolated var CIRCUIT_DEBUG_PERFORMANCE_LOGS: Bool { false }
#endif
nonisolated let CIRCUIT_TARGET_FPS: Double = 120
nonisolated let circuitComparisonLeadIn: TimeInterval = 10

struct CircuitView: View {
    @Environment(\.circuitLapComparison) var lapComparison
    @State var lapState = CircuitLapComparisonState()
    @Environment(\.appBottomMenuTrailingSpace) var appBottomMenuTrailingSpace
    @Environment(\.appBottomMenuBottomSpace) var appBottomMenuBottomSpace
    @Environment(\.appBottomControlsOffset) var appBottomControlsOffset
    @Environment(\.appBottomFilterPadding) var appBottomFilterPadding
    @Environment(\.horizontalSizeClass) var circuitHorizontalSizeClass
    @State var usesVerticalCircuitToolbar = false
    @State var duoCircuitFooterHeight: CGFloat = 44
    @State var duoCircuitRailBottom: CGFloat = 0
    @StateObject private var duoFactsNavigation = CircuitDuoFactsRouter()
    @Environment(\EnvironmentValues.appDuoControlsMargin) var duoControlsMargin: CGFloat
    var topControlsHorizontalMargin: CGFloat { usesVerticalCircuitToolbar ? duoControlsMargin : 8 }
    var circuitIsZoomed: Bool { followedDriverNumber != nil || focusedMarkerLabel != nil }
    /// Zoomé, la colonne de droite s'aligne sur le bouton du menu (16 pt) : tout reste sur une verticale.
    var sessionRailHorizontalMargin: CGFloat {
        !usesVerticalCircuitToolbar && circuitIsZoomed ? 16 : topControlsHorizontalMargin
    }
    var topControlsVerticalMargin: CGFloat { usesVerticalCircuitToolbar ? duoControlsMargin : 4 }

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
    @State var haveCircuitControlsAppeared = false
    @AppStorage("appLanguage") var circuitAppLanguage = "system"
    @Environment(F1Selection.self) var f1Selection

    @AppStorage("circuitRealisticSunlight") var realisticSunlight = false
    @State var solarClock = M3DSolarClock()
    @State var isSolarTimePresented = false
    /// Pastille de la carte actuellement saisie (appui long) : clé, position d'origine et point de départ du doigt.
    @State var markerGrab: (key: String, startOffset: CGSize, startPoint: CGPoint)?
    @State var markerRevision = 0
    @State var downloadedAssetsRevision = UUID()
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
        while !Task.isCancelled, isCircuitPageVisible, scenePhase != .background, year == circuitBrowsingYear {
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
            #if DEBUG
            print("Circuit calendar \(year): \(error)")
            #endif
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
                #if DEBUG
                print("Circuit session calendar \(year): \(error)")
                #endif
            }
        }
        guard !Task.isCancelled, year == circuitBrowsingYear else { return true }
        if !dates.isEmpty { circuitCalendarDates[year] = dates }
        #if DEBUG
        print("Circuit calendar \(year): \(dates.count)/\(availableCircuits.count) dated circuits")
        #endif
        for circuit in availableCircuits where dates[circuitIdentifier(circuit)] == nil {
            #if DEBUG
            print("Circuit calendar missing date: \(circuit.metadata.event) / \(circuit.metadata.circuit)")
            #endif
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
    @State var liveFeed: CircuitLiveFeed?
    @State var liveStatus: CircuitLiveStatus?
    /// Retard réglé par appui long sur le bouton rouge, pour caler le direct sur une vidéo.
    @State var liveVideoDelay: Double = 0
    @State var autoSelectedLiveSession: Int?
    @State var liveCircuitSwitch: Int?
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
            .sheet(isPresented: Binding(get: { !usesDuoInfoPanel && isPitLanePresented },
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

    /// Le panneau latéral couvre la moitié gauche : les commandes placées dessous s'effacent.
    var sidePanelIsOpen: Bool {
        usesDuoInfoPanel && (isCircuitInfoPresented || isPenaltiesPresented || isPitLanePresented)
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
                    // Vue zoomée : le filtre est au-dessus du menu, la colonne de droite s'arrête avant lui.
                    let filterBottom: CGFloat = circuitIsZoomed
                        ? (appBottomFilterPadding ?? bottomClearance + 68) : bottomClearance + 16
                    let railHeight = max(100, viewport.size.height - railTop
                        - max(bottomClearance + 68, circuitIsZoomed ? filterBottom + 52 : 0))
                    ZStack {
                        ZStack {
                            Color.clear
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 4)
                                        .onChanged { value in
                                            if isPaddockExpanded { updatePaddockDrag(translation: value.translation.width, size: sceneRect.size) }
                                        }
                                        .onEnded { value in
                                            if isPaddockExpanded { endPaddockDrag(translation: value.translation.width,
                                                predicted: value.predictedEndTranslation.width, size: sceneRect.size) }
                                        }, including: isPaddockExpanded ? .all : .none
                                )
                                .simultaneousGesture(circuitTapGesture(mediaWasOpen: activeSessionPanel == .media && circuitCommandsAreVisible))
                                .simultaneousGesture(markerDragGesture)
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
                                        markerRevision: markerRevision,
                                        focusProgress: focusProgress,
                                        focusX: Double(focusPoint.x), focusY: Double(focusPoint.y),
                                        focusScale: focusScale,
                                        sceneRect: sceneRect.offsetBy(dx: -drawingOrigin.x, dy: -drawingOrigin.y)
                                    )
                                    .environment(\.circuitSessionWeatherStore,
                                        isSessionWeatherVisible ? sessionWeather : nil)
                                    .background(Color.black)
                                    .opacity(prototype3DPresented ? 0 : 1)
                                    .transaction(value: prototype3DPresented) { $0.animation = nil }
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
                                            pushedUp: isSolarTimePresented,
                                            onTap: { [mediaWasOpen = activeSessionPanel == .media, commandsWereHidden = !circuitCommandsAreVisible] point in
                                                handleCircuit3DTap(point, mediaWasOpen: mediaWasOpen, commandsWereHidden: commandsWereHidden)
                                            },
                                            onPaddockPan: { translation, predicted, ended in
                                                guard isPaddockExpanded else { return }
                                                if ended { endPaddockDrag(translation: translation, predicted: predicted, size: sceneRect.size) }
                                                else { updatePaddockDrag(translation: translation, size: sceneRect.size) }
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
                            .opacity(circuitCommandsAreVisible && !sidePanelIsOpen ? 1 : 0)
                            .allowsHitTesting(circuitCommandsAreVisible && !sidePanelIsOpen)
                            .accessibilityHidden(!circuitCommandsAreVisible || sidePanelIsOpen)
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
                            .opacity(circuitCommandsAreVisible && !sidePanelIsOpen ? 1 : 0)
                            .allowsHitTesting(circuitCommandsAreVisible && !sidePanelIsOpen)
                            .accessibilityHidden(!circuitCommandsAreVisible || sidePanelIsOpen)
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
                            .padding(.trailing, 16 + (circuitIsZoomed ? 0 : appBottomMenuTrailingSpace))
                            .padding(.bottom, filterBottom)
                            .offset(y: (circuitCommandsAreVisible ? 0 : 100) + appBottomControlsOffset)
                            .opacity(circuitCommandsAreVisible ? 1 : 0)
                            .allowsHitTesting(circuitCommandsAreVisible)
                            .accessibilityHidden(!circuitCommandsAreVisible)
                            .animation(.easeInOut(duration: 0.35), value: circuitIsZoomed)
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
                            .padding(.horizontal, sessionRailHorizontalMargin)
                            .padding(.top, railTop)
                            .animation(.easeInOut(duration: 0.35), value: circuitIsZoomed)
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
                           followedDriverNumber == nil, !isCircuitTransitioning, !sidePanelIsOpen,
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
                                        x: viewport.size.width - sessionRailHorizontalMargin - 44,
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
            HStack(spacing: 10) {
                CircuitLoadingIndicator(diameter: 20, label: "Loading circuit",
                    isLoading: trackPoints.isEmpty && errorMessage == nil && isCircuitPageVisible)
                if isCircuitPageVisible, let fraction = CircuitDownloadProgress.shared.fraction {
                    ProgressView(value: fraction).frame(width: 90)
                }
            }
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
            // Affichage visible : overlay global (DebugOverlay). Ici seulement le moniteur caché des journaux.
            if CIRCUIT_DEBUG_PERFORMANCE_LOGS && !CIRCUIT_DEBUG_PERFORMANCE && isCircuitPageVisible {
                CircuitPerformanceOverlay()
                    .opacity(0)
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
                get: { isPenaltiesPresented && !usesDuoInfoPanel },
                set: { value in
                    if !usesDuoInfoPanel { isPenaltiesPresented = value }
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
                        if prototype2DMapError != nil {
                            Button("Retry") {
                                prototype2DMapError = nil
                                Task { await loadCircuitCollection(refresh: true) }
                            }
                            .font(.caption.weight(.semibold)).buttonStyle(.bordered)
                        }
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
                guard isCircuitPageVisible, scenePhase != .background, !isCircuitTransitioning else { return }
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
            .task(id: liveAutoSelectionID) { selectLiveSessionIfNeeded() }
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
                guard isCircuitPageVisible, scenePhase != .background, !isCircuitTransitioning else { return }
                await runSessionPlayback()
            }
            .task(id: "\(selectedCircuitSessionKey ?? -1)|\(isCircuitPageVisible)|\(String(describing: scenePhase))") {
                guard isCircuitPageVisible, scenePhase != .background, let session = selectedCircuitSessionKey else { return }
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
                    if usesDuoInfoPanel, isCircuitInfoPresented || isPenaltiesPresented || isPitLanePresented {
                        Group {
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
                        }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .onDisappear { resumePendingDriverFollow() }
                    }
                }
                .animation(.easeInOut(duration: 0.3), value: isCircuitInfoPresented)
                .animation(.easeInOut(duration: 0.3), value: isPenaltiesPresented)
                .animation(.easeInOut(duration: 0.25), value: pitLaneContentHeight)
            }
            .sheet(isPresented: Binding(
                get: { isCircuitInfoPresented && !usesDuoInfoPanel },
                set: { value in
                    if !usesDuoInfoPanel { isCircuitInfoPresented = value }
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
