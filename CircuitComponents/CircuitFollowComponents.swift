// CircuitFollowComponents.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

nonisolated struct CircuitDriverRetirementEvent: Sendable {
    let time: TimeInterval
    let retired: Bool
}

nonisolated struct CircuitDriverRetirementWire: Decodable, Sendable {
    let driver_number: Int
    let date: String
    let retired: Bool?
}

struct CircuitSceneReplay {
    let session: Int
    let positions: [Int: Int]
    let teams: [Int: String]
    private let sourceSamples: [Int: [CircuitLocationSample]]
    let colours: [Int: String]
    let cursor: Date
    let anchor: Date
    let end: Date
    let playing: Bool
    let followingLive: Bool
    let speed: Double
    /// Retard d'affichage en direct (horloge de l'appareil − heure de la donnée montrée).
    let liveDelay: Double

    let retirementHistory: [Int: [CircuitDriverRetirementEvent]]

    init(session: Int, positions: [Int: Int], teams: [Int: String],
         samples: [Int: [CircuitLocationSample]], colours: [Int: String],
         cursor: Date, anchor: Date, end: Date, playing: Bool, followingLive: Bool, speed: Double,
         retirementHistory: [Int: [CircuitDriverRetirementEvent]] = [:], liveDelay: Double = 6) {
        self.session = session; self.positions = positions; self.teams = teams
        self.sourceSamples = samples; self.colours = colours
        self.cursor = cursor; self.anchor = anchor; self.end = end
        self.playing = playing; self.followingLive = followingLive; self.speed = speed
        self.retirementHistory = retirementHistory
        self.liveDelay = liveDelay
    }

    // Both map renderers read samples each frame. Filter only the presentation
    // dictionary; keep all GPS history intact so seeking backwards restores cars.
    var samples: [Int: [CircuitLocationSample]] {
        guard !retirementHistory.isEmpty else { return sourceSamples }
        let time = timestamp(at: Date())
        let hidden = Set(retirementHistory.compactMap { driver, events -> Int? in
            var lower = 0, upper = events.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if events[middle].time <= time { lower = middle + 1 } else { upper = middle }
            }
            return lower > 0 && events[lower - 1].retired ? driver : nil
        })
        guard !hidden.isEmpty else { return sourceSamples }
        return sourceSamples.filter { !hidden.contains($0.key) }
    }

    func timestamp(at now: Date) -> TimeInterval {
        let target = followingLive && playing
            ? max(cursor.timeIntervalSince1970, now.timeIntervalSince1970 - liveDelay)
            : cursor.timeIntervalSince1970 + (playing ? max(0, now.timeIntervalSince(anchor)) * speed : 0)
        return min(end.timeIntervalSince1970, target)
    }
}

struct CircuitMarkerHit {
    let rect: CGRect
    let source: CGPoint
    let label: String
    var path: Path? = nil
    var isLabel = false
    func contains(_ point: CGPoint) -> Bool {
        guard rect.contains(point) else { return false }
        return path?.strokedPath(StrokeStyle(lineWidth: 14, lineCap: .round, lineJoin: .round)).contains(point) ?? true
    }
}

/// Canvas records PRESENTATION coordinates, including interpolated zooms.
/// The tap handler reads an immutable snapshot without publishing state from drawing.
final class CircuitSceneHitMap: @unchecked Sendable {
    struct Snapshot {
        var markers: [CircuitMarkerHit] = []
        var origin: CGPoint = .zero
        var sourceToScreen: CGAffineTransform?
        var sourceWidths: CircuitStrokeWidths?
        var track = Path()
        var pitLane = Path()
        var garages = Path()
        var trackWidth: CGFloat = 5
        var pitWidth: CGFloat = 3
    }
    private let lock = NSLock()
    private var offsets: [String: CGSize] = [:]
    private(set) var grabbed: String?
    private(set) var lastGrabEnd: Double = 0
    /// Déplacement manuel d'une pastille : reste à moins de `maxRadius` de sa position d'origine.
    func offset(_ key: String) -> CGSize { lock.lock(); defer { lock.unlock() }; return offsets[key] ?? .zero }
    func setOffset(_ key: String, _ size: CGSize, maxRadius: CGFloat = 34) {
        let d = hypot(size.width, size.height), k = d > maxRadius ? maxRadius / d : 1
        lock.lock(); offsets[key] = CGSize(width: size.width * k, height: size.height * k); lock.unlock()
    }
    func setGrabbed(_ key: String?) {
        lock.lock(); grabbed = key; if key == nil { lastGrabEnd = CACurrentMediaTime() }; lock.unlock()
    }
    private var value = Snapshot()
    private var sourceCamera: CGAffineTransform?
    private var sourceWidths: CircuitStrokeWidths?
    func update(_ snapshot: Snapshot) {
        lock.lock(); defer { lock.unlock() }
        value = snapshot
    }
    func updateCamera(_ transform: CGAffineTransform,widths: CircuitStrokeWidths) {
        lock.lock(); defer { lock.unlock() }
        sourceCamera = transform
        sourceWidths = widths
    }
    func snapshot() -> Snapshot {
        lock.lock(); defer { lock.unlock() }
        var result = value
        result.sourceToScreen = sourceCamera
        result.sourceWidths = sourceWidths
        return result
    }
}

enum CircuitSectorColour: String, Sendable, Equatable {
    case waiting, yellow, green, purple
    var colour: Color {
        switch self {
        case .waiting: return .white.opacity(0.18)
        case .yellow: return .yellow
        case .green: return .green
        case .purple: return .purple
        }
    }
    var title: String {
        switch self {
        case .waiting: return "waiting"
        case .yellow: return "no improvement"
        case .green: return "personal best sector"
        case .purple: return "session best sector"
        }
    }
}

