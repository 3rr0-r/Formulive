import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeDriverPointsChart: View {
    struct Point: Identifiable {
        let id: Int
        let label: String
        let points: Double
        let colour: Color
        let position: String?
        let event: HomeDriverArchive.GrandPrix?
        let entry: HomeDriverArchive.Participation?

        var positionLabel: String {
            guard let position, !position.isEmpty else { return "—" }
            return Int(position) == nil ? position : "P\(position)"
        }

        var pointsLabel: String {
            points.formatted(.number.precision(.fractionLength(0...3)))
        }
    }

    let points: [Point]
    let seasonYear: Int?
    let blurHeight: CGFloat
    let height: CGFloat
    let showsTitle: Bool
    let fullWidth: Bool
    let openEvent: (Point) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedIndex: Int?
    @State private var hideAt: Date?
    @State private var chartWidth: CGFloat = 0
    @State private var cumulative = false
    @State private var motion: Motion?

    private var axisWidth: CGFloat { fullWidth ? HomeProfileChartAxis.ordinateWidth : 34 }

    private var showsCumulative: Bool { seasonYear != nil && cumulative }

    private var plot: Plot {
        var total = 0.0
        let values = points.map { point in
            total += point.points
            return showsCumulative ? total : point.points
        }
        return Plot(year: seasonYear, values: values, colours: points.map(\.colour), labels: points.map(\.label))
    }

    private struct Plot: Equatable {
        let year: Int?
        let values: [Double]
        let colours: [Color]
        let labels: [String]

        var interval: Double {
            let span = max(1, (values.max() ?? 0) - min(0, values.min() ?? 0)) / 3
            let order = pow(10, floor(log10(span)))
            return ([1.0, 2, 2.5, 5, 10].first { $0 * order >= span } ?? 10) * order
        }

        var ticks: [Double] {
            let step = interval
            let low = floor(min(0, values.min() ?? 0) / step) * step
            let high = ceil(max(low + step, values.max() ?? 0) / step) * step
            return Array(stride(from: low, through: high + step * 0.001, by: step))
        }

        var vertices: [Vertex] {
            let ticks = ticks
            let low = ticks.first ?? 0
            let range = (ticks.last ?? 1) - low
            return values.enumerated().map { index, value in
                Vertex(rank: CGFloat(index) / CGFloat(max(1, values.count - 1)),
                       x: (CGFloat(index) + 0.5) / CGFloat(values.count),
                       y: CGFloat((value - low) / range), colour: colours[index], opacity: 1)
            }
        }
    }

    private struct Vertex {
        let rank: CGFloat
        let x: CGFloat
        let y: CGFloat
        let colour: Color
        let opacity: Double

        func at(rank: CGFloat) -> Self {
            Vertex(rank: rank, x: x, y: y, colour: colour, opacity: opacity)
        }

        func moved(to other: Self, fraction: CGFloat) -> Self {
            Vertex(rank: rank, x: x + (other.x - x) * fraction,
                   y: y + (other.y - y) * fraction,
                   colour: colour.mix(with: other.colour, by: Double(fraction)),
                   opacity: opacity + (other.opacity - opacity) * Double(fraction))
        }

        static func sample(_ vertices: [Self], at rank: CGFloat) -> Self {
            let upper = vertices.firstIndex { $0.rank >= rank - 0.000001 } ?? vertices.count - 1
            let right = vertices[upper]
            if abs(right.rank - rank) < 0.000001 { return right }
            let left = vertices[max(0, upper - 1)]
            let span = right.rank - left.rank
            let fraction = span > 0 ? min(1, max(0, (rank - left.rank) / span)) : 0
            let position = left.moved(to: right, fraction: fraction)
            return Vertex(rank: rank, x: position.x, y: position.y, colour: position.colour, opacity: 0)
        }
    }

    private struct Motion {
        static let duration = 0.55
        let began: Date
        let from: Plot
        let to: Plot
        let start: [Vertex]
        let end: [Vertex]
        let destinationRanks: [CGFloat]

        init(from: Plot, to: Plot, vertices: [Vertex], at date: Date) {
            self.from = from
            self.to = to
            began = date
            let destination = to.vertices
            let count = max(vertices.count, destination.count)
            let ranks = (0..<count).map { CGFloat($0) / CGFloat(max(1, count - 1)) }
            let alignedStart = Self.align(vertices, to: ranks)
            let alignedEnd = Self.align(destination, to: ranks)
            start = ranks.map { Vertex.sample(alignedStart, at: $0) }
            end = ranks.map { Vertex.sample(alignedEnd, at: $0) }
            destinationRanks = alignedEnd.map(\.rank)
        }

        private static func align(_ vertices: [Vertex], to ranks: [CGFloat]) -> [Vertex] {
            vertices.enumerated().map { index, vertex in
                let slot = CGFloat(index) * CGFloat(ranks.count - 1) / CGFloat(max(1, vertices.count - 1))
                return vertex.at(rank: ranks[Int(slot.rounded())])
            }
        }

        func progress(at date: Date) -> CGFloat {
            CGFloat(min(1, max(0, date.timeIntervalSince(began) / Self.duration)))
        }

        func vertices(at date: Date) -> [Vertex] {
            let t = progress(at: date)
            let eased = t * t * (3 - 2 * t)
            return zip(start, end).map { $0.0.moved(to: $0.1, fraction: eased) }
        }
    }

    var body: some View {
        let plot = plot
        if !points.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                if showsTitle || seasonYear != nil {
                    chartHeading.modifier(HomeDriverProfileScrollBlur(height: blurHeight))
                }
                chart(plot).modifier(HomeDriverProfileScrollBlur(height: blurHeight))
                .contentShape(Rectangle())
                .modifier(HomeChartInspectionGesture(update: updateSelection(at:), finish: {
                    if selectedIndex != nil { scheduleHide() }
                }))
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chartWidth = $0 }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Évolution des points")
                .accessibilityValue(accessibleValue)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: select((selectedIndex ?? -1) + 1)
                    case .decrement: select((selectedIndex ?? points.count) - 1)
                    @unknown default: return
                    }
                    scheduleHide()
                }
                .overlay(alignment: .topTrailing) {
                    if let selectedIndex, points.indices.contains(selectedIndex) {
                        inspection(points[selectedIndex], total: showsCumulative ? plot.values[selectedIndex] : nil)
                            .padding(.trailing, axisWidth)
                            .modifier(HomeDriverProfileScrollBlur(height: blurHeight))
                            .transition(.opacity)
                    }
                }
            }
            .onChange(of: plot) { previous, next in animate(from: previous, to: next) }
            .task(id: motion?.began) {
                guard let began = motion?.began else { return }
                do { try await Task.sleep(for: .seconds(Motion.duration)) }
                catch { return }
                if motion?.began == began { motion = nil }
            }
            .task(id: hideAt) {
                guard let hideAt else { return }
                do { try await Task.sleep(for: .seconds(max(0, hideAt.timeIntervalSinceNow))) }
                catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    selectedIndex = nil
                }
            }
        }
    }

    private var chartHeading: some View {
        HStack(spacing: 8) {
            if showsTitle {
                Text(showsCumulative ? "Points cumulés" : "Points marqués")
                    .font(.subheadline.weight(.semibold))
            }
            Button {
                HomeHaptics.selection()
                cumulative.toggle()
            } label: {
                Label("Cumul", systemImage: "sum")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .foregroundStyle(showsCumulative ? Color.cyan : Color.primary)
                    .modifier(HomeGlass(radius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(showsCumulative ? .isSelected : [])
            .opacity(seasonYear == nil ? 0 : 1)
            .allowsHitTesting(seasonYear != nil)
            .accessibilityHidden(seasonYear == nil)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: seasonYear == nil)
        }
    }

    private func animate(from previous: Plot, to next: Plot) {
        if previous.year != next.year {
            selectedIndex = nil
            hideAt = nil
        }
        guard !reduceMotion, !previous.values.isEmpty, !next.values.isEmpty else {
            motion = nil
            return
        }
        let now = Date.now
        let vertices = motion?.vertices(at: now) ?? previous.vertices
        motion = Motion(from: previous, to: next, vertices: vertices, at: now)
    }

    private func chart(_ plot: Plot) -> some View {
        SwiftUI.TimelineView(.animation(paused: motion == nil)) { timeline in
            let date = motion == nil ? Date.now : timeline.date
            VStack(spacing: 0) {
                Canvas { context, size in
                    drawChart(in: context, size: size, plot: plot, date: date)
                }
                .frame(height: height)
                Canvas { context, size in
                    drawAxis(in: context, size: size, plot: plot, date: date)
                }
                .frame(height: 22)
                .clipped()
            }
            .accessibilityHidden(true)
        }
    }

    private var accessibleValue: Text {
        guard let selectedIndex, points.indices.contains(selectedIndex) else {
            return Text("\(points.count) résultats")
        }
        let point = points[selectedIndex]
        if showsCumulative {
            let total = points.prefix(selectedIndex + 1).reduce(0) { $0 + $1.points }
            return Text("\(point.event?.name ?? point.label), \(point.pointsLabel) points, \(total.formatted()) points cumulés, \(point.positionLabel)")
        }
        return Text("\(point.event?.name ?? point.label), \(point.pointsLabel) points, \(point.positionLabel)")
    }

    private func updateSelection(at x: CGFloat) {
        let width = max(1, chartWidth - axisWidth)
        let relativeX = min(1, max(0, x / width))
        select(Int(relativeX * CGFloat(points.count)))
    }

    private func select(_ index: Int) {
        guard !points.isEmpty else { return }
        hideAt = nil
        let index = min(points.count - 1, max(0, index))
        guard index != selectedIndex else { return }
        HomeHaptics.tick()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
            selectedIndex = index
        }
    }

    private func scheduleHide() {
        hideAt = .now.addingTimeInterval(2)
    }

    private func drawAxis(in context: GraphicsContext, size: CGSize, plot: Plot, date: Date) {
        if let motion, motion.from.year != motion.to.year {
            let progress = motion.progress(at: date)
            drawLabels(motion.from, in: context, size: size, progress: progress, outgoing: true)
            drawLabels(plot, in: context, size: size, progress: progress, outgoing: false)
        } else {
            drawLabels(plot, in: context, size: size, progress: 1, outgoing: false)
        }
    }

    private func drawLabels(_ plot: Plot, in context: GraphicsContext, size: CGSize,
                            progress: CGFloat, outgoing: Bool) {
        let pitch = max(1, size.width - axisWidth) / CGFloat(max(1, plot.labels.count))
        if plot.year == nil {
            let tickWidth = CGFloat(max(0, plot.labels.count - 1)) * pitch
            for tick in HomeProfileChartAxis.yearTicks(plot.labels, width: tickWidth, spacing: 30) {
                let text = context.resolve(Text(String(tick.year)).font(.system(size: 10)).foregroundColor(.secondary))
                let half = text.measure(in: size).width / 2
                let x = max(half, min(size.width - half, pitch / 2 + tick.fraction * tickWidth))
                drawAxisLabel(text, at: x, position: tick.fraction, in: context, height: size.height,
                              progress: progress, outgoing: outgoing)
            }
            return
        }
        let showsEveryFlag = fullWidth && plot.year != nil
        let labelStride = showsEveryFlag ? 1 : max(1, Int(ceil(14 / pitch)))
        let fontSize = min(14, max(9, pitch * 0.82))
        for (index, label) in plot.labels.enumerated() where index.isMultiple(of: labelStride) || index == plot.labels.count - 1 {
            if index != 0, index != plot.labels.count - 1,
               plot.labels.count - 1 - index < labelStride { continue }
            let text = showsEveryFlag
                ? HomeProfileChartAxis.flag(label, in: context, size: size, slotWidth: pitch)
                : context.resolve(Text(verbatim: label).font(.system(size: fontSize)).foregroundColor(.secondary))
            let half = text.measure(in: size).width / 2
            let x = max(half, min(size.width - half, (CGFloat(index) + 0.5) * pitch))
            drawAxisLabel(text, at: x, position: CGFloat(index) / CGFloat(max(1, plot.labels.count - 1)),
                          in: context, height: size.height, progress: progress, outgoing: outgoing)
        }
    }

    private func drawAxisLabel(_ text: GraphicsContext.ResolvedText, at x: CGFloat, position: CGFloat,
                               in context: GraphicsContext, height: CGFloat, progress: CGFloat, outgoing: Bool) {
        let delay = position * 0.44
        let local = min(1, max(0, (progress - delay) / 0.56))
        let phase = local * local * (3 - 2 * local)
        let offset = outgoing ? phase : phase - 1
        context.draw(text, at: CGPoint(x: x, y: height * (0.5 + offset)))
    }

    private func drawChart(in context: GraphicsContext, size: CGSize, plot: Plot, date: Date) {
        let width = max(1, size.width - axisWidth)
        let top: CGFloat = 9
        let bottom = size.height - 6
        let vertices = motion?.vertices(at: date) ?? plot.vertices
        let locations = vertices.map { vertex in
            CGPoint(x: vertex.x * width, y: bottom - vertex.y * (bottom - top))
        }
        if let motion, motion.from.ticks != plot.ticks {
            let progress = Double(motion.progress(at: date))
            var outgoing = context
            outgoing.opacity = 1 - progress
            drawGrid(motion.from.ticks, in: outgoing, width: width, top: top, bottom: bottom)
            var incoming = context
            incoming.opacity = progress
            drawGrid(plot.ticks, in: incoming, width: width, top: top, bottom: bottom)
        } else {
            drawGrid(plot.ticks, in: context, width: width, top: top, bottom: bottom)
        }

        let selectedRank = selectedIndex.flatMap { index -> CGFloat? in
            guard plot.values.indices.contains(index) else { return nil }
            if let motion, motion.destinationRanks.indices.contains(index) { return motion.destinationRanks[index] }
            return CGFloat(index) / CGFloat(max(1, plot.values.count - 1))
        }
        let selection = selectedRank.flatMap { rank in vertices.firstIndex { abs($0.rank - rank) < 0.000001 } }
        if let selection {
            let x = locations[selection].x
            let guide = Path { path in
                path.move(to: CGPoint(x: x, y: top))
                path.addLine(to: CGPoint(x: x, y: bottom))
            }
            context.stroke(guide, with: .color(.white.opacity(0.45)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        }

        for index in locations.indices.dropFirst() {
            let start = locations[index - 1]
            let end = locations[index]
            let line = Path { path in
                path.move(to: start)
                path.addLine(to: end)
            }
            let gradient = Gradient(colors: [vertices[index - 1].colour, vertices[index].colour])
            context.stroke(line, with: .linearGradient(gradient, startPoint: start, endPoint: end),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }

        let pitch = width / CGFloat(max(1, plot.values.count))
        for (index, point) in locations.enumerated() {
            let vertex = vertices[index]
            guard vertex.opacity > 0 else { continue }
            let radius: CGFloat = index == selection ? 4.5 : min(3, pitch * 0.22)
            let circle = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius,
                                               width: 2 * radius, height: 2 * radius))
            context.fill(circle, with: .color(vertex.colour.opacity(vertex.opacity)))
            if index == selection {
                context.stroke(circle, with: .color(.white), lineWidth: 1)
            }
        }
    }

    private func drawGrid(_ ticks: [Double], in context: GraphicsContext,
                          width: CGFloat, top: CGFloat, bottom: CGFloat) {
        let low = ticks.first ?? 0
        let range = (ticks.last ?? 1) - low
        for tick in ticks {
            let y = bottom - CGFloat((tick - low) / range) * (bottom - top)
            let line = Path { path in
                path.move(to: CGPoint(x: 0, y: y))
                path.addLine(to: CGPoint(x: width, y: y))
            }
            context.stroke(line, with: .color(.white.opacity(0.15)), lineWidth: 0.7)
            let text = tick.formatted(.number.precision(.fractionLength(0...2)))
            let label = HomeProfileChartAxis.fittedLabel(text, in: context, size: .init(width: width + axisWidth, height: bottom + 6),
                                                        fontSize: 9, maxWidth: axisWidth - (fullWidth ? 10 : 5),
                                                        monospaced: true)
            let labelX = fullWidth ? width + 4 : width + axisWidth - 2
            context.draw(label, at: CGPoint(x: labelX, y: y), anchor: fullWidth ? .leading : .trailing)
        }
    }

    @ViewBuilder
    private func inspection(_ point: Point, total: Double?) -> some View {
        if point.event != nil {
            Button {
                HomeHaptics.navigation()
                openEvent(point)
            } label: {
                inspectionLabel(point, total: total)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Ouvrir le détail du Grand Prix")
        } else {
            inspectionLabel(point, total: total)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func inspectionLabel(_ point: Point, total: Double?) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: point.event?.name ?? point.label)
                    .font(.caption.weight(.semibold))
                HStack(spacing: 6) {
                    if let event = point.event {
                        Text("Manche \(event.round)")
                    }
                    Text("\(point.pointsLabel) pts")
                    Text(verbatim: point.positionLabel)
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                if let total {
                    Text("\(total.formatted(.number.precision(.fractionLength(0...3)))) pts cumulés")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.cyan)
                }
            }
            if point.event != nil {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .modifier(HomeGlass(radius: 16))
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }
}

struct HomeDriverGrandPrixDetail: View {
    let event: HomeDriverArchive.GrandPrix
    let point: HomeDriverPointsChart.Point
    let archive: HomeDriverArchive
    let serverURL: URL

    let close: () -> Void
    @State private var analysis: [FormuliveHomeCircuit] = []
    @State private var circuitID: String?
    @State private var showsAnalysis = false
    @State private var entrance = HomeLapChartEntrance()
    @State private var replay: HomeLapReplayRequest?

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 12) {
                Button(action: close) {
                    Image(systemName: "chevron.left")
                        .frame(width: 44, height: 44)
                        .modifier(HomeGlass(radius: 22))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Retour au profil")
                Text(verbatim: event.name).font(.headline)
                Spacer()
            }
            .padding(.horizontal, 16)
            List {
                Section {
                    LabeledContent("Manche", value: event.round.formatted())
                    LabeledContent("Date", value: event.date)
                    LabeledContent("Points marqués", value: point.pointsLabel)
                    LabeledContent("Résultat", value: point.positionLabel)
                    if circuitID != nil {
                        Button("Ouvrir l’analyse du Grand Prix", systemImage: "chart.xyaxis.line") {
                            HomeHaptics.navigation()
                            showsAnalysis = true
                        }
                    }
                }
                if let entry = point.entry {
                    Section("Sessions") {
                        HomeDriverEventResults(entry: entry, archive: archive)
                    }
                }
            }
            .scrollContentBackground(.hidden)
        }
        .background { Color.black.ignoresSafeArea() }
        .task {
            guard event.year >= 2018 else { return }
            await loadCircuit()
        }
        .overlay {
            if showsAnalysis {
                ZStack {
                    Color.black.ignoresSafeArea()
                    FormuliveCircuitBrowser(season: .constant(event.year), lapChartEntrance: $entrance,
                                            seasons: [event.year], suppliedCircuits: analysis,
                                            serverURL: serverURL, initialCircuitID: circuitID,
                                            back: {
                                                showsAnalysis = false
                                                replay = nil
                                            }, onLapReplay: { replay = $0 },
                                            onListVisibilityChanged: { _ in })
                        .allowsHitTesting(replay == nil)
                        .accessibilityHidden(replay != nil)
                    if let replay {
                        HomeBestLapReplay(session: replay.session, serverURL: replay.serverURL,
                                          eventTitle: replay.eventTitle, rows: replay.results.replayRows,
                                          onClose: { self.replay = nil })
                    }
                }
                .preferredColorScheme(.dark)
            }
        }
    }

    private func loadCircuit() async {
        let cache = HomeCircuitCatalogCache.shared
        if let cached = await cache.read(season: event.year, serverURL: serverURL), selectCircuit(in: cached) {
            return
        }
        guard let loaded = try? await FormuliveFIACatalog.load(season: event.year, serverURL: serverURL),
              !Task.isCancelled else { return }
        if selectCircuit(in: loaded) {
            await cache.write(loaded, season: event.year, serverURL: serverURL)
        }
    }

    @discardableResult
    private func selectCircuit(in circuits: [FormuliveHomeCircuit]) -> Bool {
        let name = HomeDriverArchive.nameKey(event.name)
        let matchingNames = circuits.filter { HomeDriverArchive.nameKey($0.title) == name }
        let matchingRound = circuits.filter { circuit in
            circuit.information.contains { $0.id == "round" && Int($0.value) == event.round }
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withFullDate]
        let matchingDates = circuits.filter { circuit in
            guard let end = circuit.endsAt ?? circuit.startsAt else { return false }
            return formatter.string(from: end) == event.date
        }
        let match = [matchingNames, matchingDates, matchingRound].first { $0.count == 1 }?.first
        guard let match else { return false }
        circuitID = match.id
        analysis = circuits
        return true
    }
}

