import SwiftUI
import Foundation
import Combine

nonisolated struct CircuitPitDetailWire: Decodable, Sendable, Equatable {
    let driver_number: Int
    let date: String
    let kind: String
    let retired: Bool?
    let speed: Double?
    let compound: String?
    let tyre_age: Double?
    let stint_number: Int?
    let is_new: Bool?
    let in_pit: Bool?
    let initial: Bool?
    let lap_number: Int?
    let stop_duration: Double?
    let lane_duration: Double?
    let event_date: String?
}

extension CircuitPitDetailWire {
    /// Le direct n'envoie pas les états entrée / sortie des stands : on les déduit de la table `pit`
    /// (date = entrée, durée = temps passé dans la voie). Sans durée, la voiture n'y est que si l'entrée est récente.
    nonisolated static func liveStatus(from pits: [CircuitPitWire], edge: Date) -> [CircuitPitDetailWire] {
        func status(_ row: CircuitPitWire, _ date: String, inPit: Bool) -> CircuitPitDetailWire {
            .init(driver_number: row.driver_number, date: date, kind: "status", retired: nil, speed: nil,
                  compound: nil, tyre_age: nil, stint_number: nil, is_new: nil, in_pit: inPit, initial: false,
                  lap_number: row.lap_number, stop_duration: nil, lane_duration: nil, event_date: nil)
        }
        return pits.flatMap { row -> [CircuitPitDetailWire] in
            guard let entry = AppISO8601.parse(row.date) else { return [] }
            guard let lane = row.lane_duration ?? row.pit_duration, lane > 0, lane.isFinite else {
                return edge.timeIntervalSince(entry) <= 120 ? [status(row, row.date, inPit: true)] : []
            }
            let exit = Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(entry.addingTimeInterval(lane))
            return [status(row, row.date, inPit: true), status(row, exit, inPit: false)]
        }
    }
}

nonisolated struct CircuitPitVisit: Identifiable {
    struct Report {
        let available: Double
        let stop: Double?
        let lane: Double?
    }
    let driver: Int
    let began: Double
    let entry: Double?
    let lap: Int?
    var exit: Double?
    var retired = false
    var reports: [Report] = []
    var id: String { "\(driver)|\(began)" }
}

nonisolated struct CircuitPitDetailSnapshot: Identifiable {
    let id: String
    let driver: Int
    let lane: Double?
    let stop: Double?
    let estimated: Bool
    let finished: Bool
    let delta: Double?
    var progress: Double? = nil
    var stopProgress: Double? = nil
    var compound: String? = nil
}

nonisolated struct CircuitPitHistoryEntry: Identifiable {
    let snapshot: CircuitPitDetailSnapshot
    let lap: Int?
    let exit: Double
    var id: String { snapshot.id }
    var average: Double? { snapshot.stop.flatMap { stop in snapshot.delta.map { stop - $0 } } }
}

@MainActor
final class CircuitPitDetailsStore: ObservableObject {
    @Published private(set) var visits: [CircuitPitVisit] = []
    @Published var message: String?
    private var status: [Int: [(time: Double, retired: Bool)]] = [:]
    private var speeds: [Int: [(time: Double, speed: Double)]] = [:]
    private var tyres: [Int: [(time: Double, row: CircuitPitDetailWire)]] = [:]
    private var identity = ""
    private var lastRows: [CircuitPitDetailWire] = []

    func configure(_ key: String) {
        guard identity != key else { return }
        identity = key; invalidate(); message = "Loading pit lane…"
    }

    func invalidate() { lastRows = []; visits = []; status = [:]; speeds = [:]; tyres = [:] }