/// Shared centreline projection for physical neighbours and estimated gaps.
/// Lateral offsets between cars do not change their longitudinal passage.
struct CircuitTrackProgressProjector {
    private let points: [CGPoint]
    private let lengths: [CGFloat]
    private let total: CGFloat
    private struct Cell: Hashable { let x: Int; let y: Int }
    private let cellSize: CGFloat
    private let cells: [Cell: [Int]]

    init?(_ source: [CGPoint]) {
        guard source.count > 2 else { return nil }
        let step = max(1, source.count / 1024)
        var points = stride(from: 0, to: source.count, by: step).map { source[$0] }
        if let last = source.last, points.last != last { points.append(last) }
        if points.last != points.first, let first = points.first { points.append(first) }
        var lengths: [CGFloat] = [0]
        for index in 1..<points.count {
            let a = points[index - 1], b = points[index]
            lengths.append(lengths[index - 1] + hypot(b.x - a.x, b.y - a.y))
        }
        guard let total = lengths.last, total > 0 else { return nil }
        let width = (points.map(\.x).max() ?? 0) - (points.map(\.x).min() ?? 0)
        let height = (points.map(\.y).max() ?? 0) - (points.map(\.y).min() ?? 0)
        let cellSize = max(hypot(width, height) / 48, 0.0001)
        var cells: [Cell: [Int]] = [:]
        for index in 1..<points.count {
            let a = points[index - 1], b = points[index]
            let x0 = Int(floor(min(a.x, b.x) / cellSize)), x1 = Int(floor(max(a.x, b.x) / cellSize))
            let y0 = Int(floor(min(a.y, b.y) / cellSize)), y1 = Int(floor(max(a.y, b.y) / cellSize))
            for x in x0...x1 {
                for y in y0...y1 { cells[Cell(x: x, y: y), default: []].append(index) }
            }
        }
        self.points = points; self.lengths = lengths; self.total = total
        self.cellSize = cellSize; self.cells = cells
    }

    func progress(_ point: CGPoint) -> Double {
        var nearest = CGFloat.infinity
        var distance: CGFloat = 0
        func inspect(_ indices: [Int]) {
            for index in indices {
                let a = points[index - 1], b = points[index]
                let dx = b.x - a.x, dy = b.y - a.y
                let squaredLength = dx * dx + dy * dy
                guard squaredLength > 0 else { continue }
                let fraction = min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / squaredLength, 0), 1)
                let x = a.x + fraction * dx, y = a.y + fraction * dy
                let squaredDistance = (point.x - x) * (point.x - x) + (point.y - y) * (point.y - y)
                if squaredDistance < nearest {
                    nearest = squaredDistance
                    distance = lengths[index - 1] + fraction * (lengths[index] - lengths[index - 1])
                }
            }
        }
        let cx = Int(floor(point.x / cellSize)), cy = Int(floor(point.y / cellSize))
        var candidates: Set<Int> = []
        for x in (cx - 1)...(cx + 1) {
            for y in (cy - 1)...(cy + 1) { candidates.formUnion(cells[Cell(x: x, y: y)] ?? []) }
        }
        inspect(candidates.sorted())
        let edge = min(point.x - CGFloat(cx - 1) * cellSize,
            CGFloat(cx + 2) * cellSize - point.x,
            point.y - CGFloat(cy - 1) * cellSize,
            CGFloat(cy + 2) * cellSize - point.y)
        // Only accept the local result when an unsearched cell cannot contain
        // a closer segment. Otherwise use the exact full-polyline search.
        if !nearest.isFinite || nearest > edge * edge { inspect(Array(1..<points.count)) }
        return Double(distance / total)
    }

}

nonisolated struct CircuitFollowCard: Identifiable, Equatable {
    let driverNumber: Int
    let position: Int?
    let acronym: String
    let teamColour: String
    let gap: String
    let gapTitle: String
    let sectors: [CircuitSectorColour]
    var sectorLap: Int? = nil
    var secondarySectors: [CircuitSectorColour] = []
    var secondaryLap: Int? = nil
    var id: Int { driverNumber }
}

enum CircuitMetricTone: String, Equatable {
    case neutral, gain, loss
    var colour: Color {
        switch self { case .neutral: return .white; case .gain: return .green; case .loss: return .orange }
    }
}

struct CircuitDriverMetricPage: Identifiable, Equatable {
    let id: String
    let title: String
    let value: String
    let detail: String
    var tone: CircuitMetricTone = .neutral
    var compound: String? = nil
}

nonisolated struct CircuitMiniSectorWire: Decodable, Sendable {
    let driver_number: Int
    let date: String
    let lap_number: Int
    let kind: String
    let sector_number: Int?
    let segment_index: Int?
    let status: Int?
    let sector_duration: Double?
    let colour: String?
    let lap_duration: Double?
}

nonisolated struct CircuitMiniSectorEvent: Sendable {
    let row: CircuitMiniSectorWire
    let time: TimeInterval
    var key: String {
        "\(row.lap_number)|\(row.kind)|\(row.sector_number ?? 0)|\(row.segment_index ?? -1)|\(row.date)"
    }
}

struct CircuitMiniSectorTile: Identifiable, Equatable {
    let id: Int
    let status: Int
    var colour: CircuitSectorColour {
        switch status {
        case 2048: return .yellow
        case 2049: return .green
        case 2051: return .purple
        // Only explicit performance comparisons receive a performance colour.
        // No colour is invented for zero, 2064 or unknown values.
        default: return .waiting
        }
    }
}