struct HomeDriverEventResults: View {
    let entry: HomeDriverArchive.Participation
    let archive: HomeDriverArchive

    var body: some View {
        ForEach(HomeDriverArchive.Participation.Session.allCases, id: \.self) { session in
            if let rows = entry.sessions[session], !rows.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(session.title).font(.subheadline.weight(.semibold))
                    ForEach(rows.indices, id: \.self) { index in
                        Text(verbatim: resultDescription(rows[index], session: session))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func resultDescription(_ row: HomeDriverArchive.Participation.Result,
                                   session: HomeDriverArchive.Participation.Session) -> String {
        var fields: [String] = []
        if let position = row.positionText { fields.append(Int(position) == nil ? position : "P\(position)") }
        if let number = row.driverNumber { fields.append("#\(number)") }
        if let constructor = row.constructorId, let team = archive.constructors[constructor] { fields.append(team) }
        if let entrants = row.entrantIds {
            fields.append(contentsOf: entrants.compactMap { archive.entrants[$0] })
        }
        if let grid = row.gridPositionText { fields.append("Grille \(grid)") }
        if let gained = row.positionsGained, gained != 0 { fields.append("\(gained.formatted(.number.sign(strategy: .always()))) places") }
        if let stop = row.stop { fields.append("Arrêt \(stop)") }
        if let lap = row.lap { fields.append("T\(lap)") }
        if let laps = row.laps { fields.append("\(laps) tours") }
        if let time = row.time { fields.append(time) }
        if let gap = row.gap { fields.append(gap) }
        if let time = row.q1 { fields.append("Q1 \(time)") }
        if let time = row.q2 { fields.append("Q2 \(time)") }
        if let time = row.q3 { fields.append("Q3 \(time)") }
        if session == .race || session == .sprint {
            fields.append("\((row.points ?? 0).formatted()) pts d’époque")
            if let modern = row.modernPoints {
                fields.append("\(modern.formatted(.number.precision(.fractionLength(0...2)))) pts 2026")
            }
        } else if let points = row.points {
            fields.append("\(points.formatted()) pts")
        }
        if row.polePosition == true { fields.append("Pole") }
        if row.fastestLap == true { fields.append("Meilleur tour") }
        if row.grandSlam == true { fields.append("Grand chelem") }
        if row.driverOfTheDay == true { fields.append("Pilote du jour") }
        if row.sharedCar == true { fields.append("Voiture partagée") }
        if let penalty = row.timePenalty { fields.append("Pénalité \(penalty)") }
        if let reason = row.reasonRetired { fields.append(reason) }
        return fields.joined(separator: " · ")
    }
}