    func ingest(_ rows: [CircuitPitDetailWire]) {
        guard rows != lastRows else { return }
        lastRows = rows
        func time(_ text: String) -> Double? { AppISO8601.parse(text)?.timeIntervalSince1970 }
        let events = rows.compactMap { row -> (CircuitPitDetailWire, Double)? in
            time(row.date).map { (row, $0) }
        }.sorted { $0.1 < $1.1 }
        status = [:]; speeds = [:]; tyres = [:]
        for (row, date) in events {
            if let retired = row.retired { status[row.driver_number, default: []].append((date, retired)) }
            if row.kind == "speed", let speed = row.speed, speed.isFinite, speed >= 0 {
                speeds[row.driver_number, default: []].append((date, speed))
            }
            if row.kind == "tyre", row.compound != nil {
                tyres[row.driver_number, default: []].append((date, row))
            }
        }
        var result: [CircuitPitVisit] = []
        var open: [Int: Int] = [:]
        for (row, date) in events where row.kind == "status" {
            if row.retired == true {
                if let index = open.removeValue(forKey: row.driver_number) {
                    result[index].exit = date; result[index].retired = true
                }
                continue
            }
            if row.in_pit == true {
                guard open[row.driver_number] == nil else { continue }
                open[row.driver_number] = result.count
                result.append(CircuitPitVisit(driver: row.driver_number, began: date,
                    entry: row.initial == true ? nil : date, lap: row.lap_number))
            } else if row.in_pit == false, let index = open.removeValue(forKey: row.driver_number) {
                result[index].exit = date
            }
        }
        for (row, date) in events where row.kind == "report" {
            let eventTime = row.event_date.flatMap(time)
            let candidates = result.indices.filter { i in
                let visit = result[i]
                guard visit.driver == row.driver_number, visit.began <= date else { return false }
                if let lap = row.lap_number, let visitLap = visit.lap, lap == visitLap { return true }
                if let eventTime { return eventTime >= visit.began && eventTime <= (visit.exit ?? date) + 2 }
                return false
            }
            // A late report is never assigned to an unrelated later stop.
            guard let index = candidates.last else { continue }
            result[index].reports.append(.init(available: date,
                stop: row.stop_duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil },
                lane: row.lane_duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }))
        }
        visits = result
    }

    func snapshot(driver: Int, at cursor: Double, telemetry: [CircuitTelemetryEvent]) -> CircuitPitDetailSnapshot? {
        guard status[driver]?.last(where: { $0.time <= cursor })?.retired != true else { return nil }
        guard let visit = visits.last(where: {
            $0.driver == driver && $0.began <= cursor && ($0.exit == nil || $0.exit! > cursor)
        }) else { return nil }
        return snapshot(visit: visit, at: cursor, telemetry: telemetry)
    }

    func completedStops(at cursor: Double, telemetry: [Int: [CircuitTelemetryEvent]]) -> [CircuitPitHistoryEntry] {
        visits.compactMap { visit -> CircuitPitHistoryEntry? in
            guard let exit = visit.exit, exit <= cursor, visit.entry != nil, !visit.retired else { return nil }
            let value = snapshot(visit: visit, at: cursor, telemetry: telemetry[visit.driver] ?? [])
            return CircuitPitHistoryEntry(snapshot: value, lap: visit.lap, exit: exit)
        }.sorted { $0.exit > $1.exit }
    }

    private func snapshot(visit: CircuitPitVisit, at cursor: Double,
                          telemetry: [CircuitTelemetryEvent]) -> CircuitPitDetailSnapshot {
        let driver = visit.driver
        let measurementEnd = min(cursor, visit.exit ?? cursor)
        let reports = visit.reports.filter { $0.available <= cursor }
        let official = reports.last(where: { $0.stop != nil })?.stop
        let estimate = estimatedStop(visit: visit, telemetry: telemetry, cursor: measurementEnd)
        let stop = official ?? estimate.duration
        let finished = official != nil || estimate.finished || (visit.exit.map { $0 <= cursor } ?? false)
        let previous = visits.filter {
            $0.driver == driver && $0.id != visit.id && $0.exit != nil && $0.exit! <= visit.began
                && $0.entry != nil && !$0.retired
        }.compactMap { previous in
            previous.reports.last(where: { $0.available <= cursor && $0.stop != nil })?.stop
        }
        let average = previous.isEmpty ? nil : previous.reduce(0, +) / Double(previous.count)
        var snapshot = CircuitPitDetailSnapshot(id: visit.id, driver: driver,
            lane: (visit.exit != nil && visit.exit! <= cursor ? reports.last(where: { $0.lane != nil })?.lane : nil)
                ?? visit.entry.map { max(0, measurementEnd - $0) }, stop: stop,
            estimated: official == nil && stop != nil, finished: finished,
            delta: finished ? stop.flatMap { value in average.map { value - $0 } } : nil)
        let tyreHistory = tyres[driver] ?? []
        let before = tyreHistory.last(where: { $0.time < visit.began })?.row
        let fitted = tyreHistory.last { event in
            guard event.time >= visit.began && event.time <= measurementEnd else { return false }
            guard let before else { return true }
            let row = event.row
            return row.compound != before.compound
                || (row.stint_number != nil && row.stint_number != before.stint_number)
                || (row.tyre_age != nil && before.tyre_age != nil && row.tyre_age! < before.tyre_age!)
                || (row.is_new == true && before.is_new != true)
        }?.row.compound
        snapshot.compound = fitted.map { value in
            switch value.uppercased() {
            case "SOFT": return "S"
            case "MEDIUM": return "M"
            case "HARD": return "H"
            case "INTERMEDIATE": return "I"
            case "WET": return "W"
            default: return value
            }
        }
        return snapshot
    }

    func stopSampleTime(driver: Int, visitID: String, at cursor: Double) -> Double? {
        guard let visit = visits.last(where: { $0.id == visitID }), let entry = visit.entry else { return nil }
        return speeds[driver]?.first(where: { $0.time >= entry && $0.time <= cursor && $0.speed == 0 })?.time
    }

    private func estimatedStop(visit: CircuitPitVisit, telemetry: [CircuitTelemetryEvent], cursor: Double)
        -> (duration: Double?, finished: Bool) {
        guard let entry = visit.entry else { return (nil, false) }
        let history = speeds[visit.driver] ?? []
        // Prefer the complete timestamped history; telemetry remains a fallback
        // when the optional speed stream is absent on the server.
        let rows: [(time: Double, speed: Double)] = history.isEmpty
            ? telemetry.compactMap { row in row.speed.map { (row.time, Double($0)) } }
            : history
        var start: Double?, lastZero: Double?, longest: Double?
        var finished = false
        for row in rows where row.time >= entry {
            if row.time > cursor { break }
            if row.speed == 0 {
                if start == nil { start = row.time }
                lastZero = row.time
            } else if let began = start, let end = lastZero {
                let duration = max(0, end - began)
                // Un seul échantillon à l'arrêt (flux direct, ~2 s) ne mesure rien : pas de « 0,0 s ».
                if duration > 0, duration >= (longest ?? -1) { longest = duration }
                finished = true
                start = nil; lastZero = nil
            }
        }
        if let began = start, let end = lastZero {
            // Advance between received zero-speed samples, but never keep
            // counting indefinitely through a telemetry outage. The first
            // subsequent moving sample freezes the first/last-zero estimate.
            let displayEnd = visit.exit.map { $0 <= cursor } == true ? end : min(cursor, end + 0.35)
            let duration = max(0, displayEnd - began)
            if duration >= (longest ?? -1) { return (duration, false) }
        }
        return (longest, finished)
    }

}