struct CircuitMiniSectorStrip: View {
    let tiles: [CircuitMiniSectorTile]
    let completed: Bool
    var body: some View {
        GeometryReader { geometry in
            let count = max(tiles.count, 1)
            let spacing: CGFloat = 2
            let available = max(0, geometry.size.width - CGFloat(count - 1) * spacing)
            // Same thin width and horizontal positions before/after completion.
            let width = min(3, available / CGFloat(count))
            HStack(alignment: .bottom, spacing: spacing) {
                ForEach(tiles) { tile in
                    RoundedRectangle(cornerRadius: width / 2)
                        .fill(tile.colour.colour)
                        .frame(width: width, height: completed ? width : 11)
                        .accessibilityLabel(CircuitL10n.format("Mini-sector %lld: %@", tile.id + 1, CircuitL10n.text(tile.colour.title)))
                }
            }
            // The base never moves: bars shrink DOWN into their own row.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        }
        .frame(height: 17)
        .animation(.easeInOut(duration: 0.28), value: completed)
        .animation(.easeOut(duration: 0.15), value: tiles)
    }
}

struct CircuitExpandedSector: Equatable {
    var duration: Double? = nil
    var colour: CircuitSectorColour = .waiting
    var eventTime: TimeInterval? = nil
    var miniSectors: [CircuitMiniSectorTile] = []
}

struct CircuitExpandedDriverInfo: Equatable {
    let driver: Int
    let fullName: String
    let position: Int?
    let teamColour: String
    let displayedLap: Int?
    let sectors: [CircuitExpandedSector]
    let lapResult: CircuitSectorColour?
    let completedAt: TimeInterval?
    let cursor: TimeInterval
    let pages: [CircuitDriverMetricPage]
}

struct CircuitExpandedSectorRow: View {
    let number: Int
    let sector: CircuitExpandedSector
    let cursor: TimeInterval
    @State private var flashStart: Date? = nil

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.1)) { timeline in
            let flashing = flashStart.map { timeline.date.timeIntervalSince($0) < 1.0 } ?? false
            HStack(spacing: 4) {
                Capsule().fill(sector.colour.colour).frame(width: 3, height: 17)
                Text(verbatim: CircuitL10n.text("S\(number)")).font(.system(size: 8, weight: .semibold)).foregroundStyle(.white.opacity(0.5))
                ZStack(alignment: .topTrailing) {
                    if !sector.miniSectors.isEmpty {
                        CircuitMiniSectorStrip(tiles: sector.miniSectors, completed: sector.duration != nil)
                    }
                    // A real time is always drawn above the strip. The upper
                    // text and bottom dots share a fixed 17-point row.
                    if let duration = sector.duration {
                        Text(verbatim: CircuitL10n.text(String(format: "%.3f", duration)))
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(flashing ? sector.colour.colour : Color.white.opacity(0.65))
                            .lineLimit(1).minimumScaleFactor(0.6)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .frame(height: 12, alignment: .topTrailing)
                            .transition(.opacity)
                            .zIndex(1)
                            .animation(.easeOut(duration: 0.4), value: flashing)
                    } else if sector.miniSectors.isEmpty {
                        Text(verbatim: CircuitL10n.text("—"))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.4))
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing).frame(height: 17)
                .animation(.easeInOut(duration: 0.28), value: sector.duration != nil)
            }
        }
        .onChange(of: sector.eventTime, initial: true) { old, new in
            guard let new, old != new, cursor >= new, cursor - new <= 5 else { flashStart = nil; return }
            flashStart = Date()
        }
    }
}

struct CircuitFollowCardLayout {
    let selected: Bool
    let isAhead: Bool
    let role: String
    let width: CGFloat
    let position: CGPoint

    init(index: Int, centreIndex: Int, count: Int, containerWidth: CGFloat,
         selected: Bool, expanded: Bool, fixedSlots: Bool = false) {
        self.selected = selected
        isAhead = index > centreIndex
        role = selected ? "FOLLOWING" : (index < centreIndex ? "BEHIND" : "AHEAD")
        let columns = fixedSlots ? 3 : max(count, 1)
        let compactWidth: CGFloat = max(1, (containerWidth - CGFloat(columns - 1) * 8) / CGFloat(columns))
        width = selected && expanded ? containerWidth : compactWidth
        let slot = fixedSlots ? 1 + index - centreIndex : index
        let compactX: CGFloat = CGFloat(slot) * (compactWidth + 8) + compactWidth / 2
        let expandedX: CGFloat
        if selected { expandedX = containerWidth / 2 }
        else if index < centreIndex { expandedX = -compactWidth / 2 - 12 }
        else { expandedX = containerWidth + compactWidth / 2 + 12 }
        position = CGPoint(x: expanded ? expandedX : compactX, y: 47)
    }
}

struct CircuitExpandedSectorSection: View {
    let info: CircuitExpandedDriverInfo
    @State private var outlineHead: CGFloat = 0
    @State private var outlineTail: CGFloat = 0
    @State private var outlineTask: Task<Void, Never>?
    @State private var outlineResult: CircuitSectorColour = .yellow

