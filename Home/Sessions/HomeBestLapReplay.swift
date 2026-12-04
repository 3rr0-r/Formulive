import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

struct HomeBestLapReplay: View {
    typealias Archive = HomeSessionArchive

    let session: Archive.Session
    let serverURL: URL
    let eventTitle: String
    let rows: [Archive.Row]
    let onClose: () -> Void

    @Environment(\.appBottomMenuBottomSpace) private var menuBottomSpace
    @State private var traces: [Archive.Trace] = []
    @State private var comparisonClocks: [Int: CircuitComparisonClock]?
    @State private var circuitLaps: [CircuitLapComparison.Lap] = []
    @State private var timing: [Int: LapTiming] = [:]

    nonisolated private struct MiniSectorID: Hashable, Comparable {
        let sector: Int
        let index: Int

        static func < (lhs: Self, rhs: Self) -> Bool {
            (lhs.sector, lhs.index) < (rhs.sector, rhs.index)
        }
    }

    private struct Split {
        let duration: TimeInterval
        let completedAt: TimeInterval
    }

    private struct LapTiming {
        var miniSectors: [MiniSectorID: Split] = [:]
        var sectors: [Int: Split] = [:]
    }
    @State private var hidden: Set<Int> = []
    @State private var didApplyDefaultDrivers = false
    @State private var duel = false
    @State private var left: Int?
    @State private var right: Int?
    @State private var cursor: Double = -circuitComparisonLeadIn
    @State private var playbackAnchor: Date?
    @State private var playbackStartCursor: Double = -circuitComparisonLeadIn
    @State private var isLoading = true
    @State private var retry = 0
    @State private var showsDrivers = false

    private var availableTraces: [Archive.Trace] {
        guard let comparisonClocks else { return [] }
        return traces.filter { comparisonClocks[$0.id] != nil }
    }

    private var shown: [Archive.Trace] {
        availableTraces.filter { duel ? ($0.id == left || $0.id == right) : !hidden.contains($0.id) }
    }