private func circuitPitSeconds(_ value: Double?, estimated: Bool = false) -> String {
    value.map { (estimated ? "~" : "") + String(format: "%.1f s", $0) } ?? "—"
}

private func circuitPitStopColour(_ seconds: Double?) -> Color {
    guard let seconds else { return .white }
    let green = (0.2, 0.9, 0.4), yellow = (1.0, 0.85, 0.1), red = (1.0, 0.2, 0.2)
    let a: (Double, Double, Double), b: (Double, Double, Double), t: Double
    if seconds < 2.5 {
        a = green; b = yellow; t = min(1, max(0, (seconds - 2.2) / 0.3))
    } else {
        a = yellow; b = red; t = min(1, max(0, (seconds - 3) / 0.3))
    }
    return Color(red: a.0 + (b.0 - a.0) * t, green: a.1 + (b.1 - a.1) * t, blue: a.2 + (b.2 - a.2) * t)
}

struct CircuitPitStopReadout: View {
    let snapshot: CircuitPitDetailSnapshot
    var compact = false
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(verbatim: CircuitL10n.text("In pit")).font(.system(size: 14, weight: .bold))
                Spacer(minLength: 0)
                if let compound = snapshot.compound { CircuitCompoundBadge(compound: compound, size: 14) }
            }
            HStack(spacing: 4) {
                Text(verbatim: CircuitL10n.text("Pit lane")).foregroundStyle(.white.opacity(0.65))
                Spacer(minLength: 0)
                Text(verbatim: circuitPitSeconds(snapshot.lane)).font(.system(size: 14, weight: .semibold)).monospacedDigit()
            }
            HStack(spacing: 4) {
                Text(verbatim: CircuitL10n.text("Pit stop")).foregroundStyle(.white.opacity(0.65))
                Spacer(minLength: 0)
                Text(verbatim: circuitPitSeconds(snapshot.stop, estimated: snapshot.estimated))
                    .font(.system(size: 14, weight: .semibold)).monospacedDigit()
                    .contentTransition(.identity)
                    .animation(.linear(duration: 0.2)) { text in
                        text.foregroundStyle(circuitPitStopColour(snapshot.stop))
                    }
            }
            if snapshot.finished, let delta = snapshot.delta {
                Text(verbatim: String(format: "%+.2f s", delta) + " · " + CircuitL10n.text("Average"))
                    .font(.system(size: 10)).foregroundStyle(delta <= 0 ? Color.green : Color.orange)
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.85)
        .frame(width: compact ? 120 : nil, height: compact ? 88 : nil, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}

