import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeTyreChartTiming {
    let compounds: Int

    static let legendStep: TimeInterval = 0.055
    static let legendDuration: TimeInterval = 0.17
    static let compoundStep: TimeInterval = 0.085
    static let eraseDuration: TimeInterval = 0.65
    static let legendTransitionDuration: TimeInterval = 0.26

    var gridStart: TimeInterval { Double(compounds + 2) * Self.legendStep + Self.legendDuration + 0.03 }
    var dataStart: TimeInterval { gridStart + 0.46 }
    var duration: TimeInterval { dataStart + Double(max(0, compounds - 1)) * Self.compoundStep + 1.20 }
}

struct HomeTyreEntry: ViewModifier {
    let start: Date?
    let delay: TimeInterval
    let offset: CGSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var amount: CGFloat?
    private let duration = HomeTyreChartTiming.legendDuration

    private var progress: CGFloat {
        if reduceMotion { return 1 }
        guard let start else { return 0 }
        if let amount { return amount }
        let elapsed = Date.now.timeIntervalSince(start) - delay
        return CGFloat(min(1, max(0, elapsed / duration)))
    }

    func body(content: Content) -> some View {
        let visible = progress
        return content
            .opacity(Double(visible))
            .offset(x: offset.width * (1 - visible), y: offset.height * (1 - visible))
            .allowsHitTesting(visible > 0.2)
            .task(id: start) { await appear() }
    }

    private func appear() async {
        guard !reduceMotion else { amount = 1; return }
        guard let start else { amount = nil; return }
        let elapsed = Date.now.timeIntervalSince(start) - delay
        amount = CGFloat(min(1, max(0, elapsed / duration)))
        if elapsed >= duration { return }
        do {
            if elapsed < 0 { try await Task.sleep(for: .seconds(-elapsed)) }
            withAnimation(.easeOut(duration: min(duration, duration - max(0, elapsed)))) { amount = 1 }
        } catch { return }
    }
}

struct HomeLapTrendChart: View {
    struct Point: Equatable {
        let lap: Int
        let value: Double
    }

    struct Series: Equatable {
        let id: String
        let label: String
        let colour: Color
        let dashed: Bool
        let points: [Point]
        var trend: Polynomial? = nil
    }

    struct Polynomial: Equatable {
        let centre: Double
        let scale: Double
        let cubic: Double
        let quadratic: Double
        let linear: Double
        let constant: Double
        let domain: ClosedRange<Int>
        let supportedRanges: [ClosedRange<Int>]

        func value(at lap: Double) -> Double {
            let x = (lap - centre) / scale
            return ((cubic * x + quadratic) * x + linear) * x + constant
        }

        func slope(at lap: Double) -> Double {
            let x = (lap - centre) / scale
            return ((3 * cubic * x + 2 * quadratic) * x + linear) / scale
        }

        var extrema: [Double] {
            let start = Double(domain.lowerBound)
            let end = Double(domain.upperBound)
            let roots: [Double]
            if abs(cubic) < 1e-10 {
                roots = abs(quadratic) < 1e-10 ? [] : [-linear / (2 * quadratic)]
            } else {
                let discriminant = quadratic * quadratic - 3 * cubic * linear
                if discriminant >= 0 {
                    let offset = sqrt(discriminant)
                    roots = [(-quadratic - offset) / (3 * cubic), (-quadratic + offset) / (3 * cubic)]
                } else {
                    roots = []
                }
            }
            let turningPoints = roots.map { centre + scale * $0 }.filter { start < $0 && $0 < end }
            return ([start, end] + turningPoints).map { value(at: $0) }
        }

        var equation: String {
            let a = cubic / (scale * scale * scale)
            let b = quadratic / (scale * scale) - 3 * centre * a
            let c = linear / scale - 2 * centre * b - 3 * centre * centre * a
            let d = constant - ((a * centre + b) * centre + c) * centre
            if cubic == 0 {
                if quadratic == 0 { return String(format: "Δt = %.4f n %+.3f s", c, d) }
                return String(format: "Δt = %.5f n² %+.4f n %+.3f s", b, c, d)
            }
            return String(format: "Δt = %.6g n³ %+.5g n² %+.4g n %+.3f s", a, b, c, d)
        }
    }

