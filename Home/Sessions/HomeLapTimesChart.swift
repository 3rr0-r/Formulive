import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeLapTimesChart: View {
    typealias Series = HomeSessionArchive.LapTimeSeries

    let series: [Series]
    let standings: [HomeFIADecisions.ChampionshipDriver]
    let endMinute: Double
    let compound: String?
    @Binding var zoomed: Bool
    let readySession: Int?
    let loading: Bool
    let outgoingAt: Date?
    let axisChange: AxisChange?
    let weather: [HomeLapWeatherBand]
    let weatherMetrics: Set<HomeLapWeatherBand.Metric>
    let trackFlags: [HomeSessionArchive.TrackFlagSample]
    let presence: [HomeSessionArchive.TrackPresenceSample]
    let axisSpace: String
    @Binding var axisBounds: [HomeLapInspectorContent.Axis: CGRect]
    @Binding var mutedDrivers: Set<Int>
    @Binding var entrance: HomeLapChartEntrance
    @Binding var inspector: HomeLapInspectorContent?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animating = true

    static let eraseDuration: TimeInterval = 0.55
    private static let driverFadeDuration: TimeInterval = 0.28
    private var ready: Bool { readySession != nil }

    private let axisDuration: TimeInterval = 0.56
    private let gridDuration: TimeInterval = 0.30
    private let traceDuration: TimeInterval = 1.15
    private let legendStagger: TimeInterval = 0.036

    private struct Entrance: Equatable {
        let session: Int?
        let drivers: Int
        let outgoingAt: Date?
        let axisChangeAt: Date?
    }

    struct DurationScale: Equatable {
        let fastest: Double
        let slowest: Double

        init(fastest: Double, slowest: Double) {
            self.fastest = fastest
            self.slowest = slowest
        }

        init?(series: [Series], compound: String?) {
            var lower = Double.infinity
            var upper = -Double.infinity
            for driver in series {
                for lap in driver.points where compound == nil || lap.compound == compound {
                    lower = min(lower, lap.duration)
                    upper = max(upper, lap.duration)
                }
            }
            guard lower.isFinite, upper.isFinite else { return nil }
            fastest = lower
            slowest = upper
        }
    }

    struct AxisChange {
        let previous: DurationScale
        let next: DurationScale
        let startedAt: Date

        func progress(at now: Date) -> Double {
            let t = min(1, max(0, now.timeIntervalSince(startedAt) / HomeLapTimesChart.eraseDuration))
            return t * t * (3 - 2 * t)
        }

        func scale(at now: Date) -> DurationScale {
            let fraction = progress(at: now)
            return DurationScale(fastest: previous.fastest + (next.fastest - previous.fastest) * fraction,
                                 slowest: previous.slowest + (next.slowest - previous.slowest) * fraction)
        }
    }

    private struct RevealPoint {
        let driver: Int
        let index: Int
        let score: Double
        let axisGate: Double
    }

    private static let leftGutter: CGFloat = 44
    private static let rightGutter: CGFloat = 53
    static let pageSwipeEdge: CGFloat = 16
    private static let topInset: CGFloat = 20
    private static let plotInsets: CGFloat = 54
    private static let temperatureHeight: CGFloat = 65
    private static let windHeight: CGFloat = 18
    private static let timeAxisHeight: CGFloat = 38

    private var temperatures: [HomeLapWeatherBand] {
        weather.filter { ($0.metric == .air || $0.metric == .track) && weatherMetrics.contains($0.metric) }
    }

    private var wind: HomeLapWeatherBand? {
        weatherMetrics.contains(.wind) ? weather.first { $0.metric == .wind } : nil
    }

    private var showsTemperatures: Bool {
        weatherMetrics.contains(.air) || weatherMetrics.contains(.track)
    }

    private var weatherHeight: CGFloat {
        (showsTemperatures ? Self.temperatureHeight : 0) + (weatherMetrics.contains(.wind) ? Self.windHeight : 0)
    }

    private struct DriverFade: Equatable {
        let from: Double
        let startedAt: Date
    }

    @State private var driverFades: [Int: DriverFade] = [:]
    private typealias Axis = HomeLapInspectorContent.Axis

    private struct Inspection {
        let axis: Axis
        let value: Double
        let fingerOffset: CGFloat
        let startedAt: Date
    }

    @State private var selection: Inspection?
    @State private var inspectionExpiry: Date?
    @State private var inspectionClosing = false
    @GestureState private var touchingAxis: Axis? = nil

    private struct ViewportGesture {
        var translation: CGFloat = 0
        var magnification: CGFloat = 1
        var anchor: CGFloat = 0.5
    }

    struct PanMotion {
        let startedAt: Date
        let start: Double
        let end: Double
        let duration: TimeInterval
        var elasticLength: Double? = nil

        private static let stiffness = 0.42
        private static let stretchLimit = 0.28

        static func resisted(_ excess: Double, length: Double) -> Double {
            let limit = length * stretchLimit
            return stiffness * excess / (1 + abs(excess) / limit)
        }

        func position(at now: Date) -> Double {
            let elapsed = max(0, now.timeIntervalSince(startedAt))
            guard elapsed > 0 else { return start }
            guard elapsed < duration else { return end }
            let remaining = 1 - elapsed / duration
            let weight = remaining * remaining * remaining
            guard let elasticLength else { return end + (start - end) * weight }

            // Ease out the visible stretch, then convert back to the raw gesture position.
            let stretch = Self.resisted(start - end, length: elasticLength) * weight
            let limit = elasticLength * Self.stretchLimit
            return end + stretch / (Self.stiffness - abs(stretch) / limit)
        }
    }

    @State private var panMotion: PanMotion?
    @State private var panStart = 0.0
    @State private var zoomFactor = 1.0
    @GestureState private var viewportGesture = ViewportGesture()

    struct TeamStyle {
        let colour: Color
        let dashed: Bool
    }

    static func teamColour(_ value: String?) -> Color? {
        let hex = value?.trimmingCharacters(in: CharacterSet(charactersIn: "#")) ?? ""
        guard hex.count == 6, let rgb = UInt32(hex, radix: 16) else { return nil }
        return Color(red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                     blue: Double(rgb & 255) / 255)
    }

    var body: some View {
        observedChart
            .accessibilityLabel("Temps au tour par pilote")
            .accessibilityHint("Pincez le graphique pour zoomer. Glissez sur un axe pour inspecter les données.")
            .accessibilityAdjustableAction { direction in
                adjustAccessiblePan(direction)
            }
    }

    private var observedChart: some View {
        scheduledChart
            .onChange(of: touchingAxis) { (_: Axis?, activeAxis: Axis?) in
                if activeAxis == nil { scheduleInspectionExpiry() }
            }
            .onChange(of: outgoingAt) { clearInspection() }
            .onChange(of: readySession) { clearInspection() }
            .onChange(of: endMinute) { updatePanBounds() }
    }

    private var scheduledChart: some View {
        let entranceID = Entrance(session: readySession, drivers: series.count, outgoingAt: outgoingAt,
                                  axisChangeAt: axisChange?.startedAt)
        let panID: Date? = panMotion?.startedAt
        return chartViewport
            .task(id: entranceID) { await scheduleEntrance() }
            .task(id: driverFades) { await finishDriverFades() }
            .task(id: panID) { await finishPan() }
            .task(id: inspectionExpiry) { await expireInspection() }
    }

    private var chartViewport: some View {
        let paused = panMotion == nil
        let schedule: AnimationTimelineSchedule = .animation(minimumInterval: 1.0 / 60.0, paused: paused)
        return GeometryReader { viewport in
            SwiftUI.TimelineView(schedule) { timeline in
                let date: Date = paused ? Date.now : timeline.date
                chart(in: viewport.size, at: date)
            }
        }
    }

    private func updatePanBounds() {
        panMotion = nil
        let lastStart = endMinute - endMinute / zoomFactor
        panStart = min(max(0, panStart), lastStart)
    }

    private func adjustAccessiblePan(_ direction: AccessibilityAdjustmentDirection) {
        guard zoomed else { return }
        let window = endMinute / zoomFactor
        stopPan(at: Date.now)
        switch direction {
        case .increment: panStart = min(endMinute - window, panStart + window / 3)
        case .decrement: panStart = max(0, panStart - window / 3)
        @unknown default: break
        }
    }

    private func chart(in size: CGSize, at now: Date) -> some View {
        let window = timeWindow(for: viewportGesture, width: size.width, at: now)
        let rect = plotRect(in: size)
        let timeAxis = CGRect(x: rect.minX, y: rect.maxY - 4,
                              width: rect.width, height: Self.timeAxisHeight)
        let durationAxis = CGRect(x: rect.maxX, y: rect.minY,
                                  width: Self.rightGutter - Self.pageSwipeEdge, height: rect.height)
        let scale = DurationScale(series: series, compound: compound)
        let hasAxes = ready && outgoingAt == nil && rect.width > 0 && rect.height > 0
        let hasDurationAxis = hasAxes && scale != nil
        let excludedAxes = hasDurationAxis ? [timeAxis, durationAxis] : (hasAxes ? [timeAxis] : [])
        let content = hasAxes ? inspectionContent(in: window) : nil
        return plot(from: window.lowerBound, to: window.upperBound, height: size.height)
            .clipped()
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    if hasAxes {
                        axisInteraction(.time, in: timeAxis, plot: rect, window: window, scale: scale)
                    }
                    if hasDurationAxis {
                        axisInteraction(.duration, in: durationAxis, plot: rect, window: window, scale: scale)
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if hasAxes, let selection {
                    ZStack {
                        selectionOverlay(selection, plot: rect, window: window, scale: scale)
                    }
                    .allowsHitTesting(false)
                }
            }
            .simultaneousGesture(zoomGesture(width: size.width, excluding: excludedAxes),
                                 including: ready ? .all : .none)
            .onChange(of: content, initial: true) { inspector = content }
            .onChange(of: hasAxes) {
                if !hasAxes { axisBounds.removeAll() }
            }
            .onChange(of: hasDurationAxis) {
                if !hasDurationAxis { axisBounds.removeValue(forKey: .duration) }
            }
    }

    private func timeWindow(for gesture: ViewportGesture, width: CGFloat, at now: Date) -> ClosedRange<Double> {
        let origin = panMotion?.position(at: now) ?? panStart
        let length = endMinute / boundedZoom(gesture.magnification)
        let raw = rawStart(for: gesture, width: width, origin: origin)
        let edge = min(endMinute - length, max(0, raw))
        let excess = raw - edge
        let first = edge + (reduceMotion ? 0 : PanMotion.resisted(excess, length: length))
        return first...(first + length)
    }

    private func rawStart(for gesture: ViewportGesture, width: CGFloat, origin: Double) -> Double {
        let plotWidth = max(1, width - Self.leftGutter - Self.rightGutter)
        let oldLength = endMinute / zoomFactor
        let length = endMinute / boundedZoom(gesture.magnification)
        let anchor = unit(Double((gesture.anchor * width - Self.leftGutter) / plotWidth))
        let shift = Double(gesture.translation / plotWidth) * length
        return origin + anchor * (oldLength - length) - shift
    }

    private func boundedZoom(_ magnification: CGFloat) -> Double {
        min(12, max(1, zoomFactor * Double(magnification)))
    }

    private func zoomGesture(width: CGFloat, excluding axes: [CGRect]) -> some Gesture {
        DragGesture(minimumDistance: 8).simultaneously(with: MagnifyGesture())
            .updating($viewportGesture) { value, state, _ in
                let drag = value.second == nil ? chartDrag(value.first, width: width, excluding: axes) : nil
                state.translation = drag?.translation.width ?? 0
                state.magnification = value.second?.magnification ?? 1
                state.anchor = value.second?.startAnchor.x ?? 0.5
            }
            .onChanged { value in
                guard chartDrag(value.first, width: width, excluding: axes) != nil || value.second != nil else { return }
                stopPan(at: .now, clamped: false)
            }
            .onEnded { value in
                let drag = value.second == nil ? chartDrag(value.first, width: width, excluding: axes) : nil
                guard drag != nil || value.second != nil else { return }
                let gesture = ViewportGesture(translation: drag?.translation.width ?? 0,
                                              magnification: value.second?.magnification ?? 1,
                                              anchor: value.second?.startAnchor.x ?? 0.5)
                finishViewportGesture(gesture, width: width, predictedWidth: drag?.predictedEndTranslation.width)
            }
    }

    private func finishViewportGesture(_ gesture: ViewportGesture, width: CGFloat, predictedWidth: CGFloat?) {
        let start = rawStart(for: gesture, width: width, origin: panStart)
        let factor = boundedZoom(gesture.magnification)
        zoomFactor = factor > 1.015 ? factor : 1
        zoomed = zoomFactor > 1
        guard let predictedWidth, zoomed else {
            panMotion = nil
            panStart = min(endMinute - endMinute / zoomFactor, max(0, start))
            return
        }
        let plotWidth = max(1, width - Self.leftGutter - Self.rightGutter)
        let projected = Double((predictedWidth - gesture.translation) / plotWidth)
        releasePan(from: start, projected: projected)
    }

    private func chartDrag(_ drag: DragGesture.Value?, width: CGFloat, excluding axes: [CGRect]) -> DragGesture.Value? {
        guard zoomed, let drag, drag.startLocation.x < width - Self.pageSwipeEdge,
              !axes.contains(where: { $0.contains(drag.startLocation) }) else { return nil }
        return drag
    }

    private func releasePan(from start: Double, projected: Double) {
        let length = endMinute / zoomFactor
        let limit = endMinute - length
        let projectedStart = start - min(1.75, max(-1.75, projected)) * length
        let end = min(limit, max(0, projectedStart))
        if reduceMotion {
            panStart = min(limit, max(0, start))
            panMotion = nil
            return
        }
        let now = Date.now
        let startEdge = min(limit, max(0, start))
        if start != startEdge {
            panMotion = PanMotion(startedAt: now, start: start, end: startEdge, duration: 0.30,
                                  elasticLength: length)
        } else if abs(end - start) >= length * 0.004 {
            let distance = abs(end - start)
            let projectedDistance = abs(projectedStart - start)
            let duration = max(0.10, 0.45 * distance / projectedDistance)
            panMotion = PanMotion(startedAt: now, start: start, end: end, duration: duration)
        } else {
            panStart = end
            panMotion = nil
            return
        }
        panStart = start
    }

    private func stopPan(at now: Date, clamped: Bool = true) {
        guard let panMotion else { return }
        let position = panMotion.position(at: now)
        panStart = clamped ? min(endMinute - endMinute / zoomFactor, max(0, position)) : position
        self.panMotion = nil
    }

    private func finishPan() async {
        guard let motion = panMotion else { return }
        let remaining = motion.startedAt.addingTimeInterval(motion.duration).timeIntervalSinceNow
        do {
            if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
        } catch { return }
        guard !Task.isCancelled, panMotion?.startedAt == motion.startedAt else { return }
        panStart = motion.end
        panMotion = nil
    }

    private func plotRect(in size: CGSize) -> CGRect {
        CGRect(x: Self.leftGutter, y: Self.topInset,
               width: size.width - Self.leftGutter - Self.rightGutter,
               height: size.height - Self.plotInsets - weatherHeight)
    }

    private func axisInteraction(_ axis: Axis, in hitBox: CGRect, plot: CGRect,
                                 window: ClosedRange<Double>, scale: DurationScale?) -> some View {
        Color.clear
            .frame(width: hitBox.width, height: hitBox.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($touchingAxis) { _, active, _ in active = axis }
                .onChanged { drag in
                    let value: Double
                    if axis == .time {
                        let fraction = unit(Double(drag.location.x / plot.width))
                        value = min(endMinute, max(0, window.lowerBound + fraction * (window.upperBound - window.lowerBound)))
                    } else if let scale {
                        let fraction = unit(Double(drag.location.y / plot.height))
                        value = scale.slowest - fraction * (scale.slowest - scale.fastest)
                    } else { return }
                    let fingerOffset = axis == .time ? min(hitBox.height - 4, max(0, drag.location.y - 4)) : 0
                    select(axis, value: value, fingerOffset: fingerOffset)
                }
                .onEnded { _ in scheduleInspectionExpiry() })
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named(axisSpace))
            } action: { bounds in
                axisBounds[axis] = bounds
            }
            .padding(.leading, hitBox.minX)
            .padding(.top, hitBox.minY)
            .accessibilityHidden(true)
    }

    private func select(_ axis: Axis, value: Double, fingerOffset: CGFloat) {
        let now = Date.now
        let begins = selection?.axis != axis || inspectionExpiry != nil
        if begins {
            HomeHaptics.selection()
            stopPan(at: now)
        }
        inspectionExpiry = nil
        inspectionClosing = false
        let startedAt = begins ? now : selection?.startedAt ?? now
        selection = Inspection(axis: axis, value: value, fingerOffset: fingerOffset, startedAt: startedAt)
    }

    private func scheduleInspectionExpiry() {
        if selection != nil, inspectionExpiry == nil {
            inspectionExpiry = .now.addingTimeInterval(2.5)
        }
    }

    private func expireInspection() async {
        guard let expiry = inspectionExpiry else { return }
        do {
            try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow)))
        } catch { return }
        guard !Task.isCancelled, inspectionExpiry == expiry else { return }
        inspectionClosing = true
        do { try await Task.sleep(for: .milliseconds(460)) }
        catch { return }
        guard !Task.isCancelled, inspectionExpiry == expiry else { return }
        clearInspection()
    }

    private func clearInspection() {
        inspectionExpiry = nil
        inspectionClosing = false
        selection = nil
        inspector = nil
    }

    @ViewBuilder
    private func selectionOverlay(_ selection: Inspection, plot: CGRect, window: ClosedRange<Double>,
                                  scale: DurationScale?) -> some View {
        if selection.axis == .time, window.contains(selection.value) {
            let fraction = (selection.value - window.lowerBound) / (window.upperBound - window.lowerBound)
            let x = plot.minX + plot.width * CGFloat(fraction)
            let length = plot.height + selection.fingerOffset
            HomeLapSelectionLine(axis: .time, length: length, closing: inspectionClosing)
                .id(selection.startedAt)
                .position(x: x, y: plot.minY + length / 2)
        } else if selection.axis == .duration, let scale {
            let span = scale.slowest - scale.fastest
            let fraction = span > 0 ? unit((scale.slowest - selection.value) / span) : 0.5
            let y = plot.minY + plot.height * CGFloat(fraction)
            HomeLapSelectionLine(axis: .duration, length: plot.width, closing: inspectionClosing)
                .id(selection.startedAt)
                .position(x: plot.midX, y: y)
            HomeLapDurationBadge(value: selection.value, width: Self.rightGutter - 2, closing: inspectionClosing)
                .id(selection.startedAt)
                .position(x: plot.maxX + Self.rightGutter / 2, y: y)
        }
    }

    private func inspectionContent(in window: ClosedRange<Double>) -> HomeLapInspectorContent? {
        guard let selection else { return nil }
        let value = selection.value
        if selection.axis == .duration {
            let drivers = series.compactMap { driver -> HomeLapInspectorContent.Driver? in
                let nearest = driver.points.lazy.filter {
                    window.contains($0.minute) && (compound == nil || $0.compound == compound)
                        && abs($0.duration - value) <= 0.25
                }.min { abs($0.duration - value) < abs($1.duration - value) }
                guard let nearest else { return nil }
                return .init(id: driver.id, code: driver.code, duration: nearest.duration,
                             colour: driver.driver?.teamColour)
            }.sorted {
                let left = abs($0.duration - value)
                let right = abs($1.duration - value)
                return left == right ? $0.code < $1.code : left < right
            }
            return .init(axis: .duration, title: HomeSessionArchive.formatted(value), drivers: drivers,
                         closing: inspectionClosing)
        }
        let flag = trackFlags.last { $0.minute <= value }?.flag
        var readings = HomeLapWeatherBand.Metric.allCases.map { metric in
            let reading = weather.first { $0.metric == metric }?.value(at: value)
            return HomeLapInspectorContent.Reading(id: metric.shortTitle,
                                                    value: reading.map { metric.formatted($0) } ?? "—")
        }
        let count = presence.last { $0.minute <= value }?.count
        readings.append(.init(id: "Pilotes en piste", value: count.map { String($0) } ?? "—"))
        let stamp = String(HomeSessionArchive.formatted(value * 60).dropLast(4))
        return .init(axis: .time, title: stamp, flag: flag, flagTitle: flagTitle(flag), readings: readings,
                     closing: inspectionClosing)
    }

    private func flagTitle(_ flag: CircuitRaceFlag?) -> String {
        switch flag {
        case .some(.yellow): "Drapeau jaune"
        case .some(.doubleYellow): "Double drapeau jaune"
        case .some(.red): "Drapeau rouge"
        case .some(.safetyCar): "Voiture de sécurité"
        case .some(.virtualSafetyCar): "Voiture de sécurité virtuelle"
        case .some(.green): "Drapeau vert"
        case .some(.chequered): "Drapeau à damier"
        case nil: "Drapeau non renseigné"
        }
    }

    private var sceneEnd: Date {
        let axesEnd = entrance.axes?.addingTimeInterval(axisDuration + gridDuration) ?? .distantFuture
        guard let legendStart = entrance.legend, !series.isEmpty else { return axesEnd }
        let legendEnd = legendStart.addingTimeInterval(Double(series.count - 1) * legendStagger + 0.38)
        return max(axesEnd, legendEnd)
    }

    private func scheduleEntrance() async {
        let now = Date.now
        if entrance.axes == nil { entrance.axes = now }
        if entrance.legend == nil, !series.isEmpty {
            let axes = entrance.axes ?? now
            entrance.legend = max(now, axes.addingTimeInterval(0.23))
        }
        if let readySession, entrance.sessionKey != readySession, outgoingAt == nil {
            entrance.sessionKey = readySession
            entrance.traces = now
        }
        let traceEnd = entrance.traces?.addingTimeInterval(traceDuration) ?? .distantPast
        let eraseEnd = outgoingAt?.addingTimeInterval(Self.eraseDuration) ?? .distantPast
        let axisEnd = axisChange?.startedAt.addingTimeInterval(Self.eraseDuration) ?? .distantPast
        let end = max(sceneEnd, traceEnd, eraseEnd, axisEnd)
        animating = !reduceMotion && end > now
        guard animating else { return }
        do { try await Task.sleep(for: .seconds(end.timeIntervalSince(now))) }
        catch { return }
        animating = false
    }

    private func plot(from start: Double, to end: Double, height: CGFloat) -> some View {
        let visible = series.map { driver in
            var filtered = driver
            filtered.points = driver.points.filter { compound == nil || $0.compound == compound }
            return filtered
        }
        let scale = DurationScale(series: series, compound: compound)
        let bottom = scale?.fastest ?? 0
        let top = scale?.slowest ?? 0
        let windowPoints = visible.flatMap(\.points).filter { start <= $0.minute && $0.minute <= end }
        let minuteStep = max(zoomed ? 0.25 : 1, tickInterval(end - start))
        let ordered = visible.sorted { $0.code == $1.code ? $0.id < $1.id : $0.code < $1.code }
        let labelHeight = max(0, height - Self.plotInsets - weatherHeight)
        let labelSpacing = labelHeight / CGFloat(max(1, ordered.count))

        let styles = Self.teamStyles(for: series, standings: standings)
        let revealOrder = ordered.flatMap { driver in
            driver.points.enumerated().map { index, lap in
                let horizontal = (lap.minute - start) / max(1e-6, end - start)
                let vertical = top == bottom ? 0.5 : (lap.duration - bottom) / (top - bottom)
                return RevealPoint(driver: driver.id, index: index, score: horizontal + vertical,
                                   axisGate: unit(max(horizontal, vertical)))
            }
        }.sorted {
            if $0.score != $1.score { return $0.score < $1.score }
            return ($0.driver, $0.index) < ($1.driver, $1.index)
        }
        var ranks = Dictionary(lastWins: ordered.map {
            ($0.id, Array(repeating: 0, count: $0.points.count))
        })
        var gates: [Double] = []
        for (rank, point) in revealOrder.enumerated() {
            ranks[point.driver]?[point.index] = rank
            gates.append(max(gates.last ?? 0, point.axisGate))
        }

        let currentTicks = ready ? (axisChange?.next ?? scale).map { durationTicks(for: $0) } ?? [] : []
        let previousTicks = axisChange.map { durationTicks(for: $0.previous) } ?? []
        let data = PlotData(start: start, end: end, fastest: bottom, slowest: top,
                            minuteTicks: axisTicks(from: max(0, start), to: min(endMinute, end), step: minuteStep),
                            durationTicks: currentTicks, previousDurationTicks: previousTicks,
                            drivers: ordered, styles: styles,
                            ranks: ranks, gates: gates, labelSpacing: labelSpacing)
        return animatedPlot(data)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .topLeading) {
                driverButtons(ordered, rowHeight: labelSpacing)
            }
            .accessibilityValue("\(ordered.count) pilotes, \(windowPoints.count) tours")
    }

    private func driverButtons(_ drivers: [Series], rowHeight: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(drivers) { driver in
                let muted = mutedDrivers.contains(driver.id)
                Button {
                    toggleDriver(driver.id)
                } label: {
                    Color.clear
                        .frame(width: Self.leftGutter, height: rowHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(driver.driver?.fullName ?? driver.code)
                .accessibilityValue(muted ? "Chronos atténués" : "Chronos au premier plan")
            }
        }
        .padding(.top, Self.topInset)
    }

    private func toggleDriver(_ id: Int) {
        HomeHaptics.selection()
        let now = Date.now
        if !reduceMotion {
            driverFades[id] = DriverFade(from: driverOpacity(id, at: now), startedAt: now)
        }
        if mutedDrivers.contains(id) { mutedDrivers.remove(id) }
        else { mutedDrivers.insert(id) }
    }

    private func driverOpacity(_ id: Int, at now: Date) -> Double {
        let target: Double = mutedDrivers.contains(id) ? 0.25 : 1
        guard !reduceMotion, let fade = driverFades[id] else { return target }
        let t = unit(now.timeIntervalSince(fade.startedAt) / Self.driverFadeDuration)
        return fade.from + (target - fade.from) * t * t * (3 - 2 * t)
    }

    private func finishDriverFades() async {
        guard let start = driverFades.values.map(\.startedAt).max() else { return }
        let remaining = start.addingTimeInterval(Self.driverFadeDuration).timeIntervalSinceNow
        if remaining > 0 {
            do { try await Task.sleep(for: .seconds(remaining)) }
            catch { return }
        }
        if !Task.isCancelled { driverFades.removeAll() }
    }

    private struct PlotData {
        let start: Double
        let end: Double
        let fastest: Double
        let slowest: Double
        let minuteTicks: [Double]
        let durationTicks: [Double]
        let previousDurationTicks: [Double]
        let drivers: [Series]
        let styles: [Int: TeamStyle]
        let ranks: [Int: [Int]]
        let gates: [Double]
        let labelSpacing: CGFloat
    }

    private struct PlotGeometry {
        let rect: CGRect
        let start: Double
        let end: Double
        let fastest: Double
        let slowest: Double

        func x(_ minute: Double) -> CGFloat {
            let fraction = (minute - start) / (end - start)
            return rect.minX + rect.width * CGFloat(fraction)
        }

        func y(_ duration: Double) -> CGFloat {
            guard slowest > fastest else { return rect.midY }
            let fraction = (duration - fastest) / (slowest - fastest)
            return rect.maxY - rect.height * CGFloat(fraction)
        }

        func point(for lap: Series.Point) -> CGPoint {
            CGPoint(x: x(lap.minute), y: y(lap.duration))
        }
    }

    private struct DrawingFrame {
        let now: Date
        let elapsed: TimeInterval
        let legendElapsed: TimeInterval
        let axisProgress: Double
        let scaleProgress: Double
        let fadeSpan: Double
        let revealPosition: Double
    }

    private func animatedPlot(_ data: PlotData) -> some View {
        let paused = (!animating && driverFades.isEmpty) || reduceMotion
        let schedule: AnimationTimelineSchedule = .animation(minimumInterval: 1.0 / 60, paused: paused)
        return SwiftUI.TimelineView(schedule) { timeline in
            drawingView(data, at: paused ? Date.now : timeline.date)
        }
    }

    private func drawingView(_ data: PlotData, at now: Date) -> some View {
        let frame = drawingFrame(at: now, pointCount: data.gates.count)
        let erased = outgoingAt.map { now.timeIntervalSince($0) >= Self.eraseDuration } ?? !ready
        let showLoading = loading && erased && (reduceMotion || now >= sceneEnd)
        return Canvas { context, size in
            drawPlot(context, size: size, data: data, frame: frame)
        }
        .overlay {
            if showLoading {
                ProgressView()
                    .accessibilityLabel("Chargement des chronos")
            }
        }
    }

    private func drawingFrame(at now: Date, pointCount: Int) -> DrawingFrame {
        let elapsed = entrance.axes.map { now.timeIntervalSince($0) } ?? 0
        let legendElapsed = entrance.legend.map { now.timeIntervalSince($0) } ?? -Double.infinity
        let axisProgress: Double = reduceMotion ? 1 : unit(elapsed / axisDuration)
        let scaleProgress = reduceMotion ? 1 : axisChange?.progress(at: now) ?? 1
        let progress: Double
        if let outgoingAt {
            let beforeErase = entrance.traces.map { outgoingAt.timeIntervalSince($0) } ?? traceDuration
            let eraseProgress = unit(now.timeIntervalSince(outgoingAt) / Self.eraseDuration)
            progress = unit(beforeErase / traceDuration) * (1 - eraseProgress)
        } else if reduceMotion {
            progress = 1
        } else if let readySession, entrance.sessionKey == readySession, let traceStart = entrance.traces {
            progress = unit(now.timeIntervalSince(traceStart) / traceDuration)
        } else {
            progress = 0
        }
        let count = Double(pointCount)
        let fadeSpan = max(1, count * 0.13)
        let revealPosition = progress * (count + fadeSpan + 1)
        return DrawingFrame(now: now, elapsed: elapsed, legendElapsed: legendElapsed, axisProgress: axisProgress,
                            scaleProgress: scaleProgress, fadeSpan: fadeSpan, revealPosition: revealPosition)
    }

    private func drawPlot(_ context: GraphicsContext, size: CGSize, data: PlotData, frame: DrawingFrame) {
        let rect = plotRect(in: size)
        guard rect.width > 0, rect.height > 0, data.end > data.start else { return }
        let scale = reduceMotion ? axisChange?.next : axisChange?.scale(at: frame.now)
        let geometry = PlotGeometry(rect: rect, start: data.start, end: data.end,
                                    fastest: scale?.fastest ?? data.fastest, slowest: scale?.slowest ?? data.slowest)
        drawRain(in: context, geometry: geometry)
        drawAxes(in: context, size: size, geometry: geometry, data: data, frame: frame)
        drawWeather(in: context, geometry: geometry)
        for (index, driver) in data.drivers.enumerated() {
            guard let style = data.styles[driver.id] else { continue }
            let colour = style.colour.opacity(driverOpacity(driver.id, at: frame.now))
            let dash: [CGFloat] = style.dashed ? [3, 3] : []
            let labelY = rect.minY + (CGFloat(index) + 0.5) * data.labelSpacing
            let age = frame.legendElapsed - Double(index) * legendStagger
            drawDriverLabel(driver.code, in: context, x: rect.minX, y: labelY,
                            fontSize: min(11, data.labelSpacing), colour: colour, dash: dash, age: age)
        }

        guard frame.revealPosition > 0 else { return }
        var traces = context
        traces.clip(to: Path(rect.insetBy(dx: -1.6, dy: -1.6)))
        for muted in [true, false] {
            for driver in data.drivers where mutedDrivers.contains(driver.id) == muted {
                guard let style = data.styles[driver.id], let ranks = data.ranks[driver.id],
                      !driver.points.isEmpty else { continue }
                let dash: [CGFloat] = style.dashed ? [3, 3] : []
                let opacity = driverOpacity(driver.id, at: frame.now)
                if opacity < 1 {
                    var background = traces
                    background.opacity = opacity
                    background.drawLayer { layer in
                        drawTrace(driver.points, in: layer, geometry: geometry, ranks: ranks,
                                  gates: data.gates, colour: style.colour, dash: dash, frame: frame)
                    }
                } else {
                    drawTrace(driver.points, in: traces, geometry: geometry, ranks: ranks,
                              gates: data.gates, colour: style.colour, dash: dash, frame: frame)
                }
            }
        }
    }

    private func drawRain(in context: GraphicsContext, geometry: PlotGeometry) {
        guard weatherMetrics.contains(.rain), let rain = weather.first(where: { $0.metric == .rain }) else { return }
        let colour = Color(red: 0.08, green: 0.21, blue: 0.39)
        for segment in rain.segments where segment.value > 0 {
            let start = max(geometry.start, segment.start)
            let end = min(geometry.end, segment.end)
            guard end > start else { continue }
            let x = geometry.x(start)
            let rect = CGRect(x: x, y: geometry.rect.minY,
                              width: geometry.x(end) - x, height: geometry.rect.height)
            context.fill(Path(rect), with: .color(colour))
        }
    }

    private func drawWeather(in context: GraphicsContext, geometry: PlotGeometry) {
        let top = geometry.rect.maxY + 36
        if showsTemperatures {
            drawTemperatures(in: context, geometry: geometry, top: top)
        }
        if let wind {
            let y = top + (showsTemperatures ? Self.temperatureHeight : 0) + 5
            drawWind(wind, in: context, geometry: geometry, y: y)
        }
    }

    private func drawTemperatures(in context: GraphicsContext, geometry: PlotGeometry, top: CGFloat) {
        let bands = temperatures
        guard let lowest = bands.map({ $0.range.lowerBound }).min(),
              let highest = bands.map({ $0.range.upperBound }).max() else {
            drawLabel("Températures indisponibles", in: context,
                      at: CGPoint(x: geometry.rect.midX, y: top + 26))
            return
        }
        let lower = floor(lowest / 2) * 2
        let upper = max(lower + 4, ceil(highest / 2) * 2)
        let left = geometry.rect.minX
        let right = geometry.rect.maxX
        let bottom = top + 50
        func y(_ value: Double) -> CGFloat {
            bottom - (bottom - top) * CGFloat((value - lower) / (upper - lower))
        }

        for tick in [lower, (lower + upper) / 2, upper] {
            let level = y(tick)
            drawLine(in: context, from: CGPoint(x: left, y: level),
                     to: CGPoint(x: right, y: level), fraction: 1)
            drawLabel("\(Int(tick)) °C", in: context, at: CGPoint(x: right + 6, y: level),
                      anchor: .leading, fontSize: 8)
        }

        for (index, band) in bands.enumerated() {
            let metric = band.metric
            drawLabel(metric.shortTitle, in: context, at: CGPoint(x: 0, y: top + 13 + CGFloat(index) * 19),
                      anchor: .leading, colour: metric.colour)
            var path = Path()
            var previousEnd: Double?
            for segment in band.segments {
                let start = max(geometry.start, segment.start)
                let end = min(geometry.end, segment.end)
                guard end > start else { continue }
                let level = y(segment.value)
                let point = CGPoint(x: geometry.x(start), y: level)
                if previousEnd == start { path.addLine(to: point) }
                else { path.move(to: point) }
                path.addLine(to: CGPoint(x: geometry.x(end), y: level))
                previousEnd = end
            }
            context.stroke(path, with: .color(metric.colour),
                           style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
        }
    }

    private func drawWind(_ band: HomeLapWeatherBand, in context: GraphicsContext, geometry: PlotGeometry, y: CGFloat) {
        let plot = geometry.rect
        let metric = band.metric
        let backing = CGRect(x: plot.minX, y: y - 4, width: plot.width, height: 8)
        context.fill(Path(backing), with: .color(.white.opacity(0.08)))
        drawLabel(metric.shortTitle, in: context, at: CGPoint(x: 0, y: y),
                  anchor: .leading, colour: metric.colour)
        let span = band.range.upperBound - band.range.lowerBound
        for segment in band.segments {
            let start = max(geometry.start, segment.start)
            let end = min(geometry.end, segment.end)
            guard end > start else { continue }
            let level = span > 0 ? unit((segment.value - band.range.lowerBound) / span) : 0.5
            let height = 2 + 6 * CGFloat(level)
            let x = geometry.x(start)
            let rect = CGRect(x: x, y: y + 4 - height, width: geometry.x(end) - x, height: height)
            context.fill(Path(rect), with: .color(metric.colour.opacity(0.76)))
        }
        if let value = band.value(at: geometry.end) {
            drawLabel(metric.formatted(value), in: context, at: CGPoint(x: plot.maxX + 6, y: y),
                      anchor: .leading, colour: metric.colour, fontSize: 8)
        }
    }

    private func drawLabel(_ value: String, in context: GraphicsContext, at point: CGPoint,
                           anchor: UnitPoint = .center, colour: Color = .secondary,
                           fontSize: CGFloat = 9, opacity: Double = 1, scale: CGFloat = 1) {
        let font = Font.system(size: fontSize, weight: .medium, design: .monospaced)
        let text = Text(verbatim: value).font(font).foregroundColor(colour)
        var layer = context
        layer.opacity = opacity
        layer.translateBy(x: point.x, y: point.y)
        layer.scaleBy(x: scale, y: scale)
        layer.draw(layer.resolve(text), at: .zero, anchor: anchor)
    }

    private func drawLine(in context: GraphicsContext, from: CGPoint, to: CGPoint, fraction: Double,
                          colour: Color = .white.opacity(0.14), opacity: Double = 1) {
        let amount = CGFloat(fraction)
        let x = from.x + (to.x - from.x) * amount
        let y = from.y + (to.y - from.y) * amount
        var path = Path()
        path.move(to: from)
        path.addLine(to: CGPoint(x: x, y: y))
        context.stroke(path, with: .color(colour.opacity(opacity)), lineWidth: 1)
    }

    private func drawAxes(in context: GraphicsContext, size: CGSize, geometry: PlotGeometry,
                          data: PlotData, frame: DrawingFrame) {
        let plot = geometry.rect
        let origin = CGPoint(x: plot.minX, y: plot.maxY)
        let axisColour = Color.white.opacity(0.45)
        drawLine(in: context, from: origin, to: CGPoint(x: plot.maxX, y: plot.maxY),
                 fraction: frame.axisProgress, colour: axisColour)
        drawLine(in: context, from: origin, to: CGPoint(x: plot.minX, y: plot.minY),
                 fraction: frame.axisProgress, colour: axisColour)
        drawLabel("Pilotes", in: context, at: CGPoint(x: 0, y: 4), anchor: .leading, opacity: frame.axisProgress)
        drawLabel("Chrono", in: context, at: CGPoint(x: size.width, y: 4), anchor: .trailing, opacity: frame.axisProgress)
        drawLabel("Temps de session", in: context, at: CGPoint(x: plot.midX, y: plot.maxY + 29),
                  opacity: frame.axisProgress)

        for minute in data.minuteTicks {
            let x = geometry.x(minute)
            let fraction = (minute - data.start) / (data.end - data.start)
            let progress = tickProgress(at: fraction, elapsed: frame.elapsed)
            guard progress > 0 else { continue }
            drawLine(in: context, from: CGPoint(x: x, y: plot.maxY), to: CGPoint(x: x, y: plot.minY),
                     fraction: progress)
            let time = HomeSessionArchive.formatted(minute * 60)
            drawLabel(String(time.dropLast(4)), in: context, at: CGPoint(x: x, y: plot.maxY + 11),
                      opacity: min(1, progress * 4))
        }

        drawDurationTicks(in: context, geometry: geometry, data: data, frame: frame)
    }

    private func drawDurationTicks(in context: GraphicsContext, geometry: PlotGeometry,
                                   data: PlotData, frame: DrawingFrame) {
        let plot = geometry.rect
        if data.durationTicks.isEmpty, frame.scaleProgress >= 1 || data.previousDurationTicks.isEmpty {
            for index in 0...4 {
                let fraction = Double(index) / 4
                let position = plot.maxY - plot.height * CGFloat(fraction)
                let progress = tickProgress(at: fraction, elapsed: frame.elapsed)
                drawLine(in: context, from: CGPoint(x: plot.minX, y: position),
                         to: CGPoint(x: plot.maxX, y: position), fraction: progress)
            }
            return
        }

        let previous = Set(data.previousDurationTicks)
        let current = Set(data.durationTicks)
        let ticks = frame.scaleProgress < 1 ? current.union(previous) : current
        for duration in ticks.sorted() {
            let y = geometry.y(duration)
            let position = min(plot.maxY, max(plot.minY, y))
            let distance = abs(y - position)
            let edgeOpacity = unit(1 - Double(distance) / 16)
            let transitionOpacity: Double
            if frame.scaleProgress >= 1 || (previous.contains(duration) && current.contains(duration)) {
                transitionOpacity = 1
            } else if previous.contains(duration) {
                transitionOpacity = 1 - frame.scaleProgress
            } else {
                transitionOpacity = frame.scaleProgress
            }
            let opacity = transitionOpacity * edgeOpacity
            guard opacity > 0 else { continue }
            let fraction = Double((plot.maxY - position) / plot.height)
            let progress = tickProgress(at: fraction, elapsed: frame.elapsed)
            guard progress > 0 else { continue }
            drawLine(in: context, from: CGPoint(x: plot.minX, y: position),
                     to: CGPoint(x: plot.maxX, y: position), fraction: progress, opacity: opacity)
            let time = HomeSessionArchive.formatted(duration)
            let value = zoomed ? time : String(time.dropLast(2))
            drawLabel(value, in: context, at: CGPoint(x: plot.maxX + 6, y: position),
                      anchor: .leading, opacity: min(1, progress * 4) * opacity)
        }
    }

    private func durationTicks(for scale: DurationScale) -> [Double] {
        let step = tickInterval(scale.slowest - scale.fastest)
        return axisTicks(from: scale.fastest, to: scale.slowest, step: step).map { tick in
            (tick * 1_000_000).rounded() / 1_000_000
        }
    }

    private func tickProgress(at fraction: Double, elapsed: TimeInterval) -> Double {
        if reduceMotion { return 1 }
        let delay = axisDuration * fraction
        return unit((elapsed - delay) / gridDuration)
    }

    private func drawDriverLabel(_ code: String, in context: GraphicsContext, x: CGFloat, y: CGFloat,
                                 fontSize: CGFloat, colour: Color, dash: [CGFloat], age: TimeInterval) {
        let appear: Double = reduceMotion ? 1 : unit(age / 0.31)
        if appear > 0 {
            drawLabel(code, in: context, at: CGPoint(x: 0, y: y), anchor: .leading,
                      colour: colour, fontSize: fontSize, opacity: min(1, appear * 4),
                      scale: legendScale(at: appear))
        }
        let keyProgress: Double = reduceMotion ? 1 : unit((age - 0.14) / 0.23)
        guard keyProgress > 0 else { return }
        let start = x - 19
        let end = start + 13 * CGFloat(keyProgress)
        var key = Path()
        key.move(to: CGPoint(x: start, y: y))
        key.addLine(to: CGPoint(x: end, y: y))
        context.stroke(key, with: .color(colour), style: StrokeStyle(lineWidth: 1.5, dash: dash))
    }

    private func drawTrace(_ laps: [Series.Point], in context: GraphicsContext, geometry: PlotGeometry,
                           ranks: [Int], gates: [Double], colour: Color, dash: [CGFloat], frame: DrawingFrame) {
        let levels = 10
        var normal = Array(repeating: Path(), count: levels + 1)
        var gaps = normal
        var dots = normal
        var marks = normal
        var previousNormalEnd: Int?
        var previousBucket: Int?

        func axisOpacity(for rank: Int) -> Double {
            guard frame.axisProgress < 1 else { return 1 }
            let progress = frame.axisProgress - gates[rank]
            return unit(progress * 9)
        }
        func opacityIndex(_ opacity: Double) -> Int {
            let level = opacity * Double(levels)
            return Int(level.rounded(.up))
        }

        for (index, lap) in laps.enumerated() {
            let point = geometry.point(for: lap)
            let rank = ranks[index]
            let pointProgress = (frame.revealPosition - Double(rank)) / frame.fadeSpan
            let dotAlpha = unit(pointProgress) * axisOpacity(for: rank)
            if dotAlpha > 0, geometry.start <= lap.minute, lap.minute <= geometry.end {
                let dot = CGRect(x: point.x - 1.6, y: point.y - 1.6, width: 3.2, height: 3.2)
                let bucket = opacityIndex(dotAlpha)
                dots[bucket].addEllipse(in: dot)
                let before = index > 0 && laps[index - 1].stint == lap.stint
                    ? geometry.point(for: laps[index - 1]) : nil
                let after = index + 1 < laps.count && laps[index + 1].stint == lap.stint
                    ? geometry.point(for: laps[index + 1]) : nil
                appendPointMarks(at: point, before: before, after: after, dashed: !dash.isEmpty,
                                 to: &marks[bucket])
            }
            guard index > 0 else { continue }
            let previous = laps[index - 1]
            guard previous.stint == lap.stint else { continue }
            let lastRank = max(ranks[index - 1], rank)
            let time = frame.revealPosition - Double(lastRank + 1)
            let alpha = unit(time / frame.fadeSpan) * axisOpacity(for: lastRank)
            guard alpha > 0 else { continue }
            let bucket = opacityIndex(alpha)
            let draw = CGFloat(unit(time))
            let from = geometry.point(for: previous)
            let x = from.x + (point.x - from.x) * draw
            let y = from.y + (point.y - from.y) * draw
            let to = CGPoint(x: x, y: y)
            if lap.lapNumber == previous.lapNumber + 1 {
                if previousNormalEnd != index - 1 || previousBucket != bucket {
                    normal[bucket].move(to: from)
                }
                normal[bucket].addLine(to: to)
                previousNormalEnd = draw == 1 ? index : nil
                previousBucket = bucket
            } else {
                gaps[bucket].move(to: from)
                gaps[bucket].addLine(to: to)
            }
        }
        for bucket in 1...levels {
            let alpha = Double(bucket) / Double(levels)
            if !gaps[bucket].isEmpty {
                context.stroke(gaps[bucket], with: .color(colour.opacity(alpha * 0.42)), lineWidth: 0.625)
            }
            if !normal[bucket].isEmpty {
                context.stroke(normal[bucket], with: .color(colour.opacity(alpha * 0.85)),
                               style: StrokeStyle(lineWidth: 1.25, dash: dash))
            }
            if !dots[bucket].isEmpty {
                context.stroke(marks[bucket], with: .color(colour.opacity(alpha * 0.78)), lineWidth: 0.85)
                context.fill(dots[bucket], with: .color(colour.opacity(alpha)))
            }
        }
    }

    private func appendPointMarks(at point: CGPoint, before: CGPoint?, after: CGPoint?,
                                  dashed: Bool, to path: inout Path) {
        func opposite(_ neighbour: CGPoint) -> CGPoint {
            CGPoint(x: 2 * point.x - neighbour.x, y: 2 * point.y - neighbour.y)
        }
        let intervals: [ClosedRange<CGFloat>] = dashed ? [2.0...2.85, 3.75...4.6] : [2.0...4.6]
        for neighbour in [before ?? after.map(opposite), after ?? before.map(opposite)].compactMap({ $0 }) {
            let dx = neighbour.x - point.x
            let dy = neighbour.y - point.y
            let distance = CGFloat(hypot(Double(dx), Double(dy)))
            for interval in intervals {
                let end = min(interval.upperBound, distance / 2)
                guard end > interval.lowerBound else { continue }
                let from = interval.lowerBound / distance
                let to = end / distance
                path.move(to: CGPoint(x: point.x + dx * from, y: point.y + dy * from))
                path.addLine(to: CGPoint(x: point.x + dx * to, y: point.y + dy * to))
            }
        }
    }

    private func unit(_ value: Double) -> Double { min(1, max(0, value)) }

    private func legendScale(at progress: Double) -> CGFloat {
        guard progress < 1 else { return 1 }
        let damping: Double = exp(-5.8 * progress)
        let oscillation: Double = cos(9 * progress)
        let scale: Double = 1 - damping * oscillation
        return CGFloat(max(0.08, scale))
    }

    private func axisTicks(from start: Double, to end: Double, step: Double) -> [Double] {
        guard end > start else { return [start] }
        let inner = stride(from: ceil(start / step) * step, to: end, by: step)
            .filter { $0 > start + step / 3 && $0 < end - step / 3 }
        return [start] + inner + [end]
    }

    static func teamStyles(for series: [Series],
                                       standings: [HomeFIADecisions.ChampionshipDriver]) -> [Int: TeamStyle] {
        let ranks = Dictionary(lastWins: series.compactMap { driver -> (Int, Int)? in
            HomeFIADecisions.championshipPosition(for: driver.driver?.fullName, in: standings)
                .map { (driver.id, $0) }
        })
        var styles: [Int: TeamStyle] = [:]
        for team in Dictionary(grouping: series, by: \.teamKey).values {
            let members = team.sorted { lhs, rhs in
                let leftRank = ranks[lhs.id] ?? Int.max
                let rightRank = ranks[rhs.id] ?? Int.max
                if leftRank != rightRank { return leftRank < rightRank }
                let leftBest = lhs.points.map(\.duration).min() ?? .infinity
                let rightBest = rhs.points.map(\.duration).min() ?? .infinity
                return leftBest == rightBest ? lhs.id < rhs.id : leftBest < rightBest
            }
            let colour = members.lazy.compactMap { Self.teamColour($0.driver?.teamColour) }.first ?? .gray
            for (index, driver) in members.enumerated() {
                styles[driver.id] = TeamStyle(colour: colour, dashed: index > 0)
            }
        }
        return styles
    }

    private func tickInterval(_ range: Double) -> Double {
        let rough = max(0.01, range / 5)
        let base = pow(10, floor(log10(rough)))
        let step = rough / base
        return base * (step <= 1 ? 1 : step <= 2 ? 2 : step <= 5 ? 5 : 10)
    }

}