private struct CircuitPitLaneCard: View {
    let snapshot: CircuitPitDetailSnapshot
    let name: String
    let colour: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(Color(uiColor: UIColor(hex: colour))).frame(width: 6, height: 6)
                Text(verbatim: "#\(snapshot.driver) " + name)
                    .font(.system(size: 14, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                if let compound = snapshot.compound { CircuitCompoundBadge(compound: compound, size: 15) }
            }
            GeometryReader { geometry in
                let width = geometry.size.width
                let stopX = min(max(42, width * CGFloat(snapshot.stopProgress ?? 0.5)), max(42, width - 96))
                ZStack(alignment: .topLeading) {
                    Capsule().fill(.white.opacity(0.16)).frame(height: 4)
                    if let progress = snapshot.progress {
                        Capsule().fill(.white.opacity(0.8)).frame(width: max(0, width * CGFloat(progress)), height: 4)
                        Circle().fill(.white).frame(width: 7, height: 7)
                            .offset(x: max(0, width * CGFloat(progress) - 3.5), y: -1.5)
                    }
                    if snapshot.stop != nil {
                        Text(verbatim: circuitPitSeconds(snapshot.stop, estimated: snapshot.estimated))
                            .contentTransition(.identity)
                            .animation(.linear(duration: 0.2)) { text in
                                text.foregroundStyle(circuitPitStopColour(snapshot.stop))
                            }
                            .position(x: stopX, y: 20)
                    }
                    Text(verbatim: circuitPitSeconds(snapshot.lane))
                        .frame(width: 80, alignment: .trailing).position(x: width - 40, y: 20)
                }
                .font(.system(size: 14, weight: .semibold, design: .monospaced))
            }.frame(height: 32)
        }
        .padding(12).modifier(CircuitFactsCellGlass(radius: 18))
        .accessibilityElement(children: .combine)
    }
}