    var body: some View {
        ZStack {
            VStack(spacing: 3) {
                ForEach(0..<3, id: \.self) { index in
                    CircuitExpandedSectorRow(number: index + 1, sector: info.sectors[index], cursor: info.cursor)
                }
            }
            .padding(.horizontal, 5).padding(.vertical, 5)
            .id(info.displayedLap ?? -1)
            .transition(.asymmetric(
                insertion: .offset(y: -74).combined(with: .opacity),
                removal: .offset(y: 74).combined(with: .opacity)))
        }
        .frame(height: 74)
        .clipped()
        .animation(.easeInOut(duration: 0.35), value: info.displayedLap)
        .overlay {
            // The tail follows the head before it closes the contour.
            RoundedRectangle(cornerRadius: 10)
                .trim(from: outlineTail, to: outlineHead)
                .stroke(outlineResult.colour, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .allowsHitTesting(false)
        }
        .onChange(of: info.completedAt, initial: true) { _, completed in
            guard completed != nil, let result = info.lapResult else { return }
            outlineTask?.cancel()
            var reset = Transaction(animation: nil)
            reset.disablesAnimations = true
            withTransaction(reset) {
                outlineHead = 0
                outlineTail = 0
                outlineResult = result
            }
            outlineTask = Task { @MainActor in
                // Let the reset render before starting a new pulse.
                do { try await Task.sleep(for: .milliseconds(20)) }
                catch { return }
                guard !Task.isCancelled else { return }
                withAnimation(.linear(duration: 0.5)) { outlineHead = 1 }
                do { try await Task.sleep(for: .milliseconds(460)) }
                catch { return }
                guard !Task.isCancelled else { return }
                // Start erasing at 92% of the draw: the ends never meet.
                withAnimation(.linear(duration: 0.5)) { outlineTail = 1 }
            }
        }
        .onDisappear {
            outlineTask?.cancel()
            outlineTask = nil
        }
    }
}

struct CircuitCompoundBadge: View {
    let compound: String?
    var size: CGFloat = 22
    private var colour: Color {
        switch compound {
        case "S": return .red
        case "M": return .yellow
        case "H": return .white
        case "I": return .green
        case "W": return .blue
        default: return .gray
        }
    }
    var body: some View {
        Text(verbatim: CircuitL10n.text(compound ?? "—"))
            .font(.system(size: size * 0.52, weight: .heavy, design: .rounded))
            .foregroundStyle(colour).frame(width: size, height: size)
            .background(.black.opacity(0.4), in: Circle())
            .overlay(Circle().strokeBorder(colour, lineWidth: max(1, size / 12)))
            .accessibilityLabel(CircuitL10n.format("Tyre compound %@", compound.map(CircuitL10n.compound) ?? CircuitL10n.text("unknown")))
    }
}

// Continuous channels are interpolated against the common playback cursor.
// Discrete channels (gear / DRS) change only at their actual event timestamp.
nonisolated struct CircuitAccelerationDisplay {
    // Positive longitudinal = acceleration; positive lateral = right turn
    // in the calibrated map's downward-positive Y coordinate system.
    let longitudinalG: Double?
    let lateralG: Double?
}

nonisolated enum CircuitAccelerationEstimator {
    private static let gravity = 9.80665
    private static let window = 1.35

    // A causal window in session time, evaluated at its centre (~0.675 s lag).
    // No state to reset after seeking, driver changes or replay speed changes.
    static func sample(telemetry: [CircuitTelemetryEvent], locations: [CircuitLocationSample],
                       at cursor: TimeInterval, track: [CGPoint] = [], pitLane: [CGPoint] = [],
                       trackLengthMetres: Double? = nil,
                       diagnostic: ((String) -> Void)? = nil) -> CircuitAccelerationDisplay? {
        guard cursor.isFinite else { diagnostic?("xG/yG: curseur non fini"); return nil }
        let centre = cursor - window / 2
        let speedRows = recent(telemetry, at: cursor, timestamp: { $0.time })
        let speedPoints = speedRows.compactMap { row -> (Double, Double)? in
            guard let speed = row.speed, speed >= 0, speed <= 450 else { return nil }
            return (row.time - centre, Double(speed) / 3.6)
        }
        if let reason = invalidReason(speedPoints, minimum: 3, cursorOffset: window / 2) {
            diagnostic?("xG/yG vitesse: \(reason); lignes reçues=\(speedRows.count), vitesses valides=\(speedPoints.count)")
            return nil
        }
        guard let speed = fit(speedPoints, degree: 1) else {
            diagnostic?("xG/yG vitesse: régression singulière (horodatages/poids insuffisants)"); return nil
        }
        // A fit around standstill can undershoot zero by rounding error.
        // That does not mean the telemetry is missing.
        let metresPerSecond = max(0, speed[0])
        let isStopped = speedPoints.allSatisfy { $0.1 == 0 }
        let longitudinal = speed[1] / gravity
        let longG = validG(longitudinal)
        // At standstill lateral acceleration is zero, even if repeated GPS
        // points cannot define a heading/radius. Speed telemetry remains valid.
        var lateralG: Double? = isStopped ? 0 : nil
        var gpsReason = "positions absentes ou coordonnées non finies"
        let positions = recent(locations, at: cursor, timestamp: { $0.time })
        if positions.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
           let origin = positions.first {
            // Subtract origin for numerical stability; coordinate units cancel
            // from angular velocity, so no assumed GPS-to-metre scale is used.
            let xs = positions.map { ($0.time - centre, $0.x - origin.x) }
            let ys = positions.map { ($0.time - centre, $0.y - origin.y) }
            gpsReason = invalidReason(xs, minimum: 4, cursorOffset: window / 2)
                ?? "régression de trajectoire singulière"
            if valid(xs, minimum: 4, cursorOffset: window / 2),
               let x = fit(xs, degree: 2), let y = fit(ys, degree: 2) {
                let velocitySquared = x[1] * x[1] + y[1] * y[1]
                let travel = zip(positions, positions.dropFirst()).map { first, second in
                    hypot(second.x - first.x, second.y - first.y)
                }
                let typicalStep = travel.sorted()[travel.count / 2]
                let noJump = travel.allSatisfy { $0 <= max(1e-6, typicalStep * 4) }
                // Reject badly fitted/jumping trajectories instead of showing
                // false spikes. The residual threshold is relative to travel.
                let distance = travel.reduce(0, +)
                let residual = zip(xs, ys).reduce(0.0) { sum, pair in
                    let t = pair.0.0
                    let dx = pair.0.1 - (x[0] + x[1] * t + x[2] * t * t)
                    let dy = pair.1.1 - (y[0] + y[1] * t + y[2] * t * t)
                    return sum + dx * dx + dy * dy
                }
                let fitIsUsable = sqrt(residual / Double(xs.count)) <= max(1e-6, distance * 0.10)
                if !noJump { gpsReason = "saut GPS: pas max=\(travel.max() ?? 0), médiane=\(typicalStep) unités" }
                else if !fitIsUsable { gpsReason = "trajectoire irrégulière: résidu RMS=\(sqrt(residual / Double(xs.count))), trajet=\(distance) unités" }
                if noJump && fitIsUsable {
                    if isStopped {
                        lateralG = 0
                    } else if velocitySquared > 1e-10 {
                        let yawRate = (x[1] * 2 * y[2] - y[1] * 2 * x[2]) / velocitySquared
                        let value = metresPerSecond * yawRate / gravity // v·ω = v²/R
                        lateralG = validG(value)
                        if lateralG == nil { gpsReason = "accélération GPS rejetée: \(value) G (limite ±8 G)" }
                    } else {
                        gpsReason = "direction GPS indéterminée: vitesse géométrique quasi nulle avec vitesse voiture=\(metresPerSecond * 3.6) km/h"
                    }
                }
            }
        }
        if lateralG == nil {
            var routeReason = "secours tracé indisponible"
            let routeDiagnostic: ((String) -> Void)?
            if diagnostic != nil { routeDiagnostic = { routeReason = $0 } }
            else { routeDiagnostic = nil }
            lateralG = trackLateralG(track: track, pitLane: pitLane, lengthMetres: trackLengthMetres,
                positions: positions, speed: metresPerSecond, centre: centre,
                diagnostic: routeDiagnostic)
            if lateralG == nil { diagnostic?("yG GPS: \(gpsReason); secours tracé: \(routeReason); positions=\(positions.count)") }
        }
        if longG == nil { diagnostic?("xG: accélération rejetée=\(longitudinal) G (valeur non finie ou limite ±8 G)") }
        guard longG != nil || lateralG != nil else { return nil }
        return CircuitAccelerationDisplay(longitudinalG: longG, lateralG: lateralG)
    }

    // If the GPS window cannot support a quadratic fit, use v²/R from
    // the calibrated circuit/pit-lane geometry instead. A straight segment
    // gives a real zero, without needing four changing GPS positions.
    private static func trackLateralG(track: [CGPoint], pitLane: [CGPoint], lengthMetres: Double?,
                                      positions: ArraySlice<CircuitLocationSample>, speed: Double,
                                      centre: Double, diagnostic: ((String) -> Void)? = nil) -> Double? {
        guard track.count >= 3 else { diagnostic?("tracé insuffisant: \(track.count) points"); return nil }
        guard let metres = lengthMetres, metres.isFinite, metres > 0 else {
            diagnostic?("longueur officielle du circuit absente/invalide"); return nil
        }
        guard let car = positions.min(by: { abs($0.time - centre) < abs($1.time - centre) }) else {
            diagnostic?("aucune position dans la fenêtre de 1,35 s"); return nil
        }
        guard abs(car.time - centre) <= 1, car.x.isFinite, car.y.isFinite else {
            diagnostic?("position trop ancienne/éloignée du temps cible ou non finie: décalage=\(car.time - centre) s"); return nil
        }
        func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
            hypot(Double(b.x - a.x), Double(b.y - a.y))
        }
        let trackUnits = track.indices.reduce(0.0) { sum, i in
            sum + distance(track[i], track[(i + 1) % track.count])
        }
        guard trackUnits > 0 else { diagnostic?("longueur géométrique du tracé nulle"); return nil }
        let scale = metres / trackUnits
        var bestDistance = Double.infinity
        var bestRoute: [CGPoint] = []
        var bestLengths: [Double] = []
        var bestArc = 0.0
        var bestClosed = true
        for (route, closed) in [(track, true), (pitLane, false)] where route.count >= 3 {
            var lengths = [0.0]
            let segments = closed ? route.count : route.count - 1
            for i in 0..<segments {
                let a = route[i], b = route[(i + 1) % route.count]
                let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
                let square = dx * dx + dy * dy
                let segmentLength = sqrt(square)
                if square > 1e-12 {
                    let fraction = min(1, max(0, ((car.x - Double(a.x)) * dx + (car.y - Double(a.y)) * dy) / square))
                    let error = hypot(car.x - Double(a.x) - fraction * dx, car.y - Double(a.y) - fraction * dy)
                    if error < bestDistance {
                        bestDistance = error; bestRoute = route; bestClosed = closed
                        bestArc = lengths.last! + fraction * segmentLength
                    }
                }
                lengths.append(lengths.last! + segmentLength)
            }
            // Keep the cumulative lengths of the selected route.
            if bestRoute == route { bestLengths = lengths }
        }
        guard bestRoute.count >= 3, let total = bestLengths.last, total > 0 else {
            diagnostic?("aucun segment de piste/pitlane exploitable"); return nil
        }
        guard bestDistance * scale <= 30 else {
            diagnostic?("position hors tracé: distance=\(bestDistance * scale) m > 30 m"); return nil
        }
        func point(at requested: Double) -> CGPoint {
            let arc = bestClosed ? (requested.truncatingRemainder(dividingBy: total) + total).truncatingRemainder(dividingBy: total)
                : min(total, max(0, requested))
            var low = 0, high = bestLengths.count - 1
            while low + 1 < high {
                let mid = (low + high) / 2
                if bestLengths[mid] <= arc { low = mid } else { high = mid }
            }
            let span = bestLengths[low + 1] - bestLengths[low]
            let f = span > 0 ? (arc - bestLengths[low]) / span : 0
            let a = bestRoute[low], b = bestRoute[(low + 1) % bestRoute.count]
            return CGPoint(x: Double(a.x) + Double(b.x - a.x) * f,
                           y: Double(a.y) + Double(b.y - a.y) * f)
        }
        let offset = max(8, min(30, speed * 0.35)) / scale
        let a = point(at: bestArc - offset), b = point(at: bestArc), c = point(at: bestArc + offset)
        let ab = distance(a, b), bc = distance(b, c), ac = distance(a, c)
        guard ab * bc * ac > 1e-10 else { diagnostic?("courbure indéterminée: points confondus/extrémité pitlane"); return nil }
        let cross = Double(b.x - a.x) * Double(c.y - b.y) - Double(b.y - a.y) * Double(c.x - b.x)
        let curvature = 2 * cross / (ab * bc * ac * scale)
        var g = speed * speed * curvature / gravity
        // Straight: direction is immaterial, zero is an available result.
        if abs(g) < 0.05 { return 0 }
        guard let first = positions.first, let last = positions.last,
              hypot(last.x - first.x, last.y - first.y) * scale >= 1 else {
            diagnostic?("sens du virage indéterminé: déplacement GPS < 1 m (\(positions.count) positions)"); return nil
        }
        let direction = (last.x - first.x) * Double(c.x - a.x) + (last.y - first.y) * Double(c.y - a.y)
        if direction < 0 { g = -g }
        let result = validG(g)
        if result == nil { diagnostic?("accélération tracé rejetée: \(g) G (limite ±8 G)") }
        return result
    }