    let series: [Series]
    let firstLap: Int
    let verticalTicks: [Double]
    let axisTitle: String
    let zeroLine: Double?
    var lapTickInterval: Int? = nil
    var legendBelow = false
    var animatesEntrance = false
    var animationStart: Date? = nil
    var loading = false
    let format: (Double) -> String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animating = false
    @State private var highlighted: String?
    @State private var displayed: Snapshot?
    @State private var transition: SessionTransition?
    @State private var completedEntrance = false
    @ScaledMetric(relativeTo: .caption2) private var legendFontSize: CGFloat = 11

    private struct Snapshot: Equatable {
        let series: [Series]
        let ticks: [Double]
    }

    private struct Update: Equatable {
        let snapshot: Snapshot
        let entrance: Date?
    }

    private struct Scale {
        let lower: Double
        let upper: Double
    }

    private struct SessionTransition {
        enum Phase: Equatable { case erasing, legend, drawing }
        let phase: Phase
        let startedAt: Date
        var from: Scale? = nil
        var to: Scale? = nil
        var previousTicks: [Double] = []
        var targetTicks: [Double] = []
        var revealFrom: TimeInterval = 0
    }

    private var incoming: Snapshot { Snapshot(series: series, ticks: verticalTicks) }
    private var current: Snapshot { animatesEntrance ? displayed ?? incoming : incoming }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            plot
            if legendBelow { bottomLegend }
        }
        .task(id: Update(snapshot: incoming, entrance: animationStart)) { await updateChart() }
    }

    private func updateChart() async {
        let target = incoming
        guard animatesEntrance, !reduceMotion else {
            displayed = target
            transition = nil
            animating = false
            return
        }
        if displayed == nil || (displayed == target && transition == nil) {
            displayed = target
            await finishInitialEntrance()
            return
        }
        let now = Date.now
        let source = current
        let timing = HomeTyreChartTiming(compounds: source.series.count)
        if source.series.isEmpty {
            animating = true
            do {
                if let animationStart, !completedEntrance {
                    let gridEnd = animationStart.addingTimeInterval(timing.dataStart)
                    let remaining = gridEnd.timeIntervalSinceNow
                    if remaining > 0 { try await Task.sleep(for: .seconds(remaining)) }
                }
                try await presentReplacement(target)
            } catch { return }
            await drawReplacement(target)
            return
        }
        let fromElapsed = min(timing.duration, max(timing.dataStart, dataElapsed(at: now, snapshot: source)))
        let from = displayedScale(at: now, snapshot: source)
        let to = scale(for: target)
        transition = SessionTransition(phase: .erasing, startedAt: now, from: from, to: to,
                                       previousTicks: source.ticks, targetTicks: target.ticks,
                                       revealFrom: fromElapsed)
        animating = true
        do {
            try await Task.sleep(for: .seconds(HomeTyreChartTiming.eraseDuration))
            try await presentReplacement(target)
        } catch { return }
        await drawReplacement(target)
    }

    private func presentReplacement(_ target: Snapshot) async throws {
        try Task.checkCancellation()
        withAnimation(.easeInOut(duration: HomeTyreChartTiming.legendTransitionDuration)) {
            displayed = target
            transition = SessionTransition(phase: .legend, startedAt: .now)
            if !target.series.contains(where: { $0.id == highlighted }) { highlighted = nil }
        }
        try await Task.sleep(for: .seconds(HomeTyreChartTiming.legendTransitionDuration))
    }

    private func finishInitialEntrance() async {
        guard let animationStart else { animating = false; return }
        let timing = HomeTyreChartTiming(compounds: current.series.count)
        let duration = current.series.isEmpty ? timing.dataStart : timing.duration
        let end = animationStart.addingTimeInterval(duration)
        let remaining = end.timeIntervalSinceNow
        animating = remaining > 0
        if remaining > 0 {
            do { try await Task.sleep(for: .seconds(remaining)) }
            catch { return }
        }
        if !Task.isCancelled {
            animating = false
            completedEntrance = true
        }
    }

    private func drawReplacement(_ snapshot: Snapshot) async {
        guard !Task.isCancelled else { return }
        transition = SessionTransition(phase: .drawing, startedAt: .now)
        animating = true
        let timing = HomeTyreChartTiming(compounds: snapshot.series.count)
        do { try await Task.sleep(for: .seconds(timing.duration - timing.dataStart)) }
        catch { return }
        guard !Task.isCancelled else { return }
        completedEntrance = true
        transition = nil
        animating = false
    }

    private func scale(for snapshot: Snapshot) -> Scale {
        Scale(lower: snapshot.ticks.min() ?? 0, upper: snapshot.ticks.max() ?? 1)
    }

    private func eraseProgress(at now: Date) -> Double {
        guard let transition, transition.phase == .erasing else { return 1 }
        return min(1, max(0, now.timeIntervalSince(transition.startedAt) / HomeTyreChartTiming.eraseDuration))
    }

    private func displayedScale(at now: Date, snapshot: Snapshot) -> Scale {
        guard let transition, transition.phase == .erasing,
              let from = transition.from, let to = transition.to else { return scale(for: snapshot) }
        let t = eraseProgress(at: now)
        let amount = t * t * (3 - 2 * t)
        return Scale(lower: from.lower + (to.lower - from.lower) * amount,
                     upper: from.upper + (to.upper - from.upper) * amount)
    }

    private func dataElapsed(at now: Date, snapshot: Snapshot) -> TimeInterval {
        if !animatesEntrance || reduceMotion { return .infinity }
        let timing = HomeTyreChartTiming(compounds: snapshot.series.count)
        guard let transition else {
            return completedEntrance ? .infinity : animationStart.map { now.timeIntervalSince($0) } ?? 0
        }
        switch transition.phase {
        case .erasing:
            return timing.dataStart + (transition.revealFrom - timing.dataStart) * (1 - eraseProgress(at: now))
        case .legend:
            return timing.dataStart
        case .drawing:
            return timing.dataStart + now.timeIntervalSince(transition.startedAt)
        }
    }

    private struct PlotGeometry {
        let rect: CGRect
        let lastLap: Int
        let firstLap: Int
        let minimum: Double
        let maximum: Double

        func x(_ lap: Double) -> CGFloat {
            guard lastLap > firstLap else { return rect.midX }
            let fraction = (lap - Double(firstLap)) / Double(lastLap - firstLap)
            return rect.minX + rect.width * CGFloat(fraction)
        }

        func y(_ value: Double) -> CGFloat {
            guard maximum > minimum else { return rect.midY }
            let fraction = (value - minimum) / (maximum - minimum)
            return rect.maxY - rect.height * CGFloat(fraction)
        }

        func point(_ point: Point) -> CGPoint {
            CGPoint(x: x(Double(point.lap)), y: y(point.value))
        }
    }

    private struct Reveal {
        let elapsed: TimeInterval
        let timing: HomeTyreChartTiming
        var gridElapsed: TimeInterval? = nil

        func progress(after delay: TimeInterval, over duration: TimeInterval) -> Double {
            min(1, max(0, (elapsed - delay) / duration))
        }

        func gridProgress(after delay: TimeInterval, over duration: TimeInterval) -> Double {
            min(1, max(0, ((gridElapsed ?? elapsed) - delay) / duration))
        }
    }

    private var plot: some View {
        GeometryReader { viewport in
            let left: CGFloat = legendBelow ? 4 : (zeroLine == nil ? 43 : 78)
            let height = viewport.size.height - 47
            let pitch = min(17, max(0, height) / CGFloat(max(1, current.series.count)))
            drawingView(size: viewport.size)
                .contentShape(Rectangle())
                .simultaneousGesture(SpatialTapGesture().onEnded { value in
                    let row = value.location.y - 10
                    guard !legendBelow, value.location.x < left, pitch > 0, row >= 0,
                          row < CGFloat(current.series.count) * pitch else { return }
                    let id = current.series[Int(row / pitch)].id
                    highlighted = highlighted == id ? nil : id
                })
        }
        .padding(.bottom, legendBelow ? 0 : 42)
        .overlay(alignment: .bottomLeading) {
            if !legendBelow, let trace = series.first(where: { $0.id == highlighted }), let trend = trace.trend {
                Text(verbatim: trend.equation)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(trace.colour)
                    .padding(.bottom, 24)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(Text(axisTitle))
        .accessibilityValue(Text(current.series.map(\.label).joined(separator: ", ")))
    }

    private func drawingView(size: CGSize) -> some View {
        let paused = !animating || reduceMotion
        let snapshot = current
        let schedule: AnimationTimelineSchedule = .animation(minimumInterval: 1.0 / 60.0, paused: paused)
        return SwiftUI.TimelineView(schedule) { timeline in
            let now: Date = paused ? Date.now : timeline.date
            let elapsed = dataElapsed(at: now, snapshot: snapshot)
            let gridTime: TimeInterval? = transition == nil && !completedEntrance ? nil : .infinity
            let reveal = Reveal(elapsed: elapsed, timing: HomeTyreChartTiming(compounds: snapshot.series.count),
                                gridElapsed: gridTime)
            Canvas { context, _ in drawPlot(snapshot, in: context, size: size, now: now, reveal: reveal) }
                .overlay {
                    if loading && snapshot.series.isEmpty && elapsed >= reveal.timing.dataStart {
                        ProgressView("Chargement des chronos…").font(.footnote)
                    }
                }
        }
    }

    private func drawPlot(_ snapshot: Snapshot, in context: GraphicsContext, size: CGSize, now: Date, reveal: Reveal) {
        let left: CGFloat = legendBelow ? 4 : (zeroLine == nil ? 43 : 78)
        let plot = CGRect(x: left, y: 10, width: size.width - left - 45, height: size.height - 47)
        guard plot.width > 0, plot.height > 0 else { return }
        let scale = displayedScale(at: now, snapshot: snapshot)
        let last = snapshot.series.compactMap { $0.points.map(\.lap).max() }.max()
            ?? (animatesEntrance ? firstLap + 19 : firstLap)
        let geometry = PlotGeometry(rect: plot, lastLap: last, firstLap: firstLap,
                                    minimum: scale.lower, maximum: scale.upper)
        drawGrid(snapshot, in: context, geometry: geometry, now: now, reveal: reveal)
        if snapshot.series.isEmpty && !loading && incoming.series.isEmpty {
            drawLabel("Aucune donnée pour cette sélection.", in: context,
                      at: CGPoint(x: plot.midX, y: plot.midY), size: 11)
        }

        let pitch = min(17, plot.height / CGFloat(max(1, snapshot.series.count)))
        var traces = context
        traces.clip(to: Path(plot.insetBy(dx: -2, dy: -2)))
        for (index, trace) in snapshot.series.enumerated() {
            let colour = trace.colour.opacity(highlighted == nil || highlighted == trace.id ? 1 : 0.2)
            let dash: [CGFloat] = trace.dashed ? [3, 3] : []
            if !legendBelow {
                let row = plot.minY + (CGFloat(index) + 0.5) * pitch
                drawLabel(trace.label, in: context, at: CGPoint(x: 0, y: row), anchor: .leading,
                          colour: colour, size: min(9, pitch))
                drawLine(from: CGPoint(x: left - 17, y: row), to: CGPoint(x: left - 4, y: row),
                         in: context, colour: colour, dash: dash)
            }
            let start = reveal.timing.dataStart + Double(index) * HomeTyreChartTiming.compoundStep
            drawObservations(trace, in: traces, geometry: geometry, colour: colour, dash: dash,
                             start: start, reveal: reveal)
            if let trend = trace.trend {
                let progress = reveal.progress(after: start + 0.64, over: 0.55)
                drawTrend(trend, in: traces, geometry: geometry, colour: colour, progress: progress)
            }
        }
    }

    private struct GridTick {
        let value: Double
        let opacity: Double
    }

    private func gridTicks(_ snapshot: Snapshot, at now: Date) -> [GridTick] {
        guard let transition, transition.phase == .erasing else {
            return snapshot.ticks.map { GridTick(value: $0, opacity: 1) }
        }
        let previous = Set(transition.previousTicks)
        let next = Set(transition.targetTicks)
        let t = eraseProgress(at: now)
        return previous.union(next).sorted().map { value in
            let alpha: Double
            if previous.contains(value) && next.contains(value) { alpha = 1 }
            else if previous.contains(value) { alpha = 1 - t }
            else { alpha = t }
            return GridTick(value: value, opacity: alpha)
        }
    }

    private func drawGrid(_ snapshot: Snapshot, in context: GraphicsContext, geometry: PlotGeometry,
                          now: Date, reveal: Reveal) {
        let plot = geometry.rect
        let start = reveal.timing.gridStart
        let axis = reveal.gridProgress(after: start, over: 0.22)
        if animatesEntrance {
            drawLine(from: CGPoint(x: plot.minX, y: plot.maxY),
                     to: CGPoint(x: plot.minX + plot.width * CGFloat(axis), y: plot.maxY),
                     in: context, colour: .white.opacity(0.35 * axis))
            drawLine(from: CGPoint(x: plot.minX, y: plot.maxY),
                     to: CGPoint(x: plot.minX, y: plot.maxY - plot.height * CGFloat(axis)),
                     in: context, colour: .white.opacity(0.35 * axis))
        }

        for tick in gridTicks(snapshot, at: now) {
            let value = tick.value
            let raw = geometry.y(value)
            let level = min(plot.maxY, max(plot.minY, raw))
            let edgeOpacity = max(0, 1 - Double(abs(raw - level)) / 16)
            let tickOpacity = tick.opacity * edgeOpacity
            guard tickOpacity > 0 else { continue }
            let fraction = Double((plot.maxY - level) / plot.height)
            let delay = start + fraction * 0.22
            let progress = reveal.gridProgress(after: delay, over: 0.22)
            let opacity = reveal.gridProgress(after: delay, over: 0.09) * tickOpacity
            drawLine(from: CGPoint(x: plot.minX, y: level),
                     to: CGPoint(x: plot.minX + plot.width * CGFloat(progress), y: level),
                     in: context, colour: .white.opacity((value == zeroLine ? 0.45 : 0.13) * progress * tickOpacity))
            if !snapshot.series.isEmpty {
                drawLabel(format(value), in: context, at: CGPoint(x: plot.maxX + 5, y: level),
                          anchor: .leading, opacity: opacity)
            }
        }
        for lap in lapTicks(last: geometry.lastLap) {
            let column = geometry.x(Double(lap))
            let fraction = Double((column - plot.minX) / plot.width)
            let delay = start + fraction * 0.22
            let progress = reveal.gridProgress(after: delay, over: 0.22)
            drawLine(from: CGPoint(x: column, y: plot.maxY),
                     to: CGPoint(x: column, y: plot.maxY - plot.height * CGFloat(progress)),
                     in: context, colour: .white.opacity(0.1 * progress))
            if !snapshot.series.isEmpty {
                drawLabel(String(lap), in: context, at: CGPoint(x: column, y: plot.maxY + 11),
                          opacity: reveal.gridProgress(after: delay, over: 0.09))
            }
        }
        drawLabel(axisTitle, in: context, at: CGPoint(x: plot.midX, y: plot.maxY + 25),
                  opacity: reveal.gridProgress(after: start, over: 0.15))
    }

    private func lapTicks(last: Int) -> [Int] {
        if let interval = lapTickInterval {
            let firstTick = ((firstLap + interval - 1) / interval) * interval
            let ticks = Array(stride(from: firstTick, through: last, by: interval))
            return ticks.isEmpty ? [firstLap] : ticks
        }
        let step = max(1, Int(ceil(Double(last - firstLap) / 5)))
        var ticks = Array(stride(from: firstLap, through: last, by: step))
        if let end = ticks.last, end < last {
            if end > firstLap && last - end < max(2, step / 2) { ticks.removeLast() }
            ticks.append(last)
        }
        return ticks
    }

    private func drawObservations(_ trace: Series, in context: GraphicsContext, geometry: PlotGeometry,
                                  colour: Color, dash: [CGFloat], start: TimeInterval, reveal: Reveal) {
        guard let first = trace.points.first, let last = trace.points.last else { return }
        let span = Double(max(1, last.lap - first.lap))
        let observed = colour.opacity(lapTickInterval == nil ? 1 : 0.35)
        for (index, point) in trace.points.enumerated() {
            let onset = start + Double(point.lap - first.lap) / span * 0.48
            let alpha = reveal.progress(after: onset, over: 0.07)
            let at = geometry.point(point)
            if index > 0, trace.points[index - 1].lap == point.lap - 1 {
                let progress = reveal.progress(after: onset + 0.045, over: 0.08)
                if progress > 0 {
                    let from = geometry.point(trace.points[index - 1])
                    let to = CGPoint(x: from.x + (at.x - from.x) * CGFloat(progress),
                                     y: from.y + (at.y - from.y) * CGFloat(progress))
                    drawLine(from: from, to: to, in: context, colour: observed.opacity(progress), width: 1.25, dash: dash)
                }
            }
            if alpha > 0 {
                let dot = CGRect(x: at.x - 1.5, y: at.y - 1.5, width: 3, height: 3)
                context.fill(Path(ellipseIn: dot), with: .color(observed.opacity(alpha)))
            }
        }
    }

    private func drawTrend(_ trend: Polynomial, in context: GraphicsContext, geometry: PlotGeometry,
                           colour: Color, progress: Double) {
        guard progress > 0 else { return }
        let first = Double(trend.domain.lowerBound)
        let last = first + Double(trend.domain.upperBound - trend.domain.lowerBound) * progress
        let dashed = curve(trend, ranges: [trend.domain], through: last, geometry: geometry)
        let supported = curve(trend, ranges: trend.supportedRanges, through: last, geometry: geometry)
        let fade = min(1, progress * 8)
        context.stroke(dashed, with: .color(colour.opacity(0.8 * fade)),
                       style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
        context.stroke(supported, with: .color(colour.opacity(fade)), lineWidth: 2.5)
    }

    private func curve(_ trend: Polynomial, ranges: [ClosedRange<Int>], through last: Double,
                       geometry: PlotGeometry) -> Path {
        var path = Path()
        for range in ranges {
            let start = Double(range.lowerBound)
            let end = min(Double(range.upperBound), last)
            guard end > start else { continue }
            let third = (end - start) / 3
            let x1 = geometry.x(start)
            let x2 = geometry.x(end)
            let thirdX = (x2 - x1) / 3
            let y1 = trend.value(at: start)
            let y2 = trend.value(at: end)
            let c1 = CGPoint(x: x1 + thirdX, y: geometry.y(y1 + third * trend.slope(at: start)))
            let c2 = CGPoint(x: x2 - thirdX, y: geometry.y(y2 - third * trend.slope(at: end)))
            path.move(to: CGPoint(x: x1, y: geometry.y(y1)))
            path.addCurve(to: CGPoint(x: x2, y: geometry.y(y2)), control1: c1, control2: c2)
        }
        return path
    }

    private func drawLabel(_ value: String, in context: GraphicsContext, at point: CGPoint,
                           anchor: UnitPoint = .center, colour: Color = .secondary,
                           size: CGFloat = 9, opacity: Double = 1) {
        let text = Text(verbatim: value)
            .font(.system(size: size, weight: .medium, design: .monospaced)).foregroundColor(colour)
        var layer = context
        layer.opacity = opacity
        layer.draw(layer.resolve(text), at: point, anchor: anchor)
    }

    private func drawLine(from start: CGPoint, to end: CGPoint, in context: GraphicsContext,
                          colour: Color, width: CGFloat = 1, dash: [CGFloat] = []) {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: width, dash: dash))
    }

    private var bottomLegend: some View {
        VStack(alignment: .leading, spacing: 5) {
            GeometryReader { geometry in
                compoundLegend(width: geometry.size.width)
            }
            .frame(height: 24)
            HStack(spacing: 12) {
                styleKey("Données", width: 1, dash: [], opacity: 0.4)
                    .modifier(HomeTyreEntry(start: animationStart,
                                            delay: Double(current.series.count) * HomeTyreChartTiming.legendStep,
                                            offset: CGSize(width: -12, height: 0)))
                styleKey("Tendance", width: 2.5, dash: [], opacity: 1)
                    .modifier(HomeTyreEntry(start: animationStart,
                                            delay: Double(current.series.count + 1) * HomeTyreChartTiming.legendStep,
                                            offset: CGSize(width: -12, height: 0)))
                styleKey("Peu de données", width: 2, dash: [4, 3], opacity: 0.8)
                    .modifier(HomeTyreEntry(start: animationStart,
                                            delay: Double(current.series.count + 2) * HomeTyreChartTiming.legendStep,
                                            offset: CGSize(width: -12, height: 0)))
            }
            if let trace = current.series.first(where: { $0.id == highlighted }), let trend = trace.trend {
                Text(verbatim: trend.equation)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(trace.colour)
                    .lineLimit(2)
            }
        }
    }

    private func compoundLegend(width: CGFloat) -> some View {
        let traces = current.series
        let fontSize = fittedLegendFont(traces, width: width)
        return HStack(spacing: 14) {
            ForEach(traces, id: \.id) { trace in
                compoundLegendButton(trace, fontSize: fontSize, index: traces.firstIndex(where: { $0.id == trace.id }) ?? 0)
                    .transition(.offset(x: -12).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func compoundLegendButton(_ trace: Series, fontSize: CGFloat, index: Int) -> some View {
        Button {
            HomeHaptics.selection()
            highlighted = highlighted == trace.id ? nil : trace.id
        } label: {
            HStack(spacing: 6) {
                keyLine(colour: trace.colour, width: 2.5, dash: [])
                Text(verbatim: trace.label)
                    .font(.system(size: fontSize))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            }
            .foregroundStyle(trace.colour)
            .opacity(highlighted == nil || highlighted == trace.id ? 1 : 0.3)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(HomeTyreEntry(start: animationStart, delay: Double(index) * HomeTyreChartTiming.legendStep,
                                offset: CGSize(width: -12, height: 0)))
        .accessibilityAddTraits(highlighted == trace.id ? .isSelected : [])
    }

    private func fittedLegendFont(_ traces: [Series], width: CGFloat) -> CGFloat {
        let font = UIFont.systemFont(ofSize: legendFontSize)
        let textWidth = traces.reduce(CGFloat.zero) { total, trace in
            total + (trace.label as NSString).size(withAttributes: [.font: font]).width
        }
        let fixedWidth = CGFloat(traces.count) * 25 + CGFloat(max(0, traces.count - 1)) * 14
        let ratio = min(1, max(0, width - fixedWidth) / max(1, textWidth))
        return max(6, legendFontSize * ratio)
    }

    private func styleKey(_ title: LocalizedStringKey, width: CGFloat, dash: [CGFloat], opacity: Double) -> some View {
        HStack(spacing: 5) {
            keyLine(colour: .white.opacity(opacity), width: width, dash: dash)
            Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
        }
    }

    private func keyLine(colour: Color, width: CGFloat, dash: [CGFloat]) -> some View {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 4))
            path.addLine(to: CGPoint(x: 19, y: 4))
        }
        .stroke(colour, style: StrokeStyle(lineWidth: width, dash: dash))
        .frame(width: 19, height: 8)
    }

}

struct HomeSessionResultsCard: View {
    let session: HomeSessionArchive.Session
    let serverURL: URL
    let eventTitle: String
    let documents: [HomeFIADecisions.Document]
    /// Manche de qualification (1 à 3) ; nil pour les autres sessions.
    var phase: Int? = nil
    let onLapReplay: (HomeLapReplayRequest) -> Void
    @Binding var chartBounds: CGRect?

    @State private var results: HomeSessionArchive.Results?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Résultats").font(.subheadline.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if let results, !results.replayRows.isEmpty {
                    Button {
                        HomeHaptics.navigation()
                        onLapReplay(HomeLapReplayRequest(session: session, serverURL: serverURL,
                                                        eventTitle: eventTitle, results: results))
                    } label: {
                        Label("Afficher sur la carte", systemImage: "map")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.cyan)
                }
            }
            if let results {
                if results.rows.isEmpty {
                    Text("Aucun résultat de chronométrage disponible.").font(.footnote)
                } else {
                    HomeResultsRaceChart(rows: results.rows, bounds: $chartBounds)
                    if results.replayRows.isEmpty {
                        Text("Carte indisponible : les tours ne sont pas horodatés.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } else if failed {
                Text("Résultats indisponibles.").font(.footnote).foregroundStyle(.secondary)
                Button("Réessayer") {
                    HomeHaptics.selection()
                    retry += 1
                }.font(.caption)
            } else {
                ProgressView("Chargement des résultats…").font(.footnote)
            }
        }
        .padding(.vertical, 12)
        .task(id: Request(retry: retry, documents: documents.map(\.id), phase: phase, session: session.sessionKey)) {
            failed = false
            do {
                let loaded = try await HomeSessionArchive.results(for: session, serverURL: serverURL,
                                                                  documents: documents, phase: phase)
                guard !Task.isCancelled else { return }
                results = loaded
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
        // La validation des tours (messages de direction de course) peut arriver après les temps :
        // on relance seul, quelques fois, sans bouton.
        .task(id: results?.validityChecked == false ? retry : -1) {
            guard results?.validityChecked == false, retry < 3 else { return }
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            retry += 1
        }
    }

    private struct Request: Hashable {
        let retry: Int
        let documents: [String]
        let phase: Int?
        let session: Int
    }
}