private struct CircuitPitHistoryCard: View {
    let entry: CircuitPitHistoryEntry
    let name: String
    let colour: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle().fill(Color(uiColor: UIColor(hex: colour))).frame(width: 6, height: 6)
                Text(verbatim: "#\(entry.snapshot.driver) " + name)
                    .font(.system(size: 13, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 2)
                if let lap = entry.lap {
                    Text(verbatim: CircuitL10n.text("Lap") + " \(lap)")
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.55))
                }
                if let compound = entry.snapshot.compound { CircuitCompoundBadge(compound: compound, size: 14) }
            }
            HStack(spacing: 8) {
                Text(verbatim: circuitPitSeconds(entry.snapshot.stop, estimated: entry.snapshot.estimated))
                    .font(.system(size: 16, weight: .semibold, design: .monospaced))
                    .foregroundStyle(circuitPitStopColour(entry.snapshot.stop))
                Spacer(minLength: 0)
                Text(verbatim: CircuitL10n.text("Pit lane") + " " + circuitPitSeconds(entry.snapshot.lane))
                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            }
            HStack(spacing: 8) {
                Text(verbatim: CircuitL10n.text("Average") + " " + circuitPitSeconds(entry.average))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 0)
                if let delta = entry.snapshot.delta {
                    Text(verbatim: (delta > 0 ? CircuitL10n.text("Time lost") + " " : "Δ ")
                        + String(format: "%+.2f s", delta))
                        .foregroundStyle(delta > 0 ? Color.orange : Color.green)
                }
            }.font(.system(size: 11, weight: .medium)).monospacedDigit()
        }
        .contentTransition(.identity)
        .padding(12).modifier(CircuitFactsCellGlass(radius: 18))
        .accessibilityElement(children: .combine)
    }
}

nonisolated struct CircuitPitContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct CircuitPitLaneContent: View {
    let snapshots: [CircuitPitDetailSnapshot]
    let names: [Int: String]
    let colours: [Int: String]
    let message: String?
    let history: [CircuitPitHistoryEntry]
    let showsHistory: Bool
    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if showsHistory {
                    if history.isEmpty {
                        emptyState(CircuitL10n.text("No completed pit stops."))
                    }
                    ForEach(history) { entry in
                        CircuitPitHistoryCard(entry: entry, name: names[entry.snapshot.driver] ?? "",
                            colour: colours[entry.snapshot.driver] ?? "FFFFFF")
                    }
                } else if snapshots.isEmpty {
                    emptyState(CircuitL10n.text(message ?? "No drivers in the pit lane."))
                }
                ForEach(showsHistory ? [] : snapshots) { snapshot in
                    CircuitPitLaneCard(snapshot: snapshot, name: names[snapshot.driver] ?? "",
                        colour: colours[snapshot.driver] ?? "FFFFFF")
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 8)
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: CircuitPitContentHeightKey.self, value: geometry.size.height)
                }
            }
        }.appScrollHaptics(axis: .vertical)
        .id(showsHistory)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scrollBounceBehavior(.basedOnSize)
        .foregroundStyle(.white).preferredColorScheme(.dark)
        .animation(.easeInOut(duration: 0.25), value: snapshots.map(\.id))
    }

    private func emptyState(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: showsHistory ? "clock.arrow.circlepath" : "checkmark.circle")
                .font(.system(size: 19, weight: .regular)).foregroundStyle(.white.opacity(0.5))
            Text(verbatim: text).font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.65)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 10)
    }
}