    private static func validG(_ value: Double) -> Double? {
        guard value.isFinite, abs(value) <= 8 else { return nil }
        // Keep zero as a real measurement. Avoid +0.0 / -0.0 flickering
        // below the displayed resolution of one decimal place.
        return abs(value) < 0.05 ? 0 : value
    }

    private static func recent<T>(_ rows: [T], at cursor: Double,
                                   timestamp: (T) -> Double) -> ArraySlice<T> {
        var lower = 0, upper = rows.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if timestamp(rows[middle]) <= cursor { lower = middle + 1 } else { upper = middle }
        }
        let end = lower
        var start = end
        while start > 0, end - start < 64, timestamp(rows[start - 1]) >= cursor - window { start -= 1 }
        return rows[start..<end]
    }

    private static func valid(_ points: [(Double, Double)], minimum: Int, cursorOffset: Double) -> Bool {
        invalidReason(points, minimum: minimum, cursorOffset: cursorOffset) == nil
    }

    private static func invalidReason(_ points: [(Double, Double)], minimum: Int, cursorOffset: Double) -> String? {
        guard points.count >= minimum, let first = points.first, let last = points.last else {
            return "échantillons insuffisants: \(points.count)/\(minimum)"
        }
        guard first.0 <= 0.15, last.0 >= -0.15 else { return "temps cible non encadré: premier=\(first.0), dernier=\(last.0) s" }
        guard last.0 - first.0 >= 0.45 else { return "durée couverte trop courte: \(last.0 - first.0) s < 0,45 s" }
        guard cursorOffset - last.0 <= 0.75 else { return "dernière donnée trop ancienne: \(cursorOffset - last.0) s > 0,75 s" }
        for (first, second) in zip(points, points.dropFirst()) {
            let dt = second.0 - first.0
            if dt <= 0 { return "horodatages dupliqués/inversés: delta=\(dt) s" }
            if dt > 0.85 { return "trou de données: delta=\(dt) s > 0,85 s" }
        }
        return nil
    }

    // Small weighted least-squares fit using the real, irregular timestamps.
    private static func fit(_ points: [(Double, Double)], degree: Int) -> [Double]? {
        let count = degree + 1
        var matrix = Array(repeating: Array(repeating: 0.0, count: count + 1), count: count)
        for (t, value) in points {
            // Zero weight at both window edges: samples enter/leave without
            // a hard step in the displayed acceleration as the cursor moves.
            let taper = max(0, cos(.pi * t / window))
            let weight = taper * taper
            for i in 0..<count {
                for j in 0..<count { matrix[i][j] += weight * pow(t, Double(i + j)) }
                matrix[i][count] += weight * value * pow(t, Double(i))
            }
        }
        for column in 0..<count {
            var pivot = column
            for row in column..<count where abs(matrix[row][column]) > abs(matrix[pivot][column]) { pivot = row }
            guard abs(matrix[pivot][column]) > 1e-10 else { return nil }
            if pivot != column { matrix.swapAt(pivot, column) }
            let divisor = matrix[column][column]
            for j in column...count { matrix[column][j] /= divisor }
            for row in 0..<count where row != column {
                let factor = matrix[row][column]
                for j in column...count { matrix[row][j] -= factor * matrix[column][j] }
            }
        }
        let result = matrix.map { $0[count] }
        return result.allSatisfy { $0.isFinite } ? result : nil
    }
}

