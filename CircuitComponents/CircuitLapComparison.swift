import SwiftUI
import Observation
import Foundation
import UIKit
import CryptoKit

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

nonisolated struct CircuitLapComparisonKey: EnvironmentKey {
    static var defaultValue: CircuitLapComparison? { nil }
}

extension EnvironmentValues {
    var circuitLapComparison: CircuitLapComparison? {
        get { self[CircuitLapComparisonKey.self] }
        set { self[CircuitLapComparisonKey.self] = newValue }
    }
}

/// Lap-comparison state lives in its own object: a change redraws only the views that read it, not the whole CircuitView.
@Observable final class CircuitLapComparisonState {
    var samples: [Int: [CircuitLocationSample]] = [:]
    var bounds: CGRect = .null
    var error: String?
    var retry = 0
    var circuit: FIACircuit?
    var gpsError: String?
    var gpsRetry = 0
    var zoom: Double? = 1
}

extension CircuitView {
    func lapComparisonPresentation(_ input: CircuitLapComparison) -> some View {
        GeometryReader { viewport in
            if let lapError = lapState.error {
                VStack(spacing: 10) {
                    Text(lapError)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.secondary)
                    Button("Réessayer") { lapState.retry += 1 }.font(.caption)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if lapState.circuit == nil {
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
                        if let gpsError = lapState.gpsError {
                            Button { lapState.gpsRetry += 1 } label: {
                                Image(systemName: "location.slash")
                                    .frame(width: 44, height: 44)
                                    .modifier(CircuitControlGlass(shape: Circle()))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Réessayer le calage GPS. " + gpsError)
                            .padding(.trailing, topControlsHorizontalMargin)
                            .padding(.top, topControlsVerticalMargin + 54)
                        } else if input.duration > 0, !lapState.samples.isEmpty {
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
        .task(id: "\(input.session.id)|\(lapState.retry)") {
            await prepareLapComparison(input)
        }
        .task(id: "\(lapState.circuit?.menuID ?? "")|\(input.laps.map(\.driver))|\(lapState.gpsRetry)") {
            guard let circuit = lapState.circuit, !input.laps.isEmpty else { return }
            await prepareComparisonGPS(input, circuit: circuit)
        }
        .onChange(of: activeFilters) { _, _ in updateOverlayAnimationTargets(animated: true) }
        .onChange(of: input.visibleDrivers) { _, drivers in
            if let followedDriverNumber, !drivers.contains(followedDriverNumber) {
                self.followedDriverNumber = nil
            }
        }
        .onChange(of: input.duelOrder.isEmpty) { _, isOverview in
            lapState.zoom = isOverview ? 1 : nil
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
                if !lapState.samples.isEmpty, !input.visibleDrivers.isEmpty {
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
                lapState.zoom = 1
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
        if lapState.zoom == 1 { lapState.zoom = 4 }
    }

    func observeComparisonDriver(at location: CGPoint, input: CircuitLapComparison) {
        let snapshot = sceneHitMap.snapshot()
        guard let transform = snapshot.sourceToScreen else { return }
        let local = CGPoint(x: location.x - snapshot.origin.x, y: location.y - snapshot.origin.y)
        let nearest = lapState.samples.compactMap { driver, samples -> (driver: Int, distance: CGFloat)? in
            guard input.visibleDrivers.contains(driver),
                  let point = CircuitCarInterpolator.point(in: samples, at: input.cursor) else { return nil }
            let screen = point.applying(transform)
            return (driver, hypot(screen.x - local.x, screen.y - local.y))
        }.min { $0.distance < $1.distance }
        if let nearest, nearest.distance <= 26 { observeComparisonDriver(nearest.driver) }
    }

    var comparisonZoomMenu: some View {
        let automatic = AppHapticMenuItem(id: "auto", title: "Auto", selected: lapState.zoom == nil) {
            lapState.zoom = nil
        }
        let fixed = [1.0, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0].map { value in
            AppHapticMenuItem(id: String(value), title: "×\(Int(value))", selected: lapState.zoom == value) {
                lapState.zoom = value
            }
        }
        return AppHapticMenu(items: [automatic] + fixed, accessibilityTitle: "Zoom du comparatif") {
            Text(lapState.zoom.map { "×\(Int($0))" } ?? "Auto")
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
        let samples = lapState.samples.filter { input.visibleDrivers.contains($0.key) }
        let positions = Dictionary(lastWins: laps.enumerated().map { ($0.element.driver, $0.offset + 1) })
        let names = Dictionary(lastWins: laps.map { ($0.driver, $0.code) })
        let colours = Dictionary(lastWins: laps.map { lap in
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
        let fixedZoom = lapState.zoom ?? 1
        let focus = fixedZoom > 1 && !samples.isEmpty
        let trackCenter = CGPoint(x: lapState.bounds.midX, y: lapState.bounds.midY)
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
            replay: replay, followedDriver: input.duelOrder.isEmpty && lapState.zoom != nil ? followedDriverNumber : nil,
            followCameraStartPoint: nil, followCameraTransitionStart: nil,
            hitMap: sceneHitMap, focusProgress: focus ? 1 : 0,
            focusX: Double(focusCenter.x), focusY: Double(focusCenter.y),
            focusScale: fixedZoom, sceneRect: sceneRect,
            fitsReplayDrivers: lapState.zoom == nil
        )
        .accessibilityLabel("Carte des meilleurs tours")
    }

    func prepareLapComparison(_ input: CircuitLapComparison) async {
        input.onReady(nil)
        lapState.error = nil
        lapState.samples = [:]
        lapState.circuit = nil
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
                if let data = try? await CircuitFIASync.shared.circuitsData(year: input.year, base: input.archiveURL.absoluteString),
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
            lapState.bounds = path.boundingRect
            circuitSessions = [input.session]
            selectedCircuitSessionKey = input.session.id
            activeFilters.insert(.controlLine)
            updateOverlayAnimationTargets(animated: false)
            withAnimation(.easeInOut(duration: 0.28)) { lapState.circuit = circuit }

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
            if !Task.isCancelled { lapState.error = error.localizedDescription }
        }
    }

    func prepareComparisonGPS(_ input: CircuitLapComparison, circuit: FIACircuit) async {
        input.onReady(nil)
        lapState.gpsError = nil
        lapState.samples = [:]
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
            lapState.samples = samples
            input.onReady(clocks)
        } catch {
            if !Task.isCancelled { lapState.gpsError = error.localizedDescription }
        }
    }

    func comparisonCalibration(_ input: CircuitLapComparison, circuit: FIACircuit) async throws
        -> CircuitCalibrationRecord.Transform {
        if circuit.metadata.year == 2026 && !PrototypeArchiveMode.enabled {
            let points = BSplineEvaluator.sample(spline: circuit.track.spline, samples: 1200)
                .map { SIMD2<Double>(Double($0.x), Double($0.y)) }
            if let length = circuit.track.officialLengthMeters ?? (circuit.circuitData?.circuitCentrelineLengthKm).map({ $0 * 1000 }),
               length.isFinite, length > 0, points.count > 1 {
                let network = URLSession(configuration: .serverEphemeral)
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
