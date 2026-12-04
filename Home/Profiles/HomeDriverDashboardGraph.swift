import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeDriverDashboardGraph: View {
    struct Sample {
        let label: String
        let value: Double?
        var colour: Color? = nil
    }

    struct Series: Equatable {
        let id: String
        let colour: Color
        let values: [Double?]
        let styles: [HomeDriverVersusStyle]
    }

    let samples: [Sample]
    let colour: Color
    var opponents: [Series] = []
    var lowerIsBetter = false
    var byGrandPrix = false
    var primaryID = ""
    var noDataMessage = "Données indisponibles"
    var selectedIndex: Int? = nil
    var fullWidth = false
    var percentages = false

    static func plotInsets(for width: CGFloat, fullWidth: Bool, byGrandPrix: Bool) -> (left: CGFloat, right: CGFloat) {
        if fullWidth {
            return (byGrandPrix ? 10 : 13, HomeProfileChartAxis.ordinateWidth)
        }
        return (14, min(52, max(30, width * 0.14)))
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motion: Motion?

    private struct Plot: Equatable {
        let series: [Series]
        let minimum: Double
        let maximum: Double

        var count: Int { series.reduce(0) { $0 + $1.values.compactMap { $0 }.count } }

        func curves() -> [Curve] {
            series.map { line in
                let last = max(1, line.values.count - 1)
                let points = line.values.enumerated().map { index, value -> Vertex? in
                    guard let value else { return nil }
                    let style = line.styles.indices.contains(index) ? line.styles[index] : .init(colour: line.colour)
                    return Vertex(x: line.values.count == 1 ? 0.5 : CGFloat(index) / CGFloat(last),
                                  value: value, style: style, opacity: 1)
                }
                return Curve(id: line.id, points: points)
            }
        }
    }

    private struct Vertex {
        let x: CGFloat
        let value: Double
        let style: HomeDriverVersusStyle
        var opacity: Double
        var lineOpacity = 1.0

        func moved(to target: Self, fraction: Double) -> Self {
            Vertex(x: x + (target.x - x) * CGFloat(fraction),
                   value: value + (target.value - value) * fraction,
                   style: .init(colour: style.colour.mix(with: target.style.colour, by: fraction),
                                dash: fraction < 0.5 ? style.dash : target.style.dash),
                   opacity: opacity + (target.opacity - opacity) * fraction,
                   lineOpacity: lineOpacity + (target.lineOpacity - lineOpacity) * fraction)
        }
    }

    private struct Curve {
        let id: String
        let points: [Vertex?]

        var hasData: Bool { points.contains { $0 != nil } }

        func reveal(_ fraction: Double) -> Self {
            let existing = points.compactMap { $0 }
            guard let first = existing.first, let last = existing.last else { return self }
            let end = first.x + (last.x - first.x) * CGFloat(fraction)
            var visible: [Vertex?] = []
            var previous: Vertex?
            for point in points {
                if let point, point.x > end {
                    if let previous, previous.x < end {
                        let progress = Double((end - previous.x) / (point.x - previous.x))
                        visible.append(previous.moved(to: point, fraction: progress))
                    }
                    break
                }
                visible.append(point)
                previous = point
            }
            return Curve(id: id, points: visible)
        }

        func faded(_ fraction: Double) -> Self {
            Curve(id: id, points: points.map { point in
                guard var point else { return nil }
                point.opacity *= fraction
                point.lineOpacity *= fraction
                return point
            })
        }

        func morph(to target: Self, fraction: Double) -> Self {
            let count = max(points.count, target.points.count)
            let from = alignedVertices(count: count)
            let to = target.alignedVertices(count: count)
            let vertices = zip(from, to).map { start, end -> Vertex? in
                if let start, let end { return start.moved(to: end, fraction: fraction) }
                if var start {
                    start.opacity *= 1 - fraction
                    start.lineOpacity *= 1 - fraction
                    return start
                }
                if var end {
                    end.opacity *= fraction
                    end.lineOpacity *= fraction
                    return end
                }
                return nil
            }
            return Curve(id: id, points: vertices)
        }

        private func alignedVertices(count: Int) -> [Vertex?] {
            let last = max(1, count - 1)
            let slots = points.indices.map { Int((Double($0 * last) / Double(max(1, points.count - 1))).rounded()) }
            let verticesBySlot = Dictionary(lastWins: zip(slots, points))
            return (0..<count).map { index in
                if let point = verticesBySlot[index] { return point }
                guard let upper = slots.firstIndex(where: { $0 > index }), upper > 0,
                      let left = points[upper - 1], let right = points[upper] else { return nil }
                let fraction = Double(index - slots[upper - 1]) / Double(slots[upper] - slots[upper - 1])
                var interpolated = left.moved(to: right, fraction: fraction)
                interpolated.opacity = 0
                return interpolated
            }
        }
    }

    private struct Motion {
        static let duration = 0.55
        let began: Date
        let start: [Curve]
        let end: [Curve]
        let minimum: Double
        let maximum: Double
        let destination: Plot

        func fraction(at date: Date) -> Double {
            min(1, max(0, date.timeIntervalSince(began) / Self.duration))
        }

        func frame(at date: Date) -> (curves: [Curve], minimum: Double, maximum: Double) {
            let elapsed = fraction(at: date)
            if elapsed >= 1 { return (end, destination.minimum, destination.maximum) }
            let t = elapsed * elapsed * (3 - 2 * elapsed)
            let previous = Dictionary(lastWins: start.map { ($0.id, $0) })
            let current = Dictionary(lastWins: end.map { ($0.id, $0) })
            let outgoing = start.filter { $0.hasData && current[$0.id]?.hasData != true }
                .map { $0.faded(1 - t) }
            let incoming = end.filter(\.hasData).map { curve in
                guard let old = previous[curve.id], old.hasData else { return curve.reveal(elapsed) }
                return old.morph(to: curve, fraction: t)
            }
            return (outgoing + incoming, minimum + (destination.minimum - minimum) * t,
                    maximum + (destination.maximum - maximum) * t)
        }
    }

    private var plot: Plot {
        let allSeries = [Series(id: primaryID, colour: colour, values: samples.map(\.value),
                                styles: samples.map { .init(colour: $0.colour ?? colour) })] + opponents
        let values = allSeries.flatMap { $0.values.compactMap { $0 } }
        let minimum = lowerIsBetter ? (values.min() ?? 0) : min(0, values.min() ?? 0)
        let range = percentages ? 0.01 : 1.0
        return Plot(series: allSeries, minimum: minimum, maximum: max(minimum + range, values.max() ?? 1))
    }

    var body: some View {
        let plot = plot
        graph(plot)
            .onChange(of: plot) { previous, next in
                guard !reduceMotion else { motion = nil; return }
                let now = Date.now
                let visible = motion?.frame(at: now)
                motion = Motion(began: now, start: visible?.curves ?? previous.curves(), end: next.curves(),
                                minimum: visible?.minimum ?? previous.minimum,
                                maximum: visible?.maximum ?? previous.maximum, destination: next)
            }
            .task(id: motion?.began) {
                guard let began = motion?.began else { return }
                do { try await Task.sleep(for: .seconds(Motion.duration)) } catch { return }
                if !Task.isCancelled, motion?.began == began { motion = nil }
            }
    }

    @ViewBuilder
    private func graph(_ destination: Plot) -> some View {
        if destination.count == 0 && motion == nil {
            Text(noDataMessage).font(.caption).foregroundStyle(.secondary)
        } else {
            SwiftUI.TimelineView(.animation(paused: motion == nil)) { timeline in
                let frame = motion?.frame(at: timeline.date) ?? (curves: destination.curves(), minimum: destination.minimum, maximum: destination.maximum)
                Canvas { context, size in
                    guard size.width > 36, size.height > 27 else { return }
                    let minimum = frame.minimum
                    let maximum = frame.maximum
                    let ticks = (0...3).map { minimum + Double($0) * (maximum - minimum) / 3 }
                    let (left, right) = Self.plotInsets(for: size.width, fullWidth: fullWidth, byGrandPrix: byGrandPrix)
                    let tickLabels = ticks.map { tick in
                        let label = percentages ? tick.formatted(.percent.precision(.fractionLength(0...1)))
                            : tick.formatted(.number.precision(.fractionLength(0...1)))
                        return HomeProfileChartAxis.fittedLabel(label, in: context, size: size,
                                                                fontSize: 9, maxWidth: right - (fullWidth ? 10 : 5),
                                                                monospaced: true)
                    }
                    let plot = CGRect(x: left, y: 8, width: max(1, size.width - left - right), height: size.height - 26)
                    func y(_ value: Double) -> CGFloat {
                        let ratio = (value - minimum) / (maximum - minimum)
                        return plot.minY + plot.height * CGFloat(lowerIsBetter ? ratio : 1 - ratio)
                    }
                    for step in 0...3 {
                        let value = ticks[step]
                        let ordinate = y(value)
                        let line = Path { path in
                            path.move(to: CGPoint(x: plot.minX, y: ordinate))
                            path.addLine(to: CGPoint(x: plot.maxX, y: ordinate))
                        }
                        context.stroke(line, with: .color(.white.opacity(0.16)), lineWidth: 0.5)
                        let labelX = plot.maxX + (fullWidth ? 4 : 3)
                        context.draw(tickLabels[step], at: CGPoint(x: labelX, y: ordinate), anchor: .leading)
                    }
                    let pitch = plot.width / CGFloat(max(1, samples.count - 1))
                    func abscissa(_ index: Int) -> CGFloat {
                        samples.count == 1 ? plot.midX : plot.minX + CGFloat(index) * pitch
                    }
                    if let selectedIndex, samples.indices.contains(selectedIndex) {
                        let x = abscissa(selectedIndex)
                        let marker = Path { path in
                            path.move(to: CGPoint(x: x, y: plot.minY))
                            path.addLine(to: CGPoint(x: x, y: plot.maxY))
                        }
                        context.stroke(marker, with: .color(.white.opacity(0.40)),
                                       style: StrokeStyle(lineWidth: 0.7, dash: [3, 3]))
                    }
                    if fullWidth && byGrandPrix {
                        let flagWidth = min(pitch, 2 * left)
                        for (index, sample) in samples.enumerated() {
                            let flag = HomeProfileChartAxis.flag(sample.label, in: context, size: size, slotWidth: flagWidth)
                            context.draw(flag, at: CGPoint(x: abscissa(index), y: plot.maxY + 12))
                        }
                    } else if !byGrandPrix {
                        let labels = samples.map(\.label)
                        let years = HomeProfileChartAxis.yearTicks(labels, width: plot.width, spacing: 26)
                        for tick in years {
                            let label = Text(String(tick.year)).font(.system(size: 9)).foregroundColor(.secondary)
                            context.draw(label, at: CGPoint(x: plot.minX + tick.fraction * plot.width, y: plot.maxY + 12))
                        }
                    } else {
                        let axisLabels = samples.map {
                            context.resolve(Text(verbatim: $0.label).font(.system(size: 12))
                                .foregroundColor(.secondary))
                        }
                        var labelEdge = -CGFloat.infinity
                        let finalLabelStart = plot.maxX - (axisLabels.last?.measure(in: size).width ?? 0) / 2
                        for (index, label) in axisLabels.enumerated() {
                            let x = abscissa(index)
                            let halfLabel = label.measure(in: size).width / 2
                            let isLast = index == samples.count - 1
                            if isLast || (x - halfLabel >= labelEdge + 4 && x + halfLabel + 4 <= finalLabelStart) {
                                context.draw(label, at: CGPoint(x: x, y: plot.maxY + 12))
                                labelEdge = x + halfLabel
                            }
                        }
                    }
                    for curve in frame.curves {
                        var previous: (CGPoint, Vertex)?
                        var dashPhase: CGFloat = 0
                        for vertex in curve.points {
                            guard let vertex else { previous = nil; dashPhase = 0; continue }
                            let point = CGPoint(x: plot.minX + vertex.x * plot.width, y: y(vertex.value))
                            if let (start, prior) = previous {
                                let line = Path { path in
                                    path.move(to: start)
                                    path.addLine(to: point)
                                }
                                let hues = Gradient(colors: [prior.style.colour, vertex.style.colour])
                                var segment = context
                                segment.opacity = min(prior.lineOpacity, vertex.lineOpacity)
                                segment.stroke(line, with: .linearGradient(hues, startPoint: start, endPoint: point),
                                               style: StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: vertex.style.dash,
                                                                  dashPhase: dashPhase))
                                dashPhase += hypot(point.x - start.x, point.y - start.y)
                            }
                            context.fill(Path(ellipseIn: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)),
                                         with: .color(vertex.style.colour.opacity(vertex.opacity)))
                            previous = (point, vertex)
                        }
                    }
                }
            }
            .frame(minHeight: 92, maxHeight: .infinity)
            .accessibilityLabel("Graphique, \(destination.count) valeurs")
        }
    }
}