struct CircuitAccelerationCircle: View {
    let sample: CircuitAccelerationDisplay?
    private let range = 6.0
    private func value(_ g: Double?) -> String {
        guard let g, g.isFinite else { return "—" }
        return abs(g) < 0.05 ? String(format: "%.1f G", 0.0) : String(format: "%+.1f G", g)
    }

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let centre = CGPoint(x: size.width / 2, y: size.height / 2)
            // Reserve enough room above the outer ring for its graduation.
            let radius = min(size.width, size.height) / 2 - 11
            let longitudinal = (sample?.longitudinalG).flatMap { $0.isFinite ? $0 : nil } ?? 0
            let lateral = (sample?.lateralG).flatMap { $0.isFinite ? $0 : nil } ?? 0
            let magnitude = max(1, hypot(lateral / range, longitudinal / range))
            let target = CGPoint(x: centre.x - radius * lateral / range / magnitude,
                                 y: centre.y + radius * longitudinal / range / magnitude)
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    var axes = Path()
                    axes.move(to: CGPoint(x: centre.x - radius, y: centre.y))
                    axes.addLine(to: CGPoint(x: centre.x + radius, y: centre.y))
                    axes.move(to: CGPoint(x: centre.x, y: centre.y - radius))
                    axes.addLine(to: CGPoint(x: centre.x, y: centre.y + radius))
                    context.stroke(axes, with: .color(.white.opacity(0.18)), lineWidth: 1)
                    for fraction in [0.5, 1.0] {
                        let r = radius * fraction
                        context.stroke(Path(ellipseIn: CGRect(x: centre.x - r, y: centre.y - r,
                            width: 2 * r, height: 2 * r)), with: .color(.white.opacity(0.35)), lineWidth: 1)
                        context.draw(Text(verbatim: "\(Int(range * fraction)) G")
                            .font(.system(size: 7, weight: .semibold, design: .rounded))
                            .foregroundStyle(.white),
                            at: CGPoint(x: centre.x + 3, y: centre.y - r - 2), anchor: .bottomLeading)
                    }
                }
                CircuitGFixedGlassBubble()
                    .position(target)
                    .transaction { transaction in
                        transaction.animation = nil
                        transaction.disablesAnimations = true
                    }
            }
        }
        .frame(width: 88, height: 88)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CircuitL10n.text("Estimated") + " G")
        .accessibilityValue("↕ " + value(sample?.longitudinalG) + ", ↔ " + value(sample?.lateralG))
    }
}