extension CircuitView {
    var pitDetailsFeedID: String {
        "\(selectedCircuitSessionKey ?? -1)|\(String(describing: playbackRequestScope?.id))|\(isCircuitPageVisible)|\(scenePhase)|\(isCircuitTransitioning)|\(liveStatus?.session ?? -1)"
    }
    func runPitDetailsFeed() async {
        let identity = "\(selectedCircuitSessionKey ?? -1)|\(String(describing: playbackRequestScope?.id))"
        pitDetails.configure(identity)
        guard isCircuitPageVisible, scenePhase != .background, !isCircuitTransitioning,
              let session = selectedCircuitSession, let scope = playbackRequestScope,
              liveStatus?.session != session.id else { return } // en direct : alimenté par le flux
        while !Task.isCancelled {
            do {
                let url = try CircuitLocalURL.make(base: CircuitLiveTimingConfig.baseURL, endpoint: "pit_detail",
                    filters: [URLQueryItem(name: "session_key", value: String(session.id))])
                let rows = try await CircuitLocalHTTP.shared.archivePitDetails([CircuitPitDetailWire].self,
                    url: url, network: scope.network)
                try Task.checkCancellation()
                guard selectedCircuitSessionKey == session.id, playbackRequestScope?.id == scope.id else { return }
                if let rows {
                    pitDetails.ingest(rows); pitDetails.message = nil
                    if !selectedSessionIsLive { return }
                } else {
                    pitDetails.invalidate()
                    pitDetails.message = "Pit lane data unavailable."
                }
            } catch {
                if Task.isCancelled { return }
                pitDetails.invalidate()
                pitDetails.message = "Pit lane data unavailable."
                if CIRCUIT_DEBUG_PERFORMANCE_LOGS { appLog("[CircuitPit] session=\(session.id) \(error)") }
            }
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
        }
    }
    var pitTelemetryFeedID: String { pitDetailsFeedID + "|\(isPitLanePresented)" }
    func runPitTelemetryFeed() async {
        guard isPitLanePresented, isCircuitPageVisible, scenePhase != .background,
              let session = selectedCircuitSession, let scope = playbackRequestScope else { return }
        let service = CircuitFollowTimingService(network: scope.network)
        var loaded: Set<String> = []
        var attempts: [Int: Date] = [:]
        while !Task.isCancelled {
            // Au bord du direct le flux porte déjà la télémétrie ; seules les minutes revues sont demandées.
            if !(isLiveFeedActive && followsSessionLive), let cursor = visiblePlaybackDate(at: Date()) {
                let time = cursor.timeIntervalSince1970
                let minute = Int(floor(time / 60))
                let nearLive = selectedSessionIsLive && abs(Date().timeIntervalSince(cursor)) < 90
                let drivers = Set(pitDetails.visits.filter {
                    $0.began <= time && ($0.exit == nil || $0.exit! > time)
                }.map(\.driver)).sorted()
                for driver in drivers {
                    let key = "\(driver)|\(minute)"
                    guard (!loaded.contains(key) || nearLive),
                          Date().timeIntervalSince(attempts[driver] ?? .distantPast) >= 3 else { continue }
                    attempts[driver] = Date()
                    do {
                        let start = Date(timeIntervalSince1970: Double(minute - 1) * 60)
                        let end = min(Date(), Date(timeIntervalSince1970: Double(minute + 2) * 60))
                        let rows = try await service.telemetry(session: session.id, driver: driver,
                            after: start, before: end, baseURL: CircuitLiveTimingConfig.baseURL)
                        try Task.checkCancellation()
                        guard selectedCircuitSessionKey == session.id, playbackRequestScope?.id == scope.id else { return }
                        mergeTimingTelemetry(rows)
                        if !rows.isEmpty { loaded.insert(key) }
                    } catch {
                        if Task.isCancelled { return }
                        if CIRCUIT_DEBUG_PERFORMANCE_LOGS { appLog("[CircuitPit] telemetry pilote=\(driver): \(error)") }
                    }
                }
            }
            do { try await Task.sleep(nanoseconds: 500_000_000) } catch { return }
        }
    }
    func driverPitSnapshot(driver: Int, at now: Date) -> CircuitPitDetailSnapshot? {
        guard let date = visiblePlaybackDate(at: now) else { return nil }
        return pitSnapshot(driver: driver, at: date.timeIntervalSince1970)
    }
    func pitSnapshot(driver: Int, at cursor: Double) -> CircuitPitDetailSnapshot? {
        guard var snapshot = pitDetails.snapshot(driver: driver, at: cursor,
            telemetry: sessionTelemetry[driver] ?? []) else { return nil }
        func progress(at time: Double) -> Double? {
            guard pitLanePoints.count > 1,
                  let point = CircuitCarInterpolator.point(in: carSamples[driver] ?? [], at: time) else { return nil }
            var total = 0.0, bestError = Double.infinity, bestArc = 0.0
            for i in 1..<pitLanePoints.count {
                let a = pitLanePoints[i - 1], b = pitLanePoints[i]
                let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
                let square = dx * dx + dy * dy, length = sqrt(square)
                if square > 0 {
                    let t = min(1, max(0, ((Double(point.x - a.x) * dx) + (Double(point.y - a.y) * dy)) / square))
                    let error = hypot(Double(point.x - a.x) - t * dx, Double(point.y - a.y) - t * dy)
                    if error < bestError { bestError = error; bestArc = total + t * length }
                }
                total += length
            }
            return total > 0 ? min(1, max(0, bestArc / total)) : nil
        }
        snapshot.progress = progress(at: cursor)
        if let stopTime = pitDetails.stopSampleTime(driver: driver, visitID: snapshot.id, at: cursor) {
            snapshot.stopProgress = progress(at: stopTime)
        }
        return snapshot
    }
    var pitLanePanel: some View {
        TimelineView(.animation(minimumInterval: showsPitLaneHistory ? 1 : 0.1, paused: !isSessionPlaying || isScrubbingSession)) { timeline in
            let cursor = visiblePlaybackDate(at: timeline.date)?.timeIntervalSince1970
            let drivers = Set(pitDetails.visits.map(\.driver)).sorted()
            let snapshots = cursor.map { time in
                drivers.compactMap { pitSnapshot(driver: $0, at: time) }
            } ?? []
            CircuitPitLaneContent(snapshots: snapshots,
                names: Dictionary(replayDrivers.map { ($0.driver_number, $0.full_name ?? $0.name_acronym ?? "") },
                    uniquingKeysWith: { first, _ in first }), colours: carColours, message: pitDetails.message,
                history: showsPitLaneHistory ? (cursor.map { pitDetails.completedStops(at: $0, telemetry: sessionTelemetry) } ?? []) : [],
                showsHistory: showsPitLaneHistory)
        }
        .onPreferenceChange(CircuitPitContentHeightKey.self) { height in
            guard height > 0, abs(height - pitLaneContentHeight) > 0.5 else { return }
            withAnimation(.easeInOut(duration: 0.25)) { pitLaneContentHeight = height }
        }
    }
    var pitLaneHistoryButton: some View {
        Button {
            AppHaptics.shared.play(.tap)
            withAnimation(.easeInOut(duration: 0.25)) { showsPitLaneHistory.toggle() }
        } label: {
            Image(systemName: showsPitLaneHistory ? "arrow.left" : "clock.arrow.circlepath")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .modifier(CircuitControlGlass(shape: Circle()))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CircuitL10n.text(showsPitLaneHistory ? "Pit lane" : "Previous pit stops"))
    }

    var pitLaneHeader: some View {
        HStack(spacing: 10) {
            pitLaneHistoryButton
            Text(verbatim: CircuitL10n.text(showsPitLaneHistory ? "Previous pit stops" : "Pit lane"))
                .font(.headline).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.75)
            Spacer(minLength: 0)
            Button { AppHaptics.shared.play(.tap); isPitLanePresented = false } label: {
                Image(systemName: "xmark").font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white).frame(width: 36, height: 36)
                    .modifier(CircuitControlGlass(shape: Circle()))
            }.buttonStyle(.plain).accessibilityLabel(CircuitL10n.text("Close"))
        }.padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 8)
    }

    func presentPitLane() {
        withAnimation(.easeInOut(duration: 0.3)) {
            isCircuitInfoPresented = false; isPenaltiesPresented = false
            showsPitLaneHistory = false
            isPitLanePresented = true
        }
    }
}
