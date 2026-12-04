import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeLapPerformanceView: View {
    typealias Series = HomeSessionArchive.LapTimeSeries

    let series: [Series]
    let pitWindowBoundaries: [Double]
    let sessionKey: Int?
    let motion: SessionMotion?

    @Binding var entrance: HomeLapChartEntrance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var animating = false
    @State private var outgoingColumns: [DriverColumn] = []

    enum SessionMotion: Equatable {
        case folding(Date, previousArrival: Date?)
        case arriving(Date)
    }

    static let foldDuration: TimeInterval = 0.55
    private static let labelRollDuration: TimeInterval = 0.24
    private static let labelRollStagger: TimeInterval = 0.23
    private static let rollDuration = labelRollDuration + labelRollStagger

    private enum Filter: Equatable {
        case all, compound(String), phase(Int)

        func includes(_ point: Series.Point, boundaries: [Double]) -> Bool {
            switch self {
            case .all: true
            case .compound(let tyre): point.compound == tyre
            case .phase(let number): boundaries.prefix { $0 <= point.minute }.count + 1 == number
            }
        }
    }

    private struct DriverColumn {
        let code: String
        let colour: Color
        let sessionMean: Double
        let distribution: Distribution?
    }

    private struct Distribution {
        let fastest: Double
        let slowest: Double
        let lower: Double
        let upper: Double
        let mean: Double
    }

    @State private var filter: Filter = .all
    @State private var coverage = 50

    var body: some View {
        let points = series.flatMap(\.points)
        let compounds = Set(points.compactMap(\.compound)).sorted()
        let columns = makeColumns()
        VStack(alignment: .leading, spacing: 6) {
            Text("Comparaison des performances")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            chart(columns)
            if case .phase = filter {
                let times = pitWindowBoundaries.map {
                    String(HomeSessionArchive.formatted($0 * 60).dropLast(4))
                }.joined(separator: " / ")
                Text("Passages médians aux stands · \(times)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Menu {
                    Picker("Intervalle central", selection: $coverage.homeHapticSelection) {
                        ForEach([50, 68, 80, 90, 95, 99], id: \.self) { value in
                            Text("\(value) %").tag(value)
                        }
                    }
                } label: {
                    controlLabel("\(coverage) %", icon: "chart.bar")
                }
                if !compounds.isEmpty {
                    Menu {
                        Button("Sans filtre de gomme") {
                            guard case .compound = filter else { return }
                            HomeHaptics.selection()
                            filter = .all
                        }
                        ForEach(compounds, id: \.self) { tyre in
                            Button {
                                guard filter != .compound(tyre) else { return }
                                HomeHaptics.selection()
                                filter = .compound(tyre)
                            } label: {
                                optionLabel(HomeLapTimesCard.compoundName(tyre), selected: filter == .compound(tyre))
                            }
                        }
                    } label: {
                        controlLabel(compoundTitle, icon: "circle.circle")
                    }
                }
                Menu {
                    Button("Sans filtre de relais") {
                        guard case .phase = filter else { return }
                        HomeHaptics.selection()
                        filter = .all
                    }
                    ForEach(1...(pitWindowBoundaries.count + 1), id: \.self) { phase in
                        Button {
                            guard filter != .phase(phase) else { return }
                            HomeHaptics.selection()
                            filter = .phase(phase)
                        } label: {
                            optionLabel("Relais \(phase)", selected: filter == .phase(phase))
                        }
                    }
                } label: {
                    controlLabel(stintTitle, icon: "flag")
                }
                .disabled(pitWindowBoundaries.isEmpty)
                .accessibilityHint(pitWindowBoundaries.isEmpty ? "Aucun passage aux stands horodaté." : "")
            }
            .tint(.white)
            .modifier(HomeCircuitFooterClearance())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: sessionKey) {
            filter = .all
            coverage = 50
        }
        .onChange(of: motion) {
            if case .some(.folding) = motion { outgoingColumns = columns }
        }
        .task(id: motion) { await playAnimation() }
    }

    private var compoundTitle: String {
        if case .compound(let tyre) = filter { return HomeLapTimesCard.compoundName(tyre) }
        return "Pneus"
    }

    private var stintTitle: String {
        if case .phase(let number) = filter { return "Relais \(number)" }
        return "Relais"
    }

    private func controlLabel(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.caption.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .padding(.horizontal, 9)
            .frame(height: 38)
            .modifier(HomeGlass(radius: 19))
    }

    @ViewBuilder
    private func optionLabel(_ title: String, selected: Bool) -> some View {
        if selected { Label(title, systemImage: "checkmark") }
        else { Text(title) }
    }

    private func makeColumns() -> [DriverColumn] {
        let tail = (1 - Double(coverage) / 100) / 2
        return series.map { driver in
            let times = driver.points.filter { filter.includes($0, boundaries: pitWindowBoundaries) }
                .map(\.duration).sorted()
            let distribution: Distribution?
            if let fastest = times.first, let slowest = times.last {
                distribution = Distribution(fastest: fastest, slowest: slowest,
                                            lower: quantile(tail, in: times), upper: quantile(1 - tail, in: times),
                                            mean: times.reduce(0, +) / Double(times.count))
            } else {
                distribution = nil
            }
            let sessionMean = driver.points.isEmpty ? Double.infinity
                : driver.points.reduce(0) { $0 + $1.duration } / Double(driver.points.count)
            return DriverColumn(code: driver.code,
                                colour: HomeLapTimesChart.teamColour(driver.driver?.teamColour) ?? .gray,
                                sessionMean: sessionMean, distribution: distribution)
        }.sorted { $0.sessionMean == $1.sessionMean ? $0.code < $1.code : $0.sessionMean < $1.sessionMean }
    }

    private func quantile(_ fraction: Double, in times: [Double]) -> Double {
        let index = Double(times.count - 1) * fraction
        let lower = Int(index.rounded(.down))
        let upper = Int(index.rounded(.up))
        return times[lower] + (times[upper] - times[lower]) * (index - Double(lower))
    }

    private struct Reveal {
        let elapsed: TimeInterval
        let count: Int

        static let labelsStart: TimeInterval = 0.21
        static let meanDelay: TimeInterval = 0.13
        static let whiskerDelay: TimeInterval = 0.24
        static let boxDelay: TimeInterval = 0.42
        static let boxDuration: TimeInterval = 0.27
        static let dataStart: TimeInterval = labelsStart + meanDelay

        private var columnInterval: TimeInterval {
            min(0.045, 0.38 / Double(max(1, count - 1)))
        }

        var duration: TimeInterval {
            labelStart(for: max(0, count - 1)) + Self.boxDelay + Self.boxDuration
        }

        func labelStart(for index: Int) -> TimeInterval {
            Self.labelsStart + Double(index) * columnInterval
        }

        func progress(after start: TimeInterval, over duration: TimeInterval) -> Double {
            min(1, max(0, (elapsed - start) / duration))
        }
    }

    private struct ChartGeometry {
        let rect: CGRect
        let fastest: Double
        let slowest: Double
        let pitch: CGFloat

        func y(_ time: Double) -> CGFloat {
            guard slowest > fastest else { return rect.midY }
            let fraction = (time - fastest) / (slowest - fastest)
            return rect.maxY - rect.height * CGFloat(fraction)
        }
    }

    private struct ChartFrame {
        let chrome: Reveal
        let data: Reveal
        var rollElapsed: TimeInterval? = nil
    }

    private func playAnimation() async {
        let now = Date.now
        if entrance.performance == nil { entrance.performance = now }
        let duration = Reveal(elapsed: 0, count: series.count).duration
        let end: Date
        switch motion {
        case .some(.folding(let start, _)):
            end = start.addingTimeInterval(Self.foldDuration)
        case .some(.arriving(let start)):
            end = start.addingTimeInterval(Self.rollDuration + duration - Reveal.dataStart)
        case nil:
            end = (entrance.performance ?? now).addingTimeInterval(duration)
        }
        let remaining = end.timeIntervalSince(now)
        animating = !reduceMotion && remaining > 0
        if animating {
            do { try await Task.sleep(for: .seconds(remaining)) }
            catch { return }
        }
        guard !Task.isCancelled else { return }
        animating = false
        if case .some(.folding) = motion { return }
        outgoingColumns = []
    }

    private func chartFrame(at now: Date, count: Int) -> ChartFrame {
        let complete = Reveal(elapsed: .infinity, count: count)
        if reduceMotion { return ChartFrame(chrome: complete, data: complete) }
        let intro = entrance.performance ?? now
        switch motion {
        case .some(.folding(let start, let previousArrival)):
            let shown: TimeInterval
            if let previousArrival {
                shown = start.timeIntervalSince(previousArrival) - Self.rollDuration + Reveal.dataStart
            } else {
                shown = start.timeIntervalSince(intro)
            }
            let from = max(Reveal.dataStart, min(complete.duration, shown))
            let progress = min(1, max(0, now.timeIntervalSince(start) / Self.foldDuration))
            let elapsed = Reveal.dataStart + (from - Reveal.dataStart) * (1 - progress)
            return ChartFrame(chrome: complete, data: Reveal(elapsed: elapsed, count: count))
        case .some(.arriving(let start)):
            let elapsed = now.timeIntervalSince(start)
            let dataTime = elapsed - Self.rollDuration + Reveal.dataStart
            return ChartFrame(chrome: complete, data: Reveal(elapsed: dataTime, count: count),
                              rollElapsed: elapsed < Self.rollDuration ? elapsed : nil)
        case nil:
            let reveal = Reveal(elapsed: now.timeIntervalSince(intro), count: count)
            return ChartFrame(chrome: reveal, data: reveal)
        }
    }

    private func chart(_ columns: [DriverColumn]) -> some View {
        let distributions = columns.compactMap(\.distribution)
        let fastest = distributions.map(\.fastest).min() ?? 0
        let slowest = distributions.map(\.slowest).max() ?? fastest
        let paused = !animating || reduceMotion
        let schedule: AnimationTimelineSchedule = .animation(minimumInterval: 1.0 / 60.0, paused: paused)
        return SwiftUI.TimelineView(schedule) { timeline in
            let now: Date = paused ? Date.now : timeline.date
            let frame = chartFrame(at: now, count: columns.count)
            Canvas { context, size in
                drawChart(columns, in: context, size: size, fastest: fastest, slowest: slowest,
                          hasData: !distributions.isEmpty, frame: frame)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel("Temps au tour par pilote, des plus rapides aux plus lents")
        .accessibilityValue(columns.map { driver in
            guard let distribution = driver.distribution else { return "\(driver.code), aucun tour" }
            return "\(driver.code), moyenne \(HomeSessionArchive.formatted(distribution.mean))"
        }.joined(separator: ". "))
    }

    private func drawChart(_ columns: [DriverColumn], in context: GraphicsContext, size: CGSize,
                           fastest: Double, slowest: Double, hasData: Bool, frame: ChartFrame) {
        let plot = CGRect(x: 4, y: 8, width: size.width - 54, height: size.height - 41)
        guard plot.width > 0, plot.height > 0 else { return }
        let pitch = plot.width / CGFloat(max(1, columns.count))
        let geometry = ChartGeometry(rect: plot, fastest: fastest, slowest: slowest, pitch: pitch)

        if hasData {
            drawGraduations(in: context, geometry: geometry, reveal: frame.chrome)
        } else if frame.rollElapsed == nil {
            let message: LocalizedStringKey = columns.isEmpty ? "Aucun pilote disponible." : "Aucun tour pour ce filtre"
            context.draw(Text(message).font(.footnote).foregroundColor(.secondary),
                         at: CGPoint(x: plot.midX, y: plot.midY))
        }

        if let elapsed = frame.rollElapsed {
            drawRollingLabels(columns, in: context, plot: plot, elapsed: elapsed)
        } else {
            drawLabels(columns, in: context, plot: plot, reveal: frame.chrome)
        }

        for (index, driver) in columns.enumerated() {
            guard let distribution = driver.distribution else { continue }
            let x = plot.minX + (CGFloat(index) + 0.5) * pitch
            let start = frame.data.labelStart(for: index)
            drawDistribution(distribution, in: context, geometry: geometry, x: x,
                             colour: driver.colour, start: start, reveal: frame.data)
        }
    }

    private func drawRollingLabels(_ columns: [DriverColumn], in context: GraphicsContext,
                                   plot: CGRect, elapsed: TimeInterval) {
        let band = CGRect(x: plot.minX - 2, y: plot.maxY + 3, width: plot.width + 4, height: 36)
        var clipped = context
        clipped.clip(to: Path(band))
        let complete = Reveal(elapsed: .infinity, count: columns.count)

        func offset(for index: Int, count: Int) -> CGFloat {
            let position = Double(index) / Double(max(1, count - 1))
            let delay = position * Self.labelRollStagger
            let t = min(1, max(0, (elapsed - delay) / Self.labelRollDuration))
            return band.height * CGFloat(t * t * (3 - 2 * t))
        }

        drawLabels(outgoingColumns, in: clipped, plot: plot, reveal: complete) { index in
            offset(for: index, count: outgoingColumns.count)
        }
        drawLabels(columns, in: clipped, plot: plot, reveal: complete) { index in
            offset(for: index, count: columns.count) - band.height
        }
    }

    private func drawLabels(_ columns: [DriverColumn], in context: GraphicsContext, plot: CGRect,
                            reveal: Reveal, offset: (Int) -> CGFloat = { _ in 0 }) {
        guard !columns.isEmpty else { return }
        let pitch = plot.width / CGFloat(columns.count)
        for (index, driver) in columns.enumerated() {
            let x = plot.minX + (CGFloat(index) + 0.5) * pitch
            let start = reveal.labelStart(for: index)
            let progress = reveal.progress(after: start, over: 0.22)
            let origin = CGPoint(x: x, y: plot.maxY + 5 + offset(index))
            drawDriverLabel(driver, in: context, at: origin, pitch: pitch, progress: progress)
        }
    }

    private func drawGraduations(in context: GraphicsContext, geometry: ChartGeometry, reveal: Reveal) {
        let plot = geometry.rect
        let fractions: [Double] = geometry.slowest == geometry.fastest ? [0] : [0, 0.25, 0.5, 0.75, 1]
        for (index, fraction) in fractions.enumerated() {
            let start = Double(index) * 0.035
            let progress = reveal.progress(after: start, over: 0.19)
            guard progress > 0 else { continue }
            let time = geometry.fastest + (geometry.slowest - geometry.fastest) * fraction
            let level = geometry.y(time)
            let edge = plot.minX + plot.width * CGFloat(progress)
            strokeLine(from: CGPoint(x: plot.minX, y: level), to: CGPoint(x: edge, y: level),
                       in: context, colour: .white.opacity(0.12))
            let opacity = reveal.progress(after: start + 0.14, over: 0.10)
            let label = Text(verbatim: HomeSessionArchive.formatted(time))
                .font(.system(size: 8, design: .monospaced)).foregroundColor(.secondary)
            var layer = context
            layer.opacity = opacity
            layer.draw(layer.resolve(label), at: CGPoint(x: plot.maxX + 5, y: level), anchor: .leading)
        }
    }

    private func drawDriverLabel(_ driver: DriverColumn, in context: GraphicsContext,
                                 at origin: CGPoint, pitch: CGFloat, progress: Double) {
        guard progress > 0 else { return }
        let label = Text(verbatim: driver.code)
            .font(.system(size: min(9, pitch * 0.88), weight: .medium, design: .monospaced))
            .foregroundColor(driver.colour)
        let decay = exp(-5.8 * progress)
        let bounce = cos(9 * progress)
        let scale: CGFloat = progress == 1 ? 1 : CGFloat(max(0.08, 1 - decay * bounce))
        var layer = context
        layer.opacity = min(1, progress * 4)
        layer.translateBy(x: origin.x, y: origin.y)
        layer.rotate(by: .degrees(90))
        layer.scaleBy(x: scale, y: scale)
        layer.draw(layer.resolve(label), at: .zero, anchor: .leading)
    }

    private func drawDistribution(_ distribution: Distribution, in context: GraphicsContext,
                                  geometry: ChartGeometry, x: CGFloat, colour: Color,
                                  start: TimeInterval, reveal: Reveal) {
        let meanProgress = reveal.progress(after: start + Reveal.meanDelay, over: 0.16)
        guard meanProgress > 0 else { return }
        let halfBox = min(8, geometry.pitch * 0.34)
        let mean = geometry.y(distribution.mean)
        let whiskerProgress = reveal.progress(after: start + Reveal.whiskerDelay, over: 0.25)
        let boxProgress = reveal.progress(after: start + Reveal.boxDelay, over: Reveal.boxDuration)
        if whiskerProgress > 0 {
            drawWhiskers(in: context, x: x, mean: mean,
                         upper: geometry.y(distribution.slowest), lower: geometry.y(distribution.fastest),
                         cap: halfBox * 0.58, colour: colour, progress: whiskerProgress)
        }
        if boxProgress > 0 {
            let upper = geometry.y(distribution.upper)
            let lower = geometry.y(distribution.lower)
            drawBox(in: context, x: x, mean: mean, upper: upper, lower: lower,
                    halfWidth: halfBox, colour: colour, progress: boxProgress)
        }
        let meanLeft = x - halfBox
        let meanRight = meanLeft + 2 * halfBox * CGFloat(meanProgress)
        strokeLine(from: CGPoint(x: meanLeft, y: mean), to: CGPoint(x: meanRight, y: mean),
                   in: context, colour: .white, width: 2)
    }

    private func drawWhiskers(in context: GraphicsContext, x: CGFloat, mean: CGFloat,
                              upper: CGFloat, lower: CGFloat, cap: CGFloat, colour: Color, progress: Double) {
        let capProgress = max(0, (progress - 0.8) / 0.2)
        let capWidth = cap * CGFloat(capProgress)
        let amount = CGFloat(progress)
        let top = mean + (upper - mean) * amount
        let bottom = mean + (lower - mean) * amount
        strokeLine(from: CGPoint(x: x, y: top), to: CGPoint(x: x, y: bottom),
                   in: context, colour: colour, width: 1.25)
        if capWidth > 0 {
            for level in [top, bottom] {
                strokeLine(from: CGPoint(x: x - capWidth, y: level), to: CGPoint(x: x + capWidth, y: level),
                           in: context, colour: colour)
            }
        }
    }

    private func drawBox(in context: GraphicsContext, x: CGFloat, mean: CGFloat, upper: CGFloat, lower: CGFloat,
                         halfWidth: CGFloat, colour: Color, progress: Double) {
        let amount = CGFloat(progress)
        let top = mean + (upper - mean) * amount
        let bottom = mean + (lower - mean) * amount
        let height = max(2 * amount, bottom - top)
        let width = 2 * halfWidth * amount
        let box = Path(CGRect(x: x - width / 2, y: (top + bottom - height) / 2, width: width, height: height))
        context.fill(box, with: .color(colour.opacity(0.55 * progress)))
        context.stroke(box, with: .color(colour.opacity(progress)), lineWidth: 1)
    }

    private func strokeLine(from: CGPoint, to: CGPoint, in context: GraphicsContext, colour: Color, width: CGFloat = 1) {
        var path = Path()
        path.move(to: from)
        path.addLine(to: to)
        context.stroke(path, with: .color(colour), lineWidth: width)
    }
}