// Constant geometry: movement only, with no scale, spring or deformation.
private struct CircuitGFixedGlassBubble: View {
    var body: some View {
        surface
            .frame(width: 14, height: 14)
            .overlay {
                Circle().fill(.white).frame(width: 3, height: 3)
            }
    }

    @ViewBuilder
    private var surface: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 0) {
                Circle()
                    .fill(.white.opacity(0.08))
                    .frame(width: 14, height: 14)
                    .glassEffect(.clear.tint(.white.opacity(0.12)), in: Circle())
            }
            .frame(width: 14, height: 14)
        } else {
            Circle().fill(.ultraThinMaterial).frame(width: 14, height: 14)
        }
    }
}

nonisolated struct CircuitTelemetryDisplay {
    let speed: Double?
    let rpm: Double?
    let throttle: Double?
    let gear: Int?
    let rawDRS: Int?
}

nonisolated enum CircuitTelemetryInterpolation {
    static func sample(_ samples: [CircuitTelemetryEvent], at time: TimeInterval) -> CircuitTelemetryDisplay? {
        var lower = 0, upper = samples.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if samples[middle].time <= time { lower = middle + 1 } else { upper = middle }
        }
        guard lower > 0 else { return nil }
        let previous = samples[lower - 1]
        guard time - previous.time <= 2 else { return nil }
        let next = lower < samples.count ? samples[lower] : nil
        // Never bridge telemetry outages or extrapolate beyond received data.
        let span = next.map { $0.time - previous.time } ?? 0
        let fraction = span > 0 && span <= 1 ? min(1, max(0, (time - previous.time) / span)) : 0
        func interpolate(_ first: Int?, _ second: Int?) -> Double? {
            guard let first else { return nil }
            guard let second, fraction > 0 else { return Double(first) }
            return Double(first) + Double(second - first) * fraction
        }
        return CircuitTelemetryDisplay(speed: interpolate(previous.speed, next?.speed),
            rpm: interpolate(previous.rpm, next?.rpm), throttle: interpolate(previous.throttle, next?.throttle),
            gear: previous.gear, rawDRS: previous.rawDRS)
    }
}

struct CircuitTelemetryGearWheel: View {
    let gear: Int?
    var showsLabel = true

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if showsLabel {
                Text(verbatim: CircuitL10n.text("GEAR")).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
            }
            if let gear {
                HStack(spacing: 0) {
                    ForEach(0...8, id: \.self) { value in
                        Text(verbatim: CircuitL10n.text(value == 0 ? "N" : String(value)))
                            .font(.system(size: value == gear ? 20 : 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(.white.opacity(value == gear ? 1 : 0.25))
                            .blur(radius: value == gear ? 0 : 0.7)
                            .frame(width: 24, height: 24)
                    }
                }
                .offset(x: CGFloat(4 - gear) * 24)
                .frame(width: 72, height: 24).clipped()
                .animation(.easeInOut(duration: 0.18), value: gear)
            } else {
                Text(verbatim: CircuitL10n.text("—")).font(.system(size: 20, weight: .bold, design: .monospaced)).frame(height: 24)
            }
        }.frame(maxWidth: .infinity, alignment: showsLabel ? .leading : .center)
        .accessibilityLabel(CircuitL10n.format("Gear %@", gear.map { $0 == 0 ? CircuitL10n.text("neutral") : String($0) } ?? CircuitL10n.text("unknown")))
    }
}

nonisolated struct CircuitTelemetryHeightPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct CircuitDriverTelemetryPanel: View {
    @AppStorage(AppPreferenceKey.distance) private var distanceUnit = AppDistanceUnit.kilometres
    let sample: CircuitTelemetryDisplay?
    let seasonYear: Int
    let overtakeEstimatedAvailable: Bool?
    var acceleration: CircuitAccelerationDisplay? = nil
    var pitStop: CircuitPitDetailSnapshot? = nil
    private func number(_ value: Double?) -> String {
        value.map { String(Int($0.rounded())) } ?? "—"
    }
    private func metric(_ title: String, _ value: String, unit: String = "", colour: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: CircuitL10n.text(title)).font(.system(size: 9, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(verbatim: CircuitL10n.text(value)).font(.system(size: 19, weight: .bold, design: .monospaced))
                if !unit.isEmpty { Text(verbatim: CircuitL10n.text(unit)).font(.system(size: 8)) }
            }
            .foregroundStyle(colour).lineLimit(1).minimumScaleFactor(0.5)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    metric("SPEED", distanceUnit.speedText(sample?.speed), unit: distanceUnit.speedSymbol)
                    metric("ENGINE", number(sample?.rpm), unit: "rpm")
                    if pitStop != nil {
                        metric("GEAR", sample?.gear.map { String($0) } ?? "—")
                            .frame(maxWidth: 30)
                    } else {
                        CircuitTelemetryGearWheel(gear: sample?.gear)
                    }
                }
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: CircuitL10n.text("THROTTLE"))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                        ProgressView(value: min(100, max(0, sample?.throttle ?? 0)), total: 100)
                            .tint(.green)
                            .opacity(sample?.throttle == nil ? 0.25 : 1)
                            .accessibilityLabel(CircuitL10n.text("THROTTLE"))
                            .accessibilityValue(sample?.throttle.map { number($0) + " %" } ?? CircuitL10n.text("unknown"))
                    }
                    .frame(maxWidth: .infinity)
                    if seasonYear < 2026 {
                        CircuitDRSWingIndicator(code: sample?.rawDRS)
                    } else {
                        CircuitOvertakeIndicator(estimatedAvailable: overtakeEstimatedAvailable)
                    }
                }
                if sample == nil {
                    Text(verbatim: CircuitL10n.text("Waiting for telemetry at the replay cursor"))
                        .font(.system(size: 9)).foregroundStyle(.white.opacity(0.5))
                }
            }
            .frame(maxWidth: .infinity)
            ZStack {
                if let pitStop {
                    CircuitPitStopReadout(snapshot: pitStop, compact: true)
                        .transition(.opacity)
                } else {
                    CircuitAccelerationCircle(sample: acceleration)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.28), value: pitStop != nil)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .foregroundStyle(.white).frame(maxWidth: 360)
        .modifier(CircuitControlGlass(shape: RoundedRectangle(cornerRadius: 18)))
    }
}