    private var duration: Double { shown.map(\.duration).max() ?? 0 }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            map
        }
        .overlay(alignment: .top) {
            VStack(alignment: .leading, spacing: 7) {
                header
                if duel { duelPickers }
                if isLoading {
                    Label("Chargement des voitures…", systemImage: "car")
                        .font(.caption2)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .modifier(CircuitControlGlass(shape: Capsule()))
                } else if traces.isEmpty {
                    Button("GPS indisponible · Réessayer") {
                        HomeHaptics.selection()
                        retry += 1
                    }
                        .font(.caption2)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .modifier(CircuitControlGlass(shape: Capsule()))
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
        }
        .overlay(alignment: .bottomLeading) {
            if comparisonClocks != nil {
                VStack(alignment: .leading, spacing: 8) {
                    if duel, let left, let right,
                       let first = availableTraces.first(where: { $0.id == left }),
                       let second = availableTraces.first(where: { $0.id == right }) {
                        duelTelemetry(first, second)
                    }
                    if !duel, shown.isEmpty || availableTraces.count < rows.count {
                        Text(shown.isEmpty ? "Aucun pilote sélectionné."
                             : "\(rows.count - availableTraces.count) tour(s) indisponible(s) sur la carte.")
                            .font(.caption2)
                            .padding(.horizontal, 8).padding(.vertical, 4)
                            .modifier(CircuitControlGlass(shape: Capsule()))
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, (duel ? 56 : 68) + menuBottomSpace)
            }
        }
        .preferredColorScheme(.dark)
        .accessibilityHidden(showsDrivers)
        .overlay {
            if showsDrivers {
                HomeDriverMetricSheet(close: { showsDrivers = false }) { _, scrollDrag, atTop, dismissPanel in
                    driverFilters(close: dismissPanel)
                        .onScrollGeometryChange(for: Bool.self) { geometry in
                            geometry.contentOffset.y <= -geometry.contentInsets.top + 1
                        } action: { _, top in
                            atTop.wrappedValue = top
                        }
                        .simultaneousGesture(scrollDrag)
                }
                .transition(.identity)
            }
        }
        .task(id: retry) { await load() }
        .task(id: playbackAnchor) {
            guard let anchor = playbackAnchor else { return }
            let initial = playbackStartCursor
            while !Task.isCancelled, playbackAnchor == anchor {
                cursor = min(duration, initial + max(0, Date().timeIntervalSince(anchor)))
                if cursor >= duration {
                    playbackAnchor = nil
                    return
                }
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
            }
        }
        .onChange(of: duration) { _, maximum in
            if cursor > maximum { seek(maximum) }
        }
        .onDisappear { playbackAnchor = nil }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button {
                HomeHaptics.navigation()
                onClose()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .modifier(CircuitControlGlass(shape: Circle()))
            }
            .accessibilityLabel("Retour aux résultats")
            Label(session.sessionName, systemImage: "stopwatch")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 12).frame(height: 44)
                .modifier(CircuitControlGlass(shape: Capsule()))
            Spacer(minLength: 0)
            Button {
                HomeHaptics.selection()
                seek(-circuitComparisonLeadIn)
                duel.toggle()
            } label: {
                Text("1 vs 1").font(.caption.bold())
                    .padding(.horizontal, 12).frame(height: 44)
                    .modifier(CircuitControlGlass(shape: Capsule()))
                    .overlay { Capsule().strokeBorder(.white.opacity(duel ? 0.4 : 0), lineWidth: 1) }
            }
            .accessibilityAddTraits(duel ? .isSelected : [])
            .disabled(availableTraces.count < 2)
            Button {
                HomeHaptics.navigation()
                showsDrivers = true
            } label: {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 44, height: 44)
                    .modifier(CircuitControlGlass(shape: Circle()))
            }
            .accessibilityLabel("Filtrer les pilotes")
            .disabled(duel || availableTraces.isEmpty)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    private var duelPickers: some View {
        let availableIDs = Set(availableTraces.map(\.id))
        let rankedDrivers = rows.filter { availableIDs.contains($0.id) }
        return HStack(spacing: 8) {
            duelDriverMenu("Pilote 1", colour: .cyan, drivers: rankedDrivers,
                           selection: $left, excluding: right)
            Text("VS")
                .font(.caption2.weight(.heavy))
                .foregroundStyle(.white.opacity(0.65))
                .accessibilityHidden(true)
            duelDriverMenu("Pilote 2", colour: .orange, drivers: rankedDrivers,
                           selection: $right, excluding: left)
        }
    }

    private func duelDriverMenu(_ title: LocalizedStringKey, colour: Color, drivers: [Archive.Row],
                                selection: Binding<Int?>, excluding otherDriver: Int?) -> some View {
        let current = drivers.first { $0.id == selection.wrappedValue }
        let name = current?.name ?? "Choisir un pilote"
        return Menu {
            ForEach(drivers.filter { $0.id != otherDriver }) { driver in
                Button {
                    guard selection.wrappedValue != driver.id else { return }
                    HomeHaptics.selection()
                    selection.wrappedValue = driver.id
                } label: {
                    let name = driver.position.map { "P\($0) · \(driver.name)" } ?? driver.name
                    if driver.id == current?.id {
                        Label(name, systemImage: "checkmark")
                    } else {
                        Text(name)
                    }
                }
            }
        } label: {
            HStack(spacing: 8) {
                Capsule()
                    .fill(colour)
                    .frame(width: 3, height: 18)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(title)
                        if let position = current?.position {
                            Text("· P\(position)").monospacedDigit()
                        }
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.65))
                    Text(name)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.65))
            }
            .padding(.horizontal, 10)
            .frame(minHeight: 34)
            .foregroundStyle(.white)
            .contentShape(RoundedRectangle(cornerRadius: 13))
            .modifier(CircuitControlGlass(shape: RoundedRectangle(cornerRadius: 13)))
        }
        .menuOrder(.fixed)
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(name))
    }

    private func driverFilters(close: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Pilotes").font(.headline)
                Spacer()
                Button("Terminé") {
                    HomeHaptics.navigation()
                    close()
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
            List {
                Button("Afficher tous les pilotes") {
                    guard !hidden.isEmpty else { return }
                    HomeHaptics.selection()
                    hidden.removeAll()
                }
                ForEach(availableTraces) { trace in
                    Toggle(trace.driver.name, isOn: Binding(
                        get: { !hidden.contains(trace.id) },
                        set: { isShown in
                            guard isShown == hidden.contains(trace.id) else { return }
                            HomeHaptics.selection()
                            if isShown { hidden.remove(trace.id) } else { hidden.insert(trace.id) }
                        }
                    ))
                    .tint(tint(trace))
                }
            }
            .scrollContentBackground(.hidden)
        }
    }

    private var map: some View {
        let option = CircuitSessionOption(
            session_key: session.sessionKey, session_name: session.sessionName,
            circuit_short_name: session.circuitShortName, circuit_key: session.circuitKey,
            location: session.location, country_name: session.countryName, meeting_key: session.meetingKey,
            date_start: session.dateStart, date_end: session.dateEnd, is_cancelled: nil
        )
        let input = CircuitLapComparison(
            year: session.year ?? Int(session.dateStart.prefix(4)) ?? 0,
            eventTitle: eventTitle, archiveURL: serverURL, session: option, laps: circuitLaps,
            visibleDrivers: Set(shown.map(\.id)), duelOrder: duel ? [left, right].compactMap { $0 } : [],
            cursor: cursor, duration: duration,
            playbackAnchor: playbackAnchor, playbackStartCursor: playbackStartCursor,
            duelPanelVisible: duel && !shown.isEmpty,
            seek: seek, togglePlayback: togglePlayback,
            onReady: { clocks in
                comparisonClocks = clocks
                guard let clocks, !clocks.isEmpty else {
                    playbackAnchor = nil
                    return
                }
                let available = availableTraces
                if !didApplyDefaultDrivers {
                    hidden = Set(available.dropFirst(5).map(\.id))
                    didApplyDefaultDrivers = true
                }
                if let left, clocks[left] == nil { self.left = nil }
                if let right, clocks[right] == nil { self.right = nil }
                if left == nil { left = available.first(where: { $0.id != right })?.id }
                if right == nil { right = available.first(where: { $0.id != left })?.id }
                if available.count < 2 { duel = false }
                startPlayback(at: -circuitComparisonLeadIn)
            }
        )
        return CircuitView()
            .environment(\.circuitLapComparison, input)
    }

    private func duelTelemetry(_ first: Archive.Trace, _ second: Archive.Trace) -> some View {
        let firstTiming = timing[first.id] ?? LapTiming()
        let secondTiming = timing[second.id] ?? LapTiming()
        let miniSectors = Set(firstTiming.miniSectors.keys).union(secondTiming.miniSectors.keys).sorted()
        let firstReading = duelReading(first)
        let secondReading = duelReading(second)
        let firstIsFaster = first.duration <= second.duration
        let fastest = firstIsFaster ? first : second
        return VStack(spacing: 4) {
            HStack(spacing: 12) {
                duelDriverHeader(first, reading: firstReading, mirrored: false)
                duelDriverHeader(second, reading: secondReading, mirrored: true)
            }
            duelMetricRow("Rapport") {
                CircuitTelemetryGearWheel(gear: firstReading?.nGear, showsLabel: false).frame(width: 72)
            } right: {
                CircuitTelemetryGearWheel(gear: secondReading?.nGear, showsLabel: false).frame(width: 72)
            }
            duelMetricRow("Gaz") {
                duelThrottle(firstReading?.throttle, mirrored: false)
            } right: {
                duelThrottle(secondReading?.throttle, mirrored: true)
            }
            telemetryChart([first, second])
            HStack(spacing: 2) {
                if miniSectors.isEmpty {
                    Capsule().fill(.white.opacity(0.15))
                } else {
                    ForEach(miniSectors, id: \.self) { key in
                        Capsule().fill(splitColour(firstTiming.miniSectors[key], secondTiming.miniSectors[key]))
                    }
                }
            }
            .frame(height: 5)
            .accessibilityLabel("Mini-secteurs · cyan à gauche, orange à droite")
            HStack(spacing: 2) {
                ForEach(1...3, id: \.self) { sector in
                    let firstSplit = firstTiming.sectors[sector]
                    let secondSplit = secondTiming.sectors[sector]
                    let delta = sectorDelta(firstSplit, secondSplit, firstIsFaster: firstIsFaster)
                    VStack(spacing: 2) {
                        Text(delta ?? "—")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(delta == nil ? .secondary : tint(fastest))
                        Capsule().fill(splitColour(firstSplit, secondSplit)).frame(height: 5)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Secteur \(sector), \(fastest.driver.name), \(delta ?? "delta indisponible")")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .modifier(CircuitControlGlass(shape: RoundedRectangle(cornerRadius: 18)))
    }

    private func duelReading(_ trace: Archive.Trace) -> Archive.Telemetry? {
        guard cursor <= trace.duration,
              let gpsTime = comparisonClocks?[trace.id]?.gpsTime(forReplay: cursor) else { return nil }
        return trace.telemetry(at: gpsTime)
    }

    private func duelDriverHeader(_ trace: Archive.Trace, reading: Archive.Telemetry?,
                                  mirrored: Bool) -> some View {
        let speed = reading?.speed.flatMap { $0.isFinite ? "\(Int($0)) km/h" : nil } ?? "— km/h"
        let reading = Text(speed).foregroundStyle(.secondary)
        let finishTime = Text(Archive.formatted(trace.duration))
        return VStack(alignment: mirrored ? .trailing : .leading, spacing: 1) {
            Text(trace.driver.name).font(.caption.bold()).foregroundStyle(tint(trace))
                .lineLimit(1).minimumScaleFactor(0.75)
            HStack(spacing: 6) {
                if mirrored, cursor >= trace.duration { finishTime }
                reading
                if !mirrored, cursor >= trace.duration { finishTime }
            }
            .font(.caption2.monospacedDigit())
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: mirrored ? .trailing : .leading)
    }

    private func duelMetricRow<Left: View, Right: View>(
        _ label: String, @ViewBuilder left: () -> Left, @ViewBuilder right: () -> Right
    ) -> some View {
        HStack(spacing: 6) {
            left().frame(maxWidth: .infinity)
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 44)
            right().frame(maxWidth: .infinity)
        }
    }

    private func duelThrottle(_ value: Double?, mirrored: Bool) -> some View {
        let throttle = value.flatMap { $0.isFinite ? min(100, max(0, $0)) : nil }
        let percentage = Text(throttle.map { "\(Int($0.rounded())) %" } ?? "—")
            .font(.caption2.monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .frame(width: 40, alignment: mirrored ? .trailing : .leading)
        return HStack(spacing: 5) {
            if !mirrored { percentage }
            ProgressView(value: throttle ?? 0, total: 100)
                .tint(.green)
                .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                .opacity(throttle == nil ? 0.25 : 1)
                .accessibilityLabel("Gaz")
            if mirrored { percentage }
        }
    }

    private func telemetryChart(_ active: [Archive.Trace]) -> some View {
        let finished = duration > 0 && cursor >= duration
        let windowStart = cursor - 10
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Vitesse · km/h").font(.caption2.bold())
                Spacer()
                Text(finished ? "Tour complet" : "10 s")
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            DuelChartExpansion(amount: finished ? 1 : 0) { amount in
                let start = windowStart * (1 - amount)
                let end = (windowStart + 10) * (1 - amount) + duration * amount
                duelSpeedPlot(active, start: start, end: end)
            }
            .animation(.easeInOut(duration: 0.42), value: finished)
            .frame(height: 52)
            .accessibilityLabel(finished ? "Vitesse des deux pilotes sur le tour complet"
                                         : "Vitesse des deux pilotes sur les dix dernières secondes")
        }
    }

    private struct DuelChartExpansion<Content: View>: View, Animatable {
        var amount: Double
        @ViewBuilder var content: (Double) -> Content

        var animatableData: Double {
            get { amount }
            set { amount = newValue }
        }

        var body: some View { content(amount) }
    }

    private func duelSpeedPlot(_ active: [Archive.Trace], start: Double, end: Double) -> some View {
        Canvas { context, size in
            let plot = CGRect(x: 28, y: 5, width: size.width - 29, height: size.height - 10)
            let span = end - start
            guard plot.width > 0, plot.height > 0, span > 0 else { return }

            func y(_ speed: Double) -> CGFloat {
                plot.maxY - plot.height * (speed / 400)
            }
            func x(_ time: Double) -> CGFloat {
                plot.minX + plot.width * (time - start) / span
            }

            for speed in stride(from: 0, through: 400, by: 100) {
                let level = y(Double(speed))
                let label: Text = Text(verbatim: String(speed)).font(.system(size: 8, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.65))
                context.draw(context.resolve(label), at: CGPoint(x: plot.minX - 4, y: level), anchor: .trailing)
                var line = Path()
                line.move(to: CGPoint(x: plot.minX, y: level))
                line.addLine(to: CGPoint(x: plot.maxX, y: level))
                context.stroke(line, with: .color(.white.opacity(0.16)), lineWidth: 1)
            }

            var chart = context
            chart.clip(to: Path(plot))
            for trace in active {
                guard let clock = comparisonClocks?[trace.id] else { continue }
                var path = Path()
                var previous: TimeInterval?
                let earliestTime = max(start - 1, -circuitComparisonLeadIn)
                let latestTime = min(cursor, trace.duration)
                for sample in trace.telemetry {
                    let time = clock.replayTime(forGPS: sample.time)
                    if time < earliestTime { continue }
                    if time > latestTime { break }
                    guard let speed = sample.value.speed, speed.isFinite else { previous = nil; continue }
                    let point = CGPoint(x: x(time), y: y(speed))
                    if let previous, time - previous < 1 { path.addLine(to: point) }
                    else { path.move(to: point) }
                    previous = time
                }
                chart.stroke(path, with: .color(tint(trace)), lineWidth: 1.5)
            }
        }
    }

    private func sectorDelta(_ first: Split?, _ second: Split?, firstIsFaster: Bool) -> String? {
        guard let first, let second, cursor >= max(first.completedAt, second.completedAt) else { return nil }
        let delta = firstIsFaster ? first.duration - second.duration : second.duration - first.duration
        if abs(delta) < 0.0005 { return "0.000 s" }
        return String(format: "%+.3f s", delta)
    }

    private func splitColour(_ first: Split?, _ second: Split?) -> Color {
        guard let first, let second, cursor >= max(first.completedAt, second.completedAt),
              abs(first.duration - second.duration) >= 0.001 else { return .white.opacity(0.15) }
        return first.duration < second.duration ? .cyan : .orange
    }

    private func tint(_ trace: Archive.Trace) -> Color {
        if duel { return trace.id == left ? .cyan : .orange }
        let text = trace.driver.teamColour?.trimmingCharacters(in: CharacterSet(charactersIn: "#")) ?? ""
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return .cyan }
        return Color(red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255,
                     blue: Double(value & 255) / 255)
    }

    private func startPlayback(at time: Double) {
        cursor = time
        playbackStartCursor = time
        playbackAnchor = Date()
    }

    private func togglePlayback() {
        HomeHaptics.selection()
        if let anchor = playbackAnchor {
            seek(playbackStartCursor + max(0, Date().timeIntervalSince(anchor)))
        } else {
            startPlayback(at: cursor >= duration ? -circuitComparisonLeadIn : cursor)
        }
    }

    private func seek(_ seconds: Double) {
        playbackAnchor = nil
        cursor = min(duration, max(-circuitComparisonLeadIn, seconds))
    }

    private func load() async {
        isLoading = true
        playbackAnchor = nil
        comparisonClocks = nil
        let archivedSession = session
        let server = serverURL
        async let miniSectors = Archive.segments(for: archivedSession, serverURL: server)
        var loaded: [Archive.Trace] = []
        for offset in stride(from: 0, to: rows.count, by: 4) {
            guard !Task.isCancelled else { return }
            let batch = rows[offset..<min(rows.count, offset + 4)]
            await withTaskGroup(of: Archive.Trace?.self) { group in
                for row in batch {
                    group.addTask { try? await Archive.trace(for: row, session: archivedSession, serverURL: server) }
                }
                for await trace in group {
                    if let trace { loaded.append(trace) }
                }
            }
        }
        guard !Task.isCancelled else { return }
        traces = loaded.sorted { $0.duration == $1.duration ? $0.id < $1.id : $0.duration < $1.duration }
        circuitLaps = traces.map { trace in
            CircuitLapComparison.Lap(driver: trace.id, code: trace.driver.code, colour: trace.driver.teamColour,
                duration: trace.duration, sectors: [trace.driver.best?.durationSector1, trace.driver.best?.durationSector2,
                                                     trace.driver.best?.durationSector3],
                speedSamples: trace.telemetry.compactMap { sample in
                    sample.value.speed.map { CircuitComparisonSpeedSample(time: sample.time, kilometresPerHour: $0) }
                }, rawSamples: trace.positions.map {
                    CircuitLocationSample(time: $0.time, x: Double($0.value.x), y: Double($0.value.y))
                })
        }
        left = traces.first?.id
        right = traces.dropFirst().first?.id
        isLoading = false

        let segments = await miniSectors
        guard !Task.isCancelled else { return }
        var timingByDriver: [Int: LapTiming] = [:]
        let byDriver = Dictionary(grouping: segments, by: \.driverNumber)
        for trace in loaded {
            guard let lap = trace.driver.best, let start = lap.dateStart.flatMap(Archive.date) else { continue }
            let events = (byDriver[trace.id] ?? []).filter { $0.lapNumber == lap.lapNumber }
            timingByDriver[trace.id] = Self.lapTiming(lap: lap, start: start, events: events)
        }
        timing = timingByDriver
    }

    private static func lapTiming(lap: Archive.Lap, start: Date, events: [Archive.Segment]) -> LapTiming {
        let official = [lap.durationSector1, lap.durationSector2, lap.durationSector3]
        var timing = LapTiming()
        var sectorStarts: [Int: TimeInterval] = [1: 0]
        for sector in 1...3 {
            let event = events.filter { $0.kind == "sector" && $0.sectorNumber == sector }
                .max(by: { $0.date < $1.date })
            guard let duration = official[sector - 1] ?? event?.sectorDuration,
                  duration.isFinite, duration > 0 else { continue }
            if let sectorStart = sectorStarts[sector] {
                let end = sectorStart + duration
                timing.sectors[sector] = Split(duration: duration, completedAt: min(end, lap.lapDuration ?? end))
                sectorStarts[sector + 1] = end
            } else if let event, let date = Archive.date(event.date) {
                let end = date.timeIntervalSince(start)
                guard end >= duration else { continue }
                timing.sectors[sector] = Split(duration: duration, completedAt: min(end, lap.lapDuration ?? end))
                sectorStarts[sector] = end - duration
                sectorStarts[sector + 1] = end
            }
        }

        var completions: [MiniSectorID: TimeInterval] = [:]
        for event in events where event.kind == "segment" && [2048, 2049, 2051].contains(event.status ?? 0) {
            guard let sector = event.sectorNumber, let index = event.segmentIndex,
                  let date = Archive.date(event.date) else { continue }
            let key = MiniSectorID(sector: sector, index: index)
            let time = date.timeIntervalSince(start)
            guard time > 0, time <= (lap.lapDuration ?? .infinity) + 0.8 else { continue }
            completions[key] = min(completions[key] ?? .infinity, time)
        }
        for (id, end) in completions {
            let begin = id.index == 0 ? sectorStarts[id.sector]
                : completions[MiniSectorID(sector: id.sector, index: id.index - 1)]
            guard let begin, end > begin else { continue }
            timing.miniSectors[id] = Split(duration: end - begin, completedAt: min(end, lap.lapDuration ?? end))
        }
        return timing
    }
}
