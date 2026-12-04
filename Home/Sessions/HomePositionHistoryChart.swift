import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomePositionHistoryChart: View {
    typealias Archive = HomeSessionArchive
    typealias History = Archive.PositionHistory
    typealias PanMotion = HomeLapTimesChart.PanMotion

    let history: History
    let ready: Bool
    let details: Archive.PositionDetails?
    let standings: [HomeFIADecisions.ChampionshipDriver]
    let mode: HomePositionChartMode
    let axisSpace: String
    @Binding var zoomed: Bool
    @Binding var timelineBounds: CGRect?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var intro: Date?
    @State private var readyAt: Date?
    @State private var gridSettled = false
    @State private var skip: Skip?
    @State private var hasPlayed = false
    @State private var pan: PanMotion?
    @State private var panStart = 0.0
    @State private var zoomFactor = 1.0
    @State private var verticalWindow = 0.0...1.0
    @GestureState private var gesture = ViewportGesture()
    @State private var muted: Set<Int> = []
    @State private var fades: [Int: Fade] = [:]
    @State private var verticalFade: VerticalFade?
    @State private var timelineDragWindow: ClosedRange<Double>?
    @State private var timelineHapticLap: Int?
    @State private var timelineCoasting = false
    @State private var rankResolution: DetailLevel = .lap
    @State private var rankMorph: RankMorph?

    private typealias DetailLevel = Archive.PositionDetails.Resolution

    private enum FlagKind {
        case yellow, red, safetyCar, virtualSafetyCar

        init?(_ state: CircuitRaceFlag) {
            switch state {
            case .yellow, .doubleYellow: self = .yellow
            case .red: self = .red
            case .safetyCar: self = .safetyCar
            case .virtualSafetyCar: self = .virtualSafetyCar
            default: return nil
            }
        }

        var colour: Color {
            switch self {
            case .red: .red
            case .safetyCar: .orange
            case .yellow, .virtualSafetyCar: .yellow
            }
        }

        func title(zones: [History.FlagZone]) -> String? {
            switch self {
            case .safetyCar: return "SC"
            case .virtualSafetyCar: return "VSC"
            case .yellow:
                let sectors = zones.filter(\.timed)
                return sectors.isEmpty ? nil : sectors.map(\.title).joined(separator: "/")
            case .red: return nil
            }
        }
    }

    private struct Fade: Equatable {
        let from: Double
        let start: Date
    }

    private struct VerticalFade {
        let start: Date
        let mode: HomePositionChartMode
        let from: ClosedRange<Double>
    }

    private struct RankMorph {
        let start: Date
        let from: [DetailLevel: Double]
    }

    private struct ViewportGesture {
        var translation: CGFloat = 0
        var magnification: CGFloat = 1
        var anchor: CGFloat = 0.5
        var verticalDrag = 0.0
        var verticalAnchor = 0.5
    }

    private struct Skip {
        let date: Date
        let window: ClosedRange<Double>
        let frontier: Double
        let grid: Double
    }

    private struct Frame {
        let now: Date
        let window: ClosedRange<Double>
        let frontier: Double
        let grid: Double
        let labels: Double
    }

    private struct Plot {
        let rect: CGRect
        let window: ClosedRange<Double>
        let vertical: ClosedRange<Double>
        let detail: DetailLevel

        var detailInset: CGFloat {
            switch detail {
            case .lap: 0
            case .sector: 12
            case .miniSector: 22
            }
        }

        func x(_ value: Double) -> CGFloat {
            let fraction = (value - window.lowerBound) / (window.upperBound - window.lowerBound)
            return rect.minX + rect.width * CGFloat(fraction)
        }

        func y(_ value: Double) -> CGFloat {
            let fraction = (value - vertical.lowerBound) / (vertical.upperBound - vertical.lowerBound)
            return rect.minY + rect.height * CGFloat(fraction)
        }
    }

    private typealias RankVertex = Archive.PositionDetails.RankVertex
    private typealias RankPath = Archive.PositionDetails.RankPath

    private struct DriverEdgeLabel: Identifiable {
        let id: Int
        let code: String
        let index: Int
        var y: CGFloat
    }

    private struct LappingTrail: Identifiable {
        let id: Int
        let path: Path
        let badge: CGPoint?
    }

    private let leftGutter: CGFloat = 38
    private var rightGutter: CGFloat { mode == .position ? 28 : 49 }
    private let gridDuration: TimeInterval = 0.48
    private let dataDelay: TimeInterval = 0.70
    private let zoomOutDuration: TimeInterval = 0.40
    private let rankMorphDuration: TimeInterval = 0.28
    private var introWindowLength: Double { min(history.isQualifying ? 10 : 7, history.end) }
    private var revealDuration: TimeInterval {
        max(5, history.nominalEnd * 0.36) * history.playbackEnd / history.end
    }

    private var styles: [Int: HomeLapTimesChart.TeamStyle] {
        let series = history.traces.map { trace in
            Archive.LapTimeSeries(id: trace.id, driver: trace.driver, points: [])
        }
        return HomeLapTimesChart.teamStyles(for: series, standings: standings)
    }

    var body: some View {
        plotArea
            .onAppear(perform: startIntro)
            .onChange(of: ready) { _, _ in startRevealIfReady() }
            .task(id: intro) { await finishGrid() }
            .task(id: skip?.date ?? revealStart) { await finishIntro() }
            .task(id: pan?.startedAt) { await finishPan() }
            .task(id: fades) { await finishFades() }
            .task(id: rankMorph?.start) { await finishRankMorph() }
            .onDisappear { zoomed = false }
    }

    private var plotArea: some View {
        let animatingIntro = intro != nil && (!gridSettled || readyAt != nil)
        let paused = !animatingIntro && pan == nil && fades.isEmpty && rankMorph == nil
        let schedule: AnimationTimelineSchedule = .animation(minimumInterval: 1.0 / 60, paused: paused)
        let teamStyles = styles
        let bounds = verticalBounds(excluding: muted)
        return GeometryReader { viewport in
            SwiftUI.TimelineView(schedule) { timeline in
                let now: Date = paused ? .now : timeline.date
                let plotWidth = max(1, viewport.size.width - leftGutter - rightGutter)
                let frame = animationFrame(now: now, width: plotWidth)
                let size = CGSize(width: viewport.size.width, height: max(1, viewport.size.height - 28))
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Text("Positions en piste")
                            .font(.subheadline.weight(.semibold))
                            .accessibilityAddTraits(.isHeader)
                            .fixedSize(horizontal: true, vertical: false)
                        sessionTimeline(window: frame.window, now: frame.now)
                            .padding(.trailing, 4)
                            .opacity(ready ? 1 : 0)
                            .allowsHitTesting(ready)
                            .accessibilityHidden(!ready)
                    }
                    .frame(height: 28)
                    chart(in: size, frame: frame, styles: teamStyles, bounds: bounds)
                }
            }
        }
        .accessibilityLabel(history.isQualifying ? "Évolution des positions en qualification" : "Évolution des positions en course")
    }

    private func chart(in size: CGSize, frame: Frame, styles: [Int: HomeLapTimesChart.TeamStyle],
                       bounds: ClosedRange<Double>) -> some View {
        let fullVertical = visibleVerticalBounds(bounds, at: frame.now)
        let vertical = timeViewport(in: fullVertical)
        let labelPitch: CGFloat = 12
        let ranks = history.traces.compactMap { $0.points.first?.rank }.map(Double.init)
        let above = mode == .position ? ranks.reduce(0.0) { $0 + unit(vertical.lowerBound - $1) } : 0
        let below = mode == .position ? ranks.reduce(0.0) { $0 + unit($1 - vertical.upperBound) } : 0
        let top = 10 + CGFloat(above) * labelPitch
        let normalGutter: CGFloat = history.isQualifying ? 35 : history.lappingGuides.isEmpty ? 23 : 31
        let showsFlagSpace = !ready || !history.flags.isEmpty
        let axisGutter: CGFloat = showsFlagSpace ? (history.isQualifying ? 53 : 42) : normalGutter
        let width = max(1, size.width - leftGutter - rightGutter)
        let detail = detailLevel(for: frame.window)
        let bottom = axisGutter + 22 + CGFloat(below) * labelPitch
        let rect = CGRect(x: leftGutter, y: top, width: width, height: max(1, size.height - bottom - top))
        let plot = Plot(rect: rect, window: frame.window, vertical: vertical, detail: detail)
        let guideTime = intro == nil ? history.playbackEnd : frame.frontier
        let trails = lappingTrails(plot: plot, frontier: guideTime)
        let rankPaths = displayedRankPaths(weights: rankWeights(at: frame.now))
        let followsWindow = plot.window.upperBound - plot.window.lowerBound < history.end - 1e-8
        return Canvas { context, _ in
            drawChart(in: context, plot: plot, frame: frame, styles: styles, trails: trails, rankPaths: rankPaths)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(SpatialTapGesture().onEnded { value in
            if rect.contains(value.location) { accelerate(frame) }
        })
        .simultaneousGesture(zoomGesture(size: size, rect: rect), including: intro == nil ? .all : .none)
        .overlay(alignment: .topLeading) {
            if followsWindow {
                driverEdgeButtons(right: false, plot: plot, frame: frame, styles: styles, rankPaths: rankPaths)
            } else {
                driverButtons(plot: plot, frame: frame, styles: styles, labelPitch: labelPitch)
            }
            if mode == .position {
                driverEdgeButtons(right: true, plot: plot, frame: frame, styles: styles, rankPaths: rankPaths)
            }
        }
        .overlay(alignment: .topLeading) {
            ForEach(trails) { trail in
                if let point = trail.badge {
                    lapBadge(trail.id).position(x: point.x, y: point.y)
                }
            }
            .allowsHitTesting(false)
        }
        .onChange(of: detail, initial: true) { _, level in changeRankResolution(to: level) }
    }

    private func sessionTimeline(window: ClosedRange<Double>, now: Date) -> some View {
        let raw = timelineDragWindow != nil || timelineCoasting ? pan?.position(at: now) ?? panStart : nil
        let ribbon = timelineWindow(for: window, rawStart: raw)
        return GeometryReader { geometry in
            let travel = max(1, geometry.size.width - 12)
            Canvas { context, size in
                drawSessionTicks(in: context, size: size, window: ribbon,
                                 selection: (window.lowerBound + window.upperBound) / 2)
            }
            .mask {
                LinearGradient(stops: [.init(color: .clear, location: 0),
                                       .init(color: .white, location: 0.05),
                                       .init(color: .white, location: 0.95),
                                       .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard abs(value.translation.width) >= 2 || timelineDragWindow != nil else { return }
                    let start = timelineCoasting ? pan?.position(at: .now) ?? window.lowerBound : window.lowerBound
                    let length = window.upperBound - window.lowerBound
                    let origin = timelineDragWindow ?? (start...(start + length))
                    timelineDragWindow = origin
                    updateTimelineDrag(value, origin: origin, travel: travel, released: false)
                }
                .onEnded { value in
                    if let origin = timelineDragWindow {
                        updateTimelineDrag(value, origin: origin, travel: travel, released: true)
                    } else if abs(value.translation.width) < 2 {
                        let fraction = unit(Double((value.location.x - 6) / travel))
                        let coordinate = ribbon.lowerBound + fraction * (ribbon.upperBound - ribbon.lowerBound)
                        seek(to: coordinate, preserving: window)
                    }
                    timelineDragWindow = nil
                })
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(axisSpace)) } action: { timelineBounds = $0 }
        .accessibilityLabel("Frise de la session")
        .accessibilityValue(timelineAccessibilityValue(at: (window.lowerBound + window.upperBound) / 2))
        .accessibilityAdjustableAction { direction in
            let midpoint = (window.lowerBound + window.upperBound) / 2
            let step = max(0.25, min(1, (window.upperBound - window.lowerBound) / 3))
            switch direction {
            case .increment: seek(to: midpoint + step, preserving: window)
            case .decrement: seek(to: midpoint - step, preserving: window)
            @unknown default: break
            }
        }
    }

    private func timelineWindow(for graph: ClosedRange<Double>, rawStart: Double? = nil) -> ClosedRange<Double> {
        let graphLength = graph.upperBound - graph.lowerBound
        let length = min(history.end, max(5, sqrt(history.end * graphLength)))
        let limit = max(0, history.end - graphLength)
        let graphStart = min(limit, max(0, graph.lowerBound))
        let center = graphStart + graphLength / 2
        let normalStart = min(history.end - length, max(0, center - length / 2))
        let stretch: Double
        if let rawStart, !reduceMotion {
            let edge = min(limit, max(0, rawStart))
            stretch = PanMotion.resisted(rawStart - edge, length: length)
        } else {
            stretch = graph.lowerBound - graphStart
        }
        let start = normalStart + stretch
        return start...(start + length)
    }

    private func drawSessionTicks(in context: GraphicsContext, size: CGSize,
                                  window: ClosedRange<Double>, selection: Double) {
        let width = max(1, size.width - 12)
        let baseline = size.height - 7
        let span = window.upperBound - window.lowerBound
        func x(_ value: Double) -> CGFloat { 6 + width * CGFloat((value - window.lowerBound) / span) }
        let laps = (0...Int(history.nominalEnd)).map(Double.init)
        let major: [Double]
        let minor: [Double]
        if history.isQualifying {
            let finishes = (details?.reference ?? []).filter { $0.segment == nil && $0.sector == 3 }.map(\.x)
            major = finishes.isEmpty ? laps : [0] + finishes
            minor = zip(major, major.dropFirst()).flatMap { start, end -> [Double] in
                let length = end - start
                guard length > 0, length <= 3 else { return [] }
                return [start + length / 3, start + 2 * length / 3]
            }
        } else {
            major = laps
            minor = laps.dropLast().flatMap { [$0 + 1.0 / 3.0, $0 + 2.0 / 3.0] }
        }

        let center = x(selection)
        for position in minor where window.contains(position) {
            let at = x(position)
            stroke(from: CGPoint(x: at, y: baseline - 5), to: CGPoint(x: at, y: baseline),
                   in: context, colour: .white.opacity(0.32))
        }
        for position in major where window.contains(position) {
            let at = x(position)
            let opacity = 0.80 - 0.30 * min(1, abs(at - center) / max(1, width / 2))
            stroke(from: CGPoint(x: at, y: baseline - 12), to: CGPoint(x: at, y: baseline),
                   in: context, colour: .white.opacity(Double(opacity)))
        }
        stroke(from: CGPoint(x: center, y: baseline - 15), to: CGPoint(x: center, y: baseline + 3),
               in: context, colour: .white)
    }

    private func updateTimelineDrag(_ drag: DragGesture.Value, origin: ClosedRange<Double>,
                                    travel: CGFloat, released: Bool) {
        let length = timelineGraphLength(preserving: origin)
        let ribbon = timelineWindow(for: origin)
        let ribbonLength = ribbon.upperBound - ribbon.lowerBound
        let speed = min(18, ribbonLength)
        let midpoint = (origin.lowerBound + origin.upperBound) / 2
        let offset = Double(drag.translation.width / travel) * speed
        let raw = midpoint - length / 2 - offset
        if released {
            timelineHapticLap = nil
        } else if !history.isQualifying {
            let center = min(history.end - length / 2, max(length / 2, raw + length / 2))
            let lap = Int(center.rounded(.down))
            if let previous = timelineHapticLap, previous != lap { HomeHaptics.tick() }
            timelineHapticLap = lap
        }
        setTimelineZoom(length)
        if released {
            let velocity = Double((drag.predictedEndTranslation.width - drag.translation.width) / travel)
            settleHorizontalPan(raw: raw, length: length, velocity: velocity, projectionLength: speed,
                                timelineElasticLength: ribbonLength)
            timelineCoasting = pan != nil
        } else {
            timelineCoasting = false
            panStart = raw
            pan = nil
        }
    }

    private func seek(to value: Double, preserving window: ClosedRange<Double>) {
        HomeHaptics.selection()
        let length = timelineGraphLength(preserving: window)
        setTimelineZoom(length)
        panStart = min(history.end - length, max(0, value - length / 2))
        pan = nil
        timelineCoasting = false
    }

    private func timelineGraphLength(preserving window: ClosedRange<Double>) -> Double {
        let length = window.upperBound - window.lowerBound
        return length >= history.end - 1e-8 ? introWindowLength : length
    }

    private func setTimelineZoom(_ length: Double) {
        zoomFactor = history.end / length
        zoomed = zoomFactor > 1
        if intro != nil {
            hasPlayed = true
            intro = nil
            skip = nil
        }
    }

    private func timelineAccessibilityValue(at value: Double) -> String {
        if history.isQualifying { return "\(Int(value)) min" }
        return "Tour \(min(Int(history.nominalEnd), Int(value) + 1))"
    }

    private func detailLevel(for window: ClosedRange<Double>) -> DetailLevel {
        guard details != nil else { return .lap }
        let span = window.upperBound - window.lowerBound
        if span <= 0.70 { return .miniSector }
        if span <= 2.75 { return .sector }
        return .lap
    }

    private func changeRankResolution(to level: DetailLevel) {
        guard rankResolution != level else { return }
        let now = Date.now
        let current = rankWeights(at: now)
        rankResolution = level
        rankMorph = reduceMotion ? nil : RankMorph(start: now, from: current)
    }

    private func rankWeights(at now: Date) -> [DetailLevel: Double] {
        guard let morph = rankMorph else { return [rankResolution: 1] }
        let t = unit(now.timeIntervalSince(morph.start) / rankMorphDuration)
        let progress = t * t * (3 - 2 * t)
        var result = morph.from.mapValues { $0 * (1 - progress) }
        result[rankResolution, default: 0] += progress
        return result
    }

    private func finishRankMorph() async {
        guard let morph = rankMorph else { return }
        let duration = max(0, morph.start.addingTimeInterval(rankMorphDuration).timeIntervalSinceNow)
        do { try await Task.sleep(for: .seconds(duration)) }
        catch { return }
        guard !Task.isCancelled, rankMorph?.start == morph.start else { return }
        rankMorph = nil
    }

    private func verticalBounds(excluding hidden: Set<Int>) -> ClosedRange<Double> {
        let visible = history.traces.filter { !hidden.contains($0.id) }
        let traces = visible.isEmpty ? history.traces : visible
        var low = Double.infinity
        var high = -Double.infinity
        for trace in traces {
            let points = mode == .position ? trace.points : trace.timePoints
            for point in points {
                guard let value = mode.value(of: point) else { continue }
                low = min(low, value)
                high = max(high, value)
            }
        }
        guard low.isFinite, high.isFinite else {
            return !ready && mode == .position ? 1...Double(history.lastRank) : 0...1
        }
        if low == high {
            let padding = mode == .position ? 0.5 : 0.25
            return max(mode == .position ? 1 : 0, low - padding)...(high + padding)
        }
        return low...high
    }

    private func visibleVerticalBounds(_ target: ClosedRange<Double>, at now: Date) -> ClosedRange<Double> {
        guard let fade = verticalFade, fade.mode == mode else { return target }
        let t = unit(now.timeIntervalSince(fade.start) / 0.26)
        let ease = t * t * (3 - 2 * t)
        let lower = fade.from.lowerBound + (target.lowerBound - fade.from.lowerBound) * ease
        let upper = fade.from.upperBound + (target.upperBound - fade.from.upperBound) * ease
        return lower...upper
    }

    private func timeViewport(in bounds: ClosedRange<Double>) -> ClosedRange<Double> {
        guard mode == .time else { return bounds }
        let viewport = zoomedVerticalWindow(drag: gesture.verticalDrag, anchor: gesture.verticalAnchor)
        let span = bounds.upperBound - bounds.lowerBound
        let lower = bounds.lowerBound + span * viewport.lowerBound
        let upper = bounds.lowerBound + span * viewport.upperBound
        return lower...upper
    }

    private func zoomedVerticalWindow(drag: Double, anchor: Double) -> ClosedRange<Double> {
        let width = verticalWindow.upperBound - verticalWindow.lowerBound
        let newWidth = min(1, max(1.0 / 12, width * exp(-2.5 * drag)))
        let fixed = verticalWindow.lowerBound + width * anchor
        let start = min(1 - newWidth, max(0, fixed - newWidth * anchor))
        return start...(start + newWidth)
    }

    private var revealStart: Date? {
        guard let intro, let readyAt else { return nil }
        return max(readyAt, intro.addingTimeInterval(dataDelay))
    }

    private func startIntro() {
        guard !hasPlayed else { return }
        hasPlayed = true
        guard !reduceMotion else { return }
        intro = .now
        startRevealIfReady()
    }

    private func startRevealIfReady() {
        guard ready, intro != nil, readyAt == nil else { return }
        readyAt = .now
        zoomed = history.end > introWindowLength
    }

    private func finishGrid() async {
        guard let intro else { return }
        let wait = max(0, intro.addingTimeInterval(gridDuration).timeIntervalSinceNow)
        do { try await Task.sleep(for: .seconds(wait)) }
        catch { return }
        if !Task.isCancelled { gridSettled = true }
    }

    private func animationFrame(now: Date, width: CGFloat) -> Frame {
        guard let intro else {
            let progress: Double = hasPlayed || reduceMotion ? 1 : 0
            let frontier = ready && progress > 0 ? history.end : -1
            return Frame(now: now, window: manualWindow(now: now, width: width),
                         frontier: frontier, grid: progress, labels: progress)
        }
        let grid = unit(now.timeIntervalSince(intro) / gridDuration)
        let length = introWindowLength
        guard let revealStart, let readyAt else {
            return Frame(now: now, window: 0...length, frontier: -1, grid: grid, labels: 0)
        }
        let labels = unit(now.timeIntervalSince(readyAt) / gridDuration)
        if let skip {
            let progress = unit(now.timeIntervalSince(skip.date) / zoomOutDuration)
            let ease = 1 - pow(1 - progress, 3)
            let first = skip.window.lowerBound * (1 - ease)
            let last = skip.window.upperBound + (history.end - skip.window.upperBound) * ease
            let frontier = skip.frontier + (history.playbackEnd - skip.frontier) * ease
            return Frame(now: now, window: first...last, frontier: frontier,
                         grid: skip.grid + (1 - skip.grid) * ease, labels: max(labels, ease))
        }
        let elapsed = now.timeIntervalSince(revealStart)
        let progress = unit(elapsed / revealDuration)
        let frontier = elapsed < 0 ? -1 : history.playbackEnd * progress
        let start = min(history.end - length, max(0, frontier - length * 0.8))
        let settle = unit((elapsed - revealDuration) / zoomOutDuration)
        let ease = settle * settle * (3 - 2 * settle)
        let first = start * (1 - ease)
        let last = start + length + (history.end - start - length) * ease
        return Frame(now: now, window: first...last, frontier: frontier, grid: grid, labels: labels)
    }

    private func accelerate(_ frame: Frame) {
        guard revealStart != nil, skip == nil else { return }
        HomeHaptics.selection()
        skip = Skip(date: .now, window: frame.window, frontier: frame.frontier, grid: frame.grid)
    }

    private func finishIntro() async {
        guard let revealStart else { return }
        let end = skip?.date.addingTimeInterval(zoomOutDuration)
            ?? revealStart.addingTimeInterval(revealDuration + zoomOutDuration)
        do { try await Task.sleep(for: .seconds(max(0, end.timeIntervalSinceNow))) }
        catch { return }
        guard !Task.isCancelled else { return }
        self.intro = nil
        skip = nil
        zoomed = false
    }

    private func displayedRankPaths(weights: [DetailLevel: Double]) -> [Int: RankPath] {
        guard mode == .position else { return [:] }
        return Dictionary(lastWins: history.traces.compactMap { trace in
            displayedRankPath(for: trace.id, weights: weights).map { (trace.id, $0) }
        })
    }

    private func driverEdgeButtons(right: Bool, plot: Plot, frame: Frame, styles: [Int: HomeLapTimesChart.TeamStyle],
                                   rankPaths: [Int: RankPath]) -> some View {
        let labels = driverEdgeLabels(right: right, plot: plot, frame: frame, rankPaths: rankPaths)
        let width = right ? rightGutter - 3 : leftGutter - 10
        let x = right ? plot.rect.maxX + rightGutter / 2 : width / 2
        let rowHeight = plot.rect.height / CGFloat(max(1, history.traces.count - 1))
        return ForEach(labels) { driver in
            driverButton(driver, x: x, width: width, rowHeight: rowHeight, frame: frame,
                         style: styles[driver.id], right: right)
        }
    }

    private func driverEdgeLabels(right: Bool, plot: Plot, frame: Frame,
                                  rankPaths: [Int: RankPath]) -> [DriverEdgeLabel] {
        let edge = right ? plot.window.upperBound : plot.window.lowerBound
        let x = min(history.end, max(0, edge))
        var labels = history.traces.enumerated().compactMap { index, trace -> DriverEdgeLabel? in
            let path = rankPaths[trace.id]
            let points = mode == .position ? trace.points : trace.timePoints
            guard let last = points.last, x >= (path?.start ?? points.first?.x ?? 0) else { return nil }
            let end = path?.end ?? last.x
            if intro != nil {
                let visibleEnd = history.isQualifying ? frame.frontier : raceTraceEnd(trace.racePlayback, at: frame.frontier)
                guard x <= visibleEnd || (!right && x == 0) else { return nil }
            }
            if x > end {
                // Keep the classified finish order at the right edge after
                // the cars cross the line at slightly different times.
                let finished = history.isQualifying
                    ? x >= history.end - 1e-8
                    : (trace.points.last?.x ?? 0) >= history.nominalEnd - 1e-8
                guard right, intro == nil, finished else { return nil }
            }
            let sample = min(x, end)
            let value = rankValue(at: sample, vertices: path?.vertices ?? []) ?? detailValue(at: sample, points: points)
            guard let value else { return nil }
            if right && !plot.vertical.contains(value) { return nil }
            let y = min(plot.rect.maxY, max(plot.rect.minY, plot.y(value)))
            return DriverEdgeLabel(id: trace.id, code: trace.code, index: index, y: y)
        }.sorted { ($0.y, $0.index) < ($1.y, $1.index) }

        // Separate names briefly when two traces meet at an edge, without
        // changing which name is above the other after the crossing.
        let spacing = min(10, plot.rect.height / CGFloat(max(1, labels.count - 1)))
        for index in labels.indices.dropFirst() {
            labels[index].y = max(labels[index].y, labels[index - 1].y + spacing)
        }
        if let last = labels.indices.last, labels[last].y > plot.rect.maxY {
            labels[last].y = plot.rect.maxY
            for index in labels.indices.dropLast().reversed() {
                labels[index].y = min(labels[index].y, labels[index + 1].y - spacing)
            }
        }
        return labels
    }

    private func driverButtons(plot: Plot, frame: Frame, styles: [Int: HomeLapTimesChart.TeamStyle],
                               labelPitch: CGFloat) -> some View {
        let ranks = history.traces.compactMap { $0.points.first?.rank }.map(Double.init)
        return ForEach(Array(history.traces.enumerated()), id: \.element.id) { index, trace in
            if let rank = trace.points.first?.rank {
                let rowHeight = plot.rect.height / CGFloat(max(1, ranks.count - 1))
                let y = driverLabelY(index: index, value: Double(rank), plot: plot, ranks: ranks,
                                     rowHeight: rowHeight, labelPitch: labelPitch)
                let driver = DriverEdgeLabel(id: trace.id, code: trace.code, index: index, y: y)
                let width = leftGutter - 10
                driverButton(driver, x: width / 2, width: width, rowHeight: rowHeight,
                             frame: frame, style: styles[trace.id], right: false)
            }
        }
    }

    private func driverButton(_ driver: DriverEdgeLabel, x: CGFloat, width: CGFloat, rowHeight: CGFloat,
                              frame: Frame, style: HomeLapTimesChart.TeamStyle?, right: Bool) -> some View {
        let delay = Double(driver.index) * 0.014
        let progress = unit((frame.labels - delay - 0.10) / 0.50)
        let damping = exp(-5.8 * progress)
        let oscillation = cos(9 * progress)
        let scale = CGFloat(progress == 1 ? 1 : max(0.08, 1 - damping * oscillation))
        return Button { toggle(driver.id) } label: {
            Text(driver.code)
                .font(.system(size: min(11, rowHeight * 0.8), weight: .semibold, design: .monospaced))
                .foregroundStyle(style?.colour ?? .gray)
                .frame(width: width, height: min(rowHeight, 12))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .scaleEffect(scale, anchor: right ? .trailing : .leading)
        .opacity(progress * opacity(driver.id, at: frame.now))
        .position(x: x, y: driver.y)
        .allowsHitTesting(progress > 0.5)
        .accessibilityLabel(right ? "\(driver.code), à droite" : driver.code)
        .accessibilityValue(muted.contains(driver.id) ? "Atténué" : "Visible")
    }

    private func driverLabelY(index: Int, value: Double, plot: Plot, ranks: [Double],
                              rowHeight: CGFloat, labelPitch: CGFloat) -> CGFloat {
        if mode == .time { return plot.rect.minY + CGFloat(index) * rowHeight }
        if value < plot.vertical.lowerBound {
            let rows = ranks.filter { $0 >= value }.reduce(0.0) { $0 + unit(plot.vertical.lowerBound - $1) }
            return plot.rect.minY - CGFloat(rows) * labelPitch
        }
        if value > plot.vertical.upperBound {
            let rows = ranks.filter { $0 <= value }.reduce(0.0) { $0 + unit($1 - plot.vertical.upperBound) }
            return plot.rect.maxY + CGFloat(rows) * labelPitch
        }
        return plot.y(value)
    }

    private func toggle(_ id: Int) {
        HomeHaptics.selection()
        let now = Date.now
        if !reduceMotion {
            fades[id] = Fade(from: opacity(id, at: now), start: now)
            let bounds = visibleVerticalBounds(verticalBounds(excluding: muted), at: now)
            verticalFade = VerticalFade(start: now, mode: mode, from: bounds)
        }
        if muted.contains(id) { muted.remove(id) }
        else { muted.insert(id) }
    }

    private func opacity(_ id: Int, at now: Date) -> Double {
        let target = muted.contains(id) ? 0.25 : 1
        guard let fade = fades[id], !reduceMotion else { return target }
        let t = unit(now.timeIntervalSince(fade.start) / 0.26)
        return fade.from + (target - fade.from) * t * t * (3 - 2 * t)
    }

    private func finishFades() async {
        guard let latest = fades.values.map(\.start).max() else { return }
        do { try await Task.sleep(for: .seconds(max(0, latest.addingTimeInterval(0.26).timeIntervalSinceNow))) }
        catch { return }
        if !Task.isCancelled {
            fades = [:]
            verticalFade = nil
        }
    }

    private func manualWindow(now: Date, width: CGFloat) -> ClosedRange<Double> {
        let length = history.end / boundedZoom(gesture.magnification)
        let raw = rawStart(gesture, width: width, origin: pan?.position(at: now) ?? panStart)
        let edge = min(history.end - length, max(0, raw))
        let first = edge + (reduceMotion ? 0 : PanMotion.resisted(raw - edge, length: length))
        return first...(first + length)
    }

    private func boundedZoom(_ magnification: CGFloat) -> Double {
        let limit = max(1, history.end / 0.16)
        return min(limit, max(1, zoomFactor * Double(magnification)))
    }

    private func rawStart(_ value: ViewportGesture, width: CGFloat, origin: Double) -> Double {
        let before = history.end / zoomFactor
        let after = history.end / boundedZoom(value.magnification)
        return origin + (before - after) * Double(value.anchor) - Double(value.translation / width) * after
    }

    private func zoomGesture(size: CGSize, rect: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 8).simultaneously(with: MagnifyGesture())
            .updating($gesture) { value, state, _ in
                let drag = value.second == nil ? chartDrag(value.first, in: rect) : nil
                state.translation = drag?.translation.width ?? 0
                state.magnification = value.second?.magnification ?? 1
                let anchor = (value.second?.startAnchor.x ?? 0.5) * size.width
                state.anchor = CGFloat(unit(Double((anchor - rect.minX) / rect.width)))
                if value.second == nil, let vertical = verticalDrag(value.first, in: rect) {
                    state.verticalDrag = vertical.distance
                    state.verticalAnchor = vertical.anchor
                } else {
                    state.verticalDrag = 0
                }
            }
            .onChanged { value in
                guard chartDrag(value.first, in: rect) != nil || value.second != nil, let pan else { return }
                panStart = pan.position(at: .now)
                self.pan = nil
                timelineCoasting = false
            }
            .onEnded { value in
                if value.second == nil, let vertical = verticalDrag(value.first, in: rect) {
                    verticalWindow = zoomedVerticalWindow(drag: vertical.distance, anchor: vertical.anchor)
                    return
                }
                let drag = value.second == nil ? chartDrag(value.first, in: rect) : nil
                guard drag != nil || value.second != nil else { return }
                let anchor = (value.second?.startAnchor.x ?? 0.5) * size.width
                let relative = CGFloat(unit(Double((anchor - rect.minX) / rect.width)))
                let final = ViewportGesture(translation: drag?.translation.width ?? 0,
                                            magnification: value.second?.magnification ?? 1, anchor: relative)
                let velocity = drag.map { Double(($0.predictedEndTranslation.width - $0.translation.width) / rect.width) }
                settlePan(final, width: rect.width, velocity: velocity)
            }
    }

    private func chartDrag(_ drag: DragGesture.Value?, in rect: CGRect) -> DragGesture.Value? {
        guard zoomed, let drag, rect.contains(drag.startLocation),
              abs(drag.translation.width) >= abs(drag.translation.height) else { return nil }
        return drag
    }

    private func verticalDrag(_ drag: DragGesture.Value?, in rect: CGRect) -> (distance: Double, anchor: Double)? {
        guard mode == .time, let drag, rect.contains(drag.startLocation),
              abs(drag.translation.height) > abs(drag.translation.width) else { return nil }
        let distance = Double(drag.translation.height / rect.height)
        let anchor = unit(Double((drag.startLocation.y - rect.minY) / rect.height))
        return (distance, anchor)
    }

    private func settlePan(_ gesture: ViewportGesture, width: CGFloat, velocity: Double?) {
        timelineCoasting = false
        let raw = rawStart(gesture, width: width, origin: panStart)
        let factor = boundedZoom(gesture.magnification)
        zoomFactor = factor > 1.015 ? factor : 1
        zoomed = zoomFactor > 1
        let length = history.end / zoomFactor
        settleHorizontalPan(raw: raw, length: length, velocity: velocity, projectionLength: length)
    }

    private func settleHorizontalPan(raw: Double, length: Double, velocity: Double?, projectionLength: Double,
                                     timelineElasticLength: Double? = nil) {
        let limit = history.end - length
        let edge = min(limit, max(0, raw))
        guard let velocity, zoomed, !reduceMotion else {
            panStart = edge
            pan = nil
            return
        }
        if raw != edge {
            let duration = timelineElasticLength == nil ? 0.30 : 0.36
            pan = PanMotion(startedAt: .now, start: raw, end: edge, duration: duration,
                            elasticLength: timelineElasticLength ?? length)
        } else {
            let projected = raw - min(1.75, max(-1.75, velocity)) * projectionLength
            let target = min(limit, max(0, projected))
            let distance = abs(target - raw)
            if distance >= length * 0.004 {
                let duration = max(0.10, 0.45 * distance / abs(projected - raw))
                pan = PanMotion(startedAt: .now, start: raw, end: target, duration: duration)
            } else {
                pan = nil
            }
        }
        panStart = raw
    }

    private func finishPan() async {
        guard let motion = pan else { return }
        let remaining = motion.startedAt.addingTimeInterval(motion.duration).timeIntervalSinceNow
        do { try await Task.sleep(for: .seconds(max(0, remaining))) }
        catch { return }
        guard !Task.isCancelled, pan?.startedAt == motion.startedAt else { return }
        panStart = motion.end
        pan = nil
        timelineCoasting = false
    }

    private func drawChart(in context: GraphicsContext, plot: Plot, frame: Frame,
                           styles: [Int: HomeLapTimesChart.TeamStyle], trails: [LappingTrail],
                           rankPaths: [Int: RankPath]) {
        drawFlags(in: context, plot: plot, frontier: frame.frontier)
        drawGrid(in: context, plot: plot, frame: frame)
        drawFlagTimeline(in: context, plot: plot, frontier: frame.frontier)
        let bounds = CGRect(x: plot.rect.minX, y: plot.rect.minY, width: plot.rect.width,
                            height: plot.rect.height + 14)
        var guides = context
        guides.clip(to: Path(bounds))
        for trail in trails {
            guard let center = trail.badge else { continue }
            let size = lappingBadgeSize(trail.id)
            let rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                              width: size.width, height: size.height)
            let clearance: CGFloat = 1
            var mask = Path(bounds.insetBy(dx: -size.width, dy: -size.height))
            mask.addPath(Path(roundedRect: rect.insetBy(dx: -clearance, dy: -clearance),
                              cornerRadius: size.height / 2 + clearance))
            guides.clip(to: mask, style: FillStyle(eoFill: true))
        }
        for trail in trails {
            guides.stroke(trail.path, with: .color(.black.opacity(0.60)),
                          style: StrokeStyle(lineWidth: 3, lineCap: .round))
            guides.stroke(trail.path, with: .color(lappingColour(trail.id)),
                          style: StrokeStyle(lineWidth: 1.25, lineCap: .round, dash: [4, 3]))
        }
        var clipped = context
        clipped.clip(to: Path(plot.rect.insetBy(dx: -8, dy: -8)))
        for isMuted in [true, false] {
            for trace in history.traces where muted.contains(trace.id) == isMuted {
                var layer = clipped
                layer.opacity = opacity(trace.id, at: frame.now)
                drawTrace(trace, in: layer, plot: plot, frontier: frame.frontier,
                          showHead: intro != nil, style: styles[trace.id], rankPath: rankPaths[trace.id])
            }
        }
    }

    private func lappingTrails(plot: Plot, frontier: Double) -> [LappingTrail] {
        history.lappingGuides.compactMap { guide in
            guard let first = guide.crossings.first, !guide.boundary.isEmpty else { return nil }
            let end = min(history.playbackEnd, frontier)
            let value = lappingValue(guide.boundary, at: first.x)
            let entry = CGPoint(x: plot.x(first.x), y: plot.y(value))
            var path = Path()
            var tip: CGPoint
            if mode == .position {
                // Project backward from the first pass at exactly one place
                // per lap, down to the bottom of the full starting field.
                let leadIn = min(first.x, max(0, Double(history.lastRank) + 0.5 - value))
                let startTime = first.time - leadIn
                guard end >= startTime else { return nil }
                let remaining = max(0, first.time - end)
                path.move(to: CGPoint(x: plot.x(first.x - leadIn), y: plot.y(value + leadIn)))
                tip = CGPoint(x: plot.x(first.x - remaining), y: plot.y(value + remaining))
                path.addLine(to: tip)
            } else {
                guard end >= first.approachTime else { return nil }
                let entryStart = min(first.approachX, max(0, first.x - 1.2))
                let origin = CGPoint(x: plot.x(entryStart), y: plot.rect.maxY + 13)
                let duration = first.time - first.approachTime
                let progress = duration > 0 ? unit((end - first.approachTime) / duration) : 1
                let portion = CGFloat(0.20 + 0.80 * progress)
                let control = CGPoint(x: origin.x, y: origin.y + (entry.y - origin.y) * portion)
                tip = CGPoint(x: origin.x + (entry.x - origin.x) * portion * portion,
                              y: control.y + (entry.y - control.y) * portion)
                path.move(to: origin)
                path.addQuadCurve(to: tip, control: control)
            }
            if end >= first.time {
                let headX = lappingX(guide, at: end)
                for sample in guide.boundary where sample.x > first.x && sample.x < headX {
                    path.addLine(to: CGPoint(x: plot.x(sample.x), y: plot.y(lappingValue(sample))))
                }
                let value = lappingValue(guide.boundary, at: headX)
                tip = CGPoint(x: plot.x(headX), y: plot.y(value))
                path.addLine(to: tip)
            }
            let atLegend = intro == nil && mode == .position
            let x = atLegend ? plot.rect.maxX + 4 : min(plot.rect.maxX, max(plot.rect.minX, tip.x))
            let visibleY = tip.y >= plot.rect.minY && tip.y <= plot.rect.maxY + 13
            let badge = visibleY ? CGPoint(x: x, y: tip.y) : nil
            return LappingTrail(id: guide.laps, path: path, badge: badge)
        }
    }

    private func lappingX(_ guide: History.LappingGuide, at time: Double) -> Double {
        let crossings = guide.crossings
        let index = crossings.firstIndex { $0.time >= time } ?? crossings.count
        if index == 0 { return crossings[0].x }
        let a = crossings[index - 1]
        let b = index < crossings.count ? crossings[index].x : history.end
        let end = index < crossings.count ? crossings[index].time : history.playbackEnd
        let progress = end > a.time ? unit((time - a.time) / (end - a.time)) : 1
        return a.x + (b - a.x) * progress
    }

    private func lappingValue(_ sample: History.LappingGuide.Boundary) -> Double {
        mode == .position ? sample.rank : sample.gap
    }

    private func lappingValue(_ samples: [History.LappingGuide.Boundary], at x: Double) -> Double {
        guard let index = samples.firstIndex(where: { $0.x >= x }) else {
            return samples.last.map { lappingValue($0) } ?? 0
        }
        let b = samples[index]
        guard index > 0 else { return lappingValue(b) }
        let a = samples[index - 1]
        let progress = unit((x - a.x) / (b.x - a.x))
        return lappingValue(a) + (lappingValue(b) - lappingValue(a)) * progress
    }

    private func lappingColour(_ laps: Int) -> Color {
        Color(white: 0.43 + 0.47 * pow(0.62, Double(laps - 1)))
    }

    private func lappingBadgeTitle(_ laps: Int) -> String {
        laps == 1 ? "1 lap" : "\(laps) laps"
    }

    private func lappingBadgeSize(_ laps: Int) -> CGSize {
        CGSize(width: CGFloat(lappingBadgeTitle(laps).count) * 4 + 7, height: 11)
    }

    private func lapBadge(_ laps: Int) -> some View {
        let size = lappingBadgeSize(laps)
        return Text(verbatim: lappingBadgeTitle(laps))
            .font(.system(size: 6.5, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white)
            .lineLimit(1)
            .frame(width: size.width, height: size.height)
            .modifier(HomeGlass(radius: size.height / 2, clear: true))
            .overlay { Capsule().strokeBorder(lappingColour(laps), lineWidth: 0.7) }
    }

    private func occupiedRanks(at frontier: Double) -> Set<Int> {
        Set(history.traces.compactMap { trace in
            guard let finish = trace.points.last else { return nil }
            let finished = finish.x >= history.nominalEnd - 1e-8
            let onTrack = intro != nil && (trace.racePlayback.last?.time ?? 0) >= frontier
            guard finished || onTrack else { return nil }
            let position = intro == nil ? finish.x : raceTraceEnd(trace.racePlayback, at: frontier)
            return trace.points.last { $0.x <= position }?.rank ?? trace.points.first?.rank
        })
    }

    private func drawGrid(in context: GraphicsContext, plot: Plot, frame: Frame) {
        let rect = plot.rect
        let progress = frame.grid
        let ranks = ready && mode == .position && !history.isQualifying ? occupiedRanks(at: frame.frontier) : nil
        for tick in verticalTicks(plot.vertical, occupied: ranks) {
            let y = plot.y(tick.value)
            let fraction = Double((y - rect.minY) / rect.height)
            let local = unit(progress * 1.55 - fraction * 0.55)
            guard local > 0 else { continue }
            stroke(from: CGPoint(x: rect.minX, y: y), to: CGPoint(x: rect.minX + rect.width * CGFloat(local), y: y),
                   in: context, colour: .white.opacity(0.13 * local))
            if ready && mode == .time {
                label(tick.label, in: context, at: CGPoint(x: rect.maxX + rightGutter - 2, y: y),
                      anchor: .trailing, opacity: local * frame.labels)
            }
        }
        let width = plot.window.upperBound - plot.window.lowerBound
        let keepsBoundaryLaps = !history.isQualifying && width <= 2.75
        let interval = width <= 12 ? 1 : width <= 30 ? 5 : 10
        let first = max(0, Int(ceil(plot.window.lowerBound / Double(interval))) * interval)
        let last = Int(min(history.end, plot.window.upperBound))
        if first <= last {
            for tick in stride(from: first, through: last, by: interval) {
                let x = plot.x(Double(tick))
                let fraction = Double((x - rect.minX) / rect.width)
                let local = unit(progress * 1.55 - fraction * 0.55)
                guard local > 0 else { continue }
                stroke(from: CGPoint(x: x, y: rect.maxY),
                       to: CGPoint(x: x, y: rect.maxY - rect.height * CGFloat(local)),
                       in: context, colour: .white.opacity(0.11 * local))
                let interior = x - rect.minX > 24 && rect.maxX - x > 24
                if !keepsBoundaryLaps || interior {
                    label(history.isQualifying ? "\(tick)′" : String(tick), in: context,
                          at: CGPoint(x: x, y: rect.maxY + 11), opacity: local)
                }
            }
        }
        if keepsBoundaryLaps {
            drawBoundingLaps(in: context, plot: plot, opacity: progress)
        }
        drawSplitTicks(in: context, plot: plot, progress: progress)
        for phase in history.phases {
            let start = max(phase.start, plot.window.lowerBound)
            let end = min(phase.end, plot.window.upperBound)
            guard end > start else { continue }
            let y = rect.maxY + 25 + plot.detailInset
            stroke(from: CGPoint(x: plot.x(start), y: y), to: CGPoint(x: plot.x(end), y: y),
                   in: context, colour: .white.opacity(0.24 * progress))
            label(phase.title, in: context, at: CGPoint(x: plot.x((start + end) / 2), y: y - 4), opacity: progress)
            for edge in [phase.start, phase.end] where plot.window.contains(edge) {
                let x = plot.x(edge)
                stroke(from: CGPoint(x: x, y: rect.maxY),
                       to: CGPoint(x: x, y: rect.maxY - rect.height * CGFloat(progress)),
                       in: context, colour: .white.opacity(0.32 * progress), dash: [3, 3])
            }
        }
    }

    private func drawBoundingLaps(in context: GraphicsContext, plot: Plot, opacity: Double) {
        let maximum = max(1, Int(history.nominalEnd))
        let first = min(maximum - 1, max(0, Int(floor(plot.window.lowerBound))))
        let last = max(first + 1, min(maximum, Int(ceil(plot.window.upperBound))))
        let edgeWidth: CGFloat = 24
        let y = plot.rect.maxY + 11
        let left = plot.rect.minX
        let right = plot.rect.maxX

        var leftLayer = context
        leftLayer.clip(to: Path(CGRect(x: left, y: y - 7, width: edgeWidth + 14, height: 14)))
        let leftDistance = max(0, plot.x(Double(first + 1)) - left)
        if leftDistance < edgeWidth && first + 1 < maximum {
            label(String(first), in: leftLayer, at: CGPoint(x: left + leftDistance - edgeWidth, y: y),
                  anchor: .leading, opacity: opacity)
            label(String(first + 1), in: leftLayer, at: CGPoint(x: left + leftDistance, y: y),
                  anchor: .leading, opacity: opacity)
        } else {
            label(String(first), in: leftLayer, at: CGPoint(x: left, y: y), anchor: .leading, opacity: opacity)
        }

        var rightLayer = context
        rightLayer.clip(to: Path(CGRect(x: right - edgeWidth - 14, y: y - 7, width: edgeWidth + 14, height: 14)))
        let rightDistance = max(0, right - plot.x(Double(last - 1)))
        if rightDistance < edgeWidth && last - 1 > 0 {
            label(String(last), in: rightLayer, at: CGPoint(x: right + edgeWidth - rightDistance, y: y),
                  anchor: .trailing, opacity: opacity)
            label(String(last - 1), in: rightLayer, at: CGPoint(x: right - rightDistance, y: y),
                  anchor: .trailing, opacity: opacity)
        } else {
            label(String(last), in: rightLayer, at: CGPoint(x: right, y: y), anchor: .trailing, opacity: opacity)
        }
    }

    private func visibleSplits(_ splits: [Archive.PositionDetails.Split], in window: ClosedRange<Double>)
    -> ArraySlice<Archive.PositionDetails.Split> {
        var low = 0
        var high = splits.count
        while low < high {
            let middle = (low + high) / 2
            if splits[middle].x < window.lowerBound { low = middle + 1 }
            else { high = middle }
        }
        let start = low
        while low < splits.count && splits[low].x <= window.upperBound { low += 1 }
        return splits[start..<low]
    }

    private func drawSplitTicks(in context: GraphicsContext, plot: Plot, progress: Double) {
        guard plot.detail != .lap, let details else { return }
        let ticks = visibleSplits(details.reference, in: plot.window)
            .filter { $0.segment == nil || plot.detail == .miniSector }
        let span = plot.window.upperBound - plot.window.lowerBound
        let scale = Double(plot.rect.width) / span
        let labels = scale >= details.miniLabels.all.minimumScale ? details.miniLabels.all : details.miniLabels.even
        for tick in ticks {
            let x = plot.x(tick.x)
            let minor = tick.segment != nil
            let bottom = plot.rect.maxY
            let tickHeight: CGFloat = minor ? 2.5 : 5
            let colour = Color.white.opacity((minor ? 0.14 : 0.27) * progress)
            stroke(from: CGPoint(x: x, y: bottom + tickHeight),
                   to: CGPoint(x: x, y: plot.rect.minY), in: context, colour: colour)
            if !minor {
                label("S\(tick.sector)", in: context, at: CGPoint(x: x, y: bottom + 22),
                      colour: .white.opacity(0.7), size: 8, opacity: progress)
            }
        }
        if plot.detail == .miniSector && scale >= labels.minimumScale {
            for tick in labels.ticks where plot.window.contains(tick.x) {
                label(tick.title, in: context, at: CGPoint(x: plot.x(tick.x), y: plot.rect.maxY + 31),
                      size: 7, opacity: progress)
            }
        }
    }

    private func verticalTicks(_ bounds: ClosedRange<Double>, occupied: Set<Int>?) -> [(value: Double, label: String)] {
        if mode == .position {
            let first = Int(ceil(bounds.lowerBound))
            let last = Int(floor(bounds.upperBound))
            guard first <= last else { return [] }
            if let occupied {
                return occupied.sorted().filter { (first...last).contains($0) }.map { (Double($0), "P\($0)") }
            }
            let step = last - first > 11 ? 2 : 1
            var values = Array(stride(from: first, through: last, by: step))
            if values.last != last { values.append(last) }
            return values.map { (Double($0), "P\($0)") }
        }
        let span = bounds.upperBound - bounds.lowerBound
        let ideal = span / 6
        let magnitude = pow(10, floor(log10(ideal)))
        let step = ([1.0, 2, 5, 10].first { $0 * magnitude >= ideal } ?? 10) * magnitude
        let first = Int(ceil(bounds.lowerBound / step))
        let last = Int(floor(bounds.upperBound / step))
        guard first <= last else { return [] }
        let decimals = min(3, max(0, Int(ceil(-log10(step)))))
        return (first...last).map { index in
            let seconds = Double(index) * step
            return (seconds, String(format: "%.*f s", decimals, seconds))
        }
    }

    private func drawTrace(_ trace: History.Trace, in context: GraphicsContext, plot: Plot,
                           frontier: Double, showHead: Bool, style: HomeLapTimesChart.TeamStyle?, rankPath: RankPath?) {
        let colour = style?.colour ?? .gray
        let points = mode == .position ? trace.points : trace.timePoints
        let visibleEnd = showHead && !history.isQualifying
            ? raceTraceEnd(trace.racePlayback, at: frontier) : frontier
        let vertices = rankPath?.vertices ?? []
        let runs: [[RankVertex]]
        if rankPath != nil {
            runs = [vertices]
        } else {
            runs = traceRuns(points)
        }
        let dashed = style?.dashed == true
        let dash: [CGFloat] = dashed ? [3, 3] : []
        if visibleEnd > plot.window.lowerBound {
            var lines = context
            let left = plot.rect.minX
            let right = min(plot.rect.maxX, plot.x(visibleEnd))
            let reveal = CGRect(x: left, y: plot.rect.minY - 0.75, width: right - left, height: plot.rect.height + 1.5)
            lines.clip(to: Path(reveal))
            for run in runs {
                let stroke = visibleTrace(run, plot: plot)
                let phase = stroke.distance.truncatingRemainder(dividingBy: 6)
                lines.stroke(stroke.path, with: .color(colour.opacity(0.84)),
                             style: StrokeStyle(lineWidth: 1.4, dash: dash, dashPhase: phase))
            }
        }
        for point in points where plot.window.contains(point.x) && point.x <= visibleEnd {
            guard let value = mode.value(of: point), plot.vertical.contains(value) else { continue }
            let centre = CGPoint(x: plot.x(point.x), y: plot.y(value))
            let dark = dashed && (point.lap ?? 0).isMultiple(of: 2) == false
            drawMarker(point, at: centre, colour: colour, dark: dark,
                       isHead: showHead && !history.isQualifying && point.x == visibleEnd, in: context)
        }
        drawSplitMarkers(for: trace, points: points, in: context, plot: plot, colour: colour,
                         frontier: min(visibleEnd, rankPath?.end ?? history.end))
        if showHead, plot.window.contains(visibleEnd), visibleEnd <= (rankPath?.end ?? history.end),
           !points.contains(where: { $0.x == visibleEnd }),
           let rank = rankValue(at: visibleEnd, vertices: vertices) ?? detailValue(at: visibleEnd, points: points),
           plot.vertical.contains(rank) {
            let x = plot.x(visibleEnd)
            let y = plot.y(rank)
            let tip = CGRect(x: x - 2.4, y: y - 2.4, width: 4.8, height: 4.8)
            context.fill(Path(ellipseIn: tip), with: .color(colour))
        }
    }

    private func displayedRankPath(for driver: Int, weights: [DetailLevel: Double])
    -> Archive.PositionDetails.RankPath? {
        let levels: [DetailLevel] = [.lap, .sector, .miniSector]
        let sources = levels.compactMap { level -> (Archive.PositionDetails.RankPath, Double, DetailLevel)? in
            guard let weight = weights[level], weight > 0 else { return nil }
            let path = level == .lap ? history.overviewRanks[driver] : details?.rankPaths[level]?[driver]
            guard let path else { return nil }
            return (path, weight, level)
        }
        guard let first = sources.first else { return nil }
        if sources.count == 1 { return first.0 }
        let weightSum = sources.reduce(0.0) { $0 + $1.1 }
        var start = 0.0
        var end = 0.0
        let initial = first.0.initial
        var width = 0.0
        var events: [Double: (start: Double, end: Double, delta: Double, measured: Double, weight: Double)] = [:]
        for (path, weight, level) in sources {
            let fraction = weight / weightSum
            start += path.start * fraction
            end += path.end * fraction
            width += level.minimumWidthPerRank * fraction
            for change in path.changes {
                var event = events[change.event] ?? (0, 0, change.delta, 0, 0)
                event.start += change.start * fraction
                event.end += change.end * fraction
                event.measured += change.measured * fraction
                if level == rankResolution { event.delta = change.delta }
                event.weight += fraction
                events[change.event] = event
            }
        }
        // Match the same timed rank update across resolutions. Both pivots
        // move horizontally, carrying the intersection of reciprocal changes.
        let changes = events.keys.sorted().compactMap { key -> Archive.PositionDetails.RankChange? in
            guard key <= end, let event = events[key] else { return nil }
            return .init(event: key, start: event.start / event.weight, end: event.end / event.weight,
                         delta: event.delta, measured: unit(event.measured / event.weight))
        }
        let anchors = first.0.anchors
        let vertices = Archive.positionRankVertices(changes, initial: initial, start: start,
                                                     end: end, widthPerRank: width, anchors: anchors)
        return .init(initial: initial, start: start, end: end, changes: changes, anchors: anchors, vertices: vertices)
    }

    private func traceRuns(_ points: [History.Point]) -> [[RankVertex]] {
        var runs: [[RankVertex]] = []
        var run: [RankVertex] = []
        let stepped = mode == .position || history.isQualifying
        for point in points {
            if stepped, let last = run.last {
                run.append(.init(x: point.x, rank: last.rank))
            }
            if let value = mode.value(of: point) {
                run.append(.init(x: point.x, rank: value))
            } else if !run.isEmpty {
                runs.append(run)
                run = []
            }
        }
        if !run.isEmpty { runs.append(run) }
        return runs
    }

    private func visibleTrace(_ vertices: [RankVertex], plot: Plot) -> (path: Path, distance: CGFloat) {
        var path = Path()
        var distance: CGFloat = 0
        var entered = false
        for (a, b) in zip(vertices, vertices.dropFirst()) {
            if a.x > plot.window.upperBound { break }
            let start = CGPoint(x: plot.x(a.x), y: plot.y(a.rank))
            let end = CGPoint(x: plot.x(b.x), y: plot.y(b.rank))
            let dx = end.x - start.x
            let dy = end.y - start.y
            let length = CGFloat(hypot(Double(dx), Double(dy)))
            if b.x < plot.window.lowerBound {
                distance += length
                continue
            }
            let from = dx > 0 ? max(0, (plot.rect.minX - start.x) / dx) : 0
            let to = dx > 0 ? min(1, (plot.rect.maxX - start.x) / dx) : 1
            guard to >= from else { continue }
            if !entered {
                distance += length * from
                path.move(to: CGPoint(x: start.x + dx * from, y: start.y + dy * from))
                entered = true
            }
            path.addLine(to: CGPoint(x: start.x + dx * to, y: start.y + dy * to))
        }
        return (path, distance)
    }

    private func rankValue(at x: Double, vertices: [RankVertex]) -> Double? {
        guard let index = vertices.firstIndex(where: { $0.x >= x }) else { return vertices.last?.rank }
        let b = vertices[index]
        guard index > 0 else { return b.rank }
        let a = vertices[index - 1]
        return a.rank + (b.rank - a.rank) * (x - a.x) / (b.x - a.x)
    }

    private func drawSplitMarkers(for trace: History.Trace, points: [History.Point],
                                  in context: GraphicsContext, plot: Plot, colour: Color, frontier: Double) {
        guard plot.detail != .lap, let details else { return }
        let visible = visibleSplits(details.splits[trace.id] ?? [], in: plot.window)
        for split in visible where split.x <= frontier {
            let minor = split.segment != nil
            guard !minor || plot.detail == .miniSector,
                  let value = splitValue(at: split.x, trace: trace, points: points),
                  plot.vertical.contains(value) else { continue }
            let x = plot.x(split.x)
            let row = plot.y(value)
            let coincidesWithLap = mode == .time && !minor && points.contains {
                $0.lap != nil && abs(plot.x($0.x) - x) < 4
            }
            let y = coincidesWithLap ? row + (row - plot.rect.minY < 7 ? 6 : -6) : row
            let radius: CGFloat = split.fastest ? (minor ? 2 : 2.5) : (minor ? 0.9 : 1.4)
            let mark = Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
            context.fill(mark, with: .color(split.fastest ? .purple : colour.opacity(minor ? 0.66 : 0.93)))
        }
        if let retired = details.retirements[trace.id], plot.window.contains(retired.x), retired.x <= frontier,
           let value = mode.value(of: retired),
           plot.vertical.contains(value) {
            let x = plot.x(retired.x)
            let y = plot.y(value)
            let radius: CGFloat = 3
            stroke(from: CGPoint(x: x - radius, y: y - radius), to: CGPoint(x: x + radius, y: y + radius),
                   in: context, colour: colour)
            stroke(from: CGPoint(x: x - radius, y: y + radius), to: CGPoint(x: x + radius, y: y - radius),
                   in: context, colour: colour)
        }
    }

    private func splitValue(at x: Double, trace: History.Trace, points: [History.Point]) -> Double? {
        guard mode == .position else { return detailValue(at: x, points: points) }
        let timeline = trace.positionUpdates.isEmpty ? trace.points : trace.positionUpdates
        let rank = timeline.last { $0.x <= x }?.rank ?? trace.points.first?.rank
        return rank.map(Double.init)
    }

    private func detailValue(at x: Double, points: [History.Point]) -> Double? {
        guard let first = points.first, let last = points.last, x >= first.x, x <= last.x,
              let index = points.firstIndex(where: { $0.x >= x }) else { return nil }
        let b = points[index]
        if b.x == x || index == 0 { return mode.value(of: b) }
        let a = points[index - 1]
        guard let start = mode.value(of: a) else { return nil }
        if history.isQualifying && mode == .time { return start }
        guard let end = mode.value(of: b) else { return nil }
        return start + (end - start) * (x - a.x) / (b.x - a.x)
    }

    private func raceTraceEnd(_ samples: [History.PlaybackSample], at time: Double) -> Double {
        guard let index = samples.firstIndex(where: { $0.time > time }) else {
            return samples.last?.x ?? time
        }
        guard index > 0 else { return time }
        return samples[index - 1].position(toward: samples[index], at: time)
    }

    private func drawMarker(_ point: History.Point, at centre: CGPoint, colour: Color, dark: Bool,
                            isHead: Bool, in context: GraphicsContext) {
        if mode == .time && point.lap == nil && !point.penalised { return }
        let radius: CGFloat
        if let tyre = point.tyre {
            radius = 5
            drawTyre(tyre, at: centre, fastest: point.fastest, in: context)
        } else {
            let normalRadius: CGFloat = point.fastest ? 3.2 : 1.7
            radius = isHead ? max(2.4, normalRadius) : normalRadius
            let dot = Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius,
                                             width: 2 * radius, height: 2 * radius))
            context.fill(dot, with: .color(point.fastest ? .purple : colour))
            if dark && !point.fastest { context.fill(dot, with: .color(.black.opacity(0.5))) }
        }
        if point.penalised {
            let outer = radius + 1.65
            let ring = Path(ellipseIn: CGRect(x: centre.x - outer, y: centre.y - outer,
                                              width: outer * 2, height: outer * 2))
            context.stroke(ring, with: .color(.red), lineWidth: 1.15)
        }
    }

    private func drawTyre(_ tyre: String, at point: CGPoint, fastest: Bool, in context: GraphicsContext) {
        let ring: Color
        let symbol: String
        switch tyre {
        case "HARD": ring = .white; symbol = "H"
        case "MEDIUM": ring = .yellow; symbol = "M"
        case "INTERMEDIATE": ring = .green; symbol = "I"
        case "WET": ring = .blue; symbol = "W"
        default: ring = .red; symbol = "S"
        }
        let badge = Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
        context.fill(badge, with: .color(fastest ? .purple : .black))
        context.stroke(badge, with: .color(ring), lineWidth: 1.25)
        label(symbol, in: context, at: point, colour: .white, size: 6)
    }

    private func drawFlags(in context: GraphicsContext, plot: Plot, frontier: Double) {
        for flag in history.flags {
            guard let kind = FlagKind(flag.state) else { continue }
            let start = max(flag.start, plot.window.lowerBound)
            let end = min(flag.end, frontier, plot.window.upperBound)
            guard end > start else { continue }
            let x = plot.x(start)
            let rect = CGRect(x: x, y: plot.rect.minY, width: plot.x(end) - x, height: plot.rect.height)
            switch kind {
            case .safetyCar, .virtualSafetyCar:
                drawFlagStripes(kind, in: context, plot: plot, rect: rect, start: start, end: end)
            case .yellow, .red:
                context.fill(Path(rect), with: .color(kind.colour.opacity(0.15)))
            }
        }
    }

    private func drawFlagStripes(_ kind: FlagKind, in context: GraphicsContext, plot: Plot,
                                 rect: CGRect, start: Double, end: Double) {
        let width = 0.20
        let slant = 0.85
        let first = Int(floor((start - slant) / width))
        let last = Int(ceil(end / width))
        var layer = context
        layer.clip(to: Path(rect))
        var yellow = Path()
        var alternate = Path()
        for index in first..<last {
            let left = Double(index) * width
            let right = Double(index + 1) * width
            var band = Path()
            band.move(to: CGPoint(x: plot.x(left), y: rect.maxY))
            band.addLine(to: CGPoint(x: plot.x(right), y: rect.maxY))
            band.addLine(to: CGPoint(x: plot.x(right + slant), y: rect.minY))
            band.addLine(to: CGPoint(x: plot.x(left + slant), y: rect.minY))
            band.closeSubpath()
            if index.isMultiple(of: 2) { yellow.addPath(band) }
            else { alternate.addPath(band) }
        }
        layer.fill(yellow, with: .color(.yellow.opacity(kind == .safetyCar ? 0.20 : 0.13)))
        layer.fill(alternate, with: .color(kind == .safetyCar ? .orange.opacity(0.23) : .yellow.opacity(0.06)))
    }

    private func drawFlagTimeline(in context: GraphicsContext, plot: Plot, frontier: Double) {
        let y = plot.rect.maxY + (history.isQualifying ? 37 : 26) + plot.detailInset
        var labelEdge = -CGFloat.infinity
        for flag in history.flags {
            guard let kind = FlagKind(flag.state) else { continue }
            let from = max(flag.start, plot.window.lowerBound)
            let to = min(flag.end, plot.window.upperBound, frontier)
            guard to > from else { continue }
            let left = plot.x(from)
            let right = plot.x(to)
            var line = Path()
            line.move(to: CGPoint(x: left, y: y))
            line.addLine(to: CGPoint(x: right, y: y))
            if from == flag.start {
                line.move(to: CGPoint(x: left, y: y - 3))
                line.addLine(to: CGPoint(x: left, y: y + 3))
            }
            if to == flag.end {
                line.move(to: CGPoint(x: right, y: y - 3))
                line.addLine(to: CGPoint(x: right, y: y + 3))
            }
            context.stroke(line, with: .color(kind.colour), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            if let title = kind.title(zones: flag.zones) {
                let middle = plot.x((flag.start + flag.end) / 2)
                let x = min(right, max(left, middle))
                let halfWidth = CGFloat(title.count) * 2.5
                guard x - halfWidth > labelEdge + 3 else { continue }
                label(title, in: context, at: CGPoint(x: x, y: y + 8), colour: kind.colour, size: 8)
                labelEdge = x + halfWidth
            }
        }
    }

    private func stroke(from start: CGPoint, to end: CGPoint, in context: GraphicsContext,
                        colour: Color, dash: [CGFloat] = []) {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: 1, dash: dash))
    }

    private func label(_ value: String, in context: GraphicsContext, at point: CGPoint,
                       anchor: UnitPoint = .center, colour: Color = .secondary,
                       size: CGFloat = 9, opacity: Double = 1) {
        let text = Text(verbatim: value).font(.system(size: size, weight: .medium, design: .monospaced))
            .foregroundColor(colour.opacity(opacity))
        context.draw(context.resolve(text), at: point, anchor: anchor)
    }

    private func unit(_ value: Double) -> Double { min(1, max(0, value)) }
}