struct CircuitDriverMetricCarousel: View {
    let driver: Int
    let pages: [CircuitDriverMetricPage]
    @State private var availablePages: [CircuitDriverMetricPage] = []
    @State private var selectedPageID: String?

    private func pagesForDisplay(_ actual: [CircuitDriverMetricPage]) -> [CircuitDriverMetricPage] {
        guard CIRCUIT_DEBUG_DRIVER_PAGES else { return actual }
        let definitions: [(String, String)] = [
            ("tyres", "Tyres"),
            ("stintPace", "Last lap / stint"),
            ("paceAhead", "Pace vs driver ahead"),
            ("paceBehind", "Pace vs driver behind"),
            ("undercutAttack", "Undercut opportunity"),
            ("undercutRisk", "Undercut risk"),
            ("lastLap", "Last lap")
        ]
        return definitions.map { id, title in
            actual.first(where: { $0.id == id }) ?? CircuitDriverMetricPage(
                id: id, title: "DEBUG · " + title, value: "No data",
                detail: "Debug placeholder")
        }
    }

    var body: some View {
        ZStack {
            if let page = availablePages.first(where: { $0.id == selectedPageID }) ?? availablePages.first {
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: CircuitL10n.text(page.title)).font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.6)).lineLimit(2).minimumScaleFactor(0.7)
                    HStack(spacing: 4) {
                        if let compound = page.compound { CircuitCompoundBadge(compound: compound, size: 18) }
                        Text(verbatim: CircuitL10n.text(page.value)).font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(page.tone.colour).lineLimit(2).minimumScaleFactor(0.65)
                    }
                    Text(verbatim: CircuitL10n.text(page.detail)).font(.system(size: 8))
                        .foregroundStyle(.white.opacity(0.5)).lineLimit(2).minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .id(page.id).transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.5), value: selectedPageID)
        .onChange(of: pages, initial: true) { _, updated in
            // New lap/tyre values update the content, never restart the clock.
            let displayPages = pagesForDisplay(updated)
            availablePages = displayPages
            if !displayPages.contains(where: { $0.id == selectedPageID }) {
                selectedPageID = displayPages.first?.id
            }
        }
        .task(id: driver) {
            selectedPageID = availablePages.first?.id
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(max(0.1, CIRCUIT_DRIVER_PAGE_DURATION_SECONDS))) }
                catch { return }
                guard !Task.isCancelled, availablePages.count > 1 else { continue }
                let index = availablePages.firstIndex { $0.id == selectedPageID } ?? 0
                withAnimation(.easeInOut(duration: 0.5)) {
                    selectedPageID = availablePages[(index + 1) % availablePages.count].id
                }
            }
        }
    }
}

// Optional output of a future strategy model, bundled as driver_strategy_forecasts.json.
// Positive predicted_gap_seconds = attacker still behind in the compared strategy.
// Equal-loss forecasts are conditional on the defender staying out N sectors/laps.
// Negative = attacker ahead. This is NOT inferred from raw pit-lane duration.
// Forecasts must already account for track-relative pit loss, warm-up, traffic,
// and team-separated tyre pace; no fabricated fallback is shown by the UI.
struct CircuitUndercutForecast: Decodable {
    let session_key: Int
    let driver_number: Int
    let neighbour_driver_number: Int
    let lap_number: Int
    let kind: String // "attack" (observed driver) / "risk" (driver behind attacks)
    let predicted_gap_seconds: Double
    let computed_at: String
    let team_name: String // attacking driver's team
    let team_pace_samples: Int
    let pit_samples: Int
    let pit_median_filtered_seconds: Double
    let team_separated: Bool
    let calibrated_pit_loss: Bool
    let pit_loss_mode: String?
    let model_version: String?
    let projection_laps: Int?
    let projection_sectors: Int?
    let projected_gap_upper_seconds: Double?
    let uncertainty_rule_enabled: Bool?
    let valid_until: String?
}

@MainActor
enum CircuitUndercutForecastLibrary {
    private struct Collection: Decodable { let forecasts: [CircuitUndercutForecast] }
    static let forecasts: [CircuitUndercutForecast] = {
        guard let url = Bundle.main.url(forResource: "driver_strategy_forecasts", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let result = try? JSONDecoder().decode(Collection.self, from: data) else { return [] }
        return result.forecasts
    }()
    static func fetch(from url: URL) async throws -> [CircuitUndercutForecast] {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await CircuitNetworkDebug.data(for: request, network: .shared, source: "strategy")
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw NSError(domain: "StrategyForecasts", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Unable to load strategy forecasts over HTTP."])
        }
        return try JSONDecoder().decode(Collection.self, from: data).forecasts
    }

}
