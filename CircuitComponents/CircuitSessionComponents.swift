// CircuitSessionComponents.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

nonisolated struct CircuitMeetingOption: Decodable, Sendable {
    let meeting_key: Int
    let meeting_name: String
    let meeting_official_name: String?
    let circuit_short_name: String?
    let circuit_key: Int?
    let location: String?
    let country_name: String?
    let date_start: String?
    let is_cancelled: Bool?

    var startDate: Date? { CircuitSessionOption.parseDate(date_start) }
}

nonisolated struct CircuitSessionProgressWire: Decodable, Sendable {
    let date: String
    let phase: String
    let current_lap: Int?
    let total_laps: Int?
    let remaining_seconds: Double?
    let extrapolating: Bool
}

nonisolated struct CircuitWeekendTyreUse: Decodable, Sendable {
    let session_key: Int
    let label: String
    let stint_number: Int
    let start_laps: Int
    let total_laps: Int
    let start_date: String
    let end_date: String
}

nonisolated struct CircuitWeekendTyreSet: Decodable, Sendable, Identifiable {
    let id: String
    let compound: String
    let total_laps: Int
    let used: Bool
    let fitted: Bool
    let matching: String
    let uses: [CircuitWeekendTyreUse]
}

nonisolated struct CircuitWeekendTyreSnapshot: Decodable, Sendable {
    let sets: [CircuitWeekendTyreSet]
    let missing_sessions: [String]
    let allocation_known: Bool
}

nonisolated struct CircuitSessionOption: Decodable, Identifiable, Sendable {
    let session_key: Int
    let session_name: String
    let circuit_short_name: String?
    let circuit_key: Int?
    let location: String?
    let country_name: String?
    let meeting_key: Int
    let date_start: String?
    let date_end: String?
    let is_cancelled: Bool?

    var id: Int { session_key }

    var title: String {
        switch session_name.lowercased() {
        case "practice 1": return "FP1"
        case "practice 2": return "FP2"
        case "practice 3": return "FP3"
        case "qualifying": return "Qualifying"
        case "sprint qualifying", "sprint shootout": return "Sprint Qualifying"
        case "sprint": return "Sprint"
        case "race": return "Race"
        default: return session_name
        }
    }

    static func parseDate(_ value: String?) -> Date? {
        guard let value else { return nil }
        return dateParser.parse(value)
    }

    private static let dateParser = CircuitSessionDateParser()

    var startDate: Date? { Self.parseDate(date_start) }
    var endDate: Date? { Self.parseDate(date_end) }

    // Only sessions whose scheduled start has passed are selectable.
    func isAvailable(at date: Date) -> Bool {
        guard is_cancelled != true, let start = startDate else { return false }
        return start <= date
    }

    // Scheduled live window; this is not a race-control status feed.
    func isLive(at date: Date) -> Bool {
        guard is_cancelled != true,
              let start = startDate,
              let end = Self.parseDate(date_end) else { return false }
        return date >= start && date < end
    }
}

/// UI and feed decoding share this parser. All formatter/cache access is locked;
/// neither formatter changes its options after initialization. Cache misses use
/// the same fractional-then-whole-second fallback as the original parser.
private nonisolated final class CircuitSessionDateParser: @unchecked Sendable {
    private struct Parsed { let date: Date? }
    private let lock = NSLock()
    private let fractional = ISO8601DateFormatter()
    private let wholeSeconds = ISO8601DateFormatter()
    private let capacity = 4096
    private var cache: [String: Parsed] = [:]
    private var insertionOrder: [String] = []
    private var nextEviction = 0

    init() {
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        wholeSeconds.formatOptions = [.withInternetDateTime]
        cache.reserveCapacity(capacity)
        insertionOrder.reserveCapacity(capacity)
    }

    func parse(_ value: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        if let parsed = cache[value] { return parsed.date }
        let span = CircuitPerformanceDiagnostics.shared.begin("SessionDateParse")
        let date = fractional.date(from: value) ?? wholeSeconds.date(from: value)
        CircuitPerformanceDiagnostics.shared.end(span)
        if insertionOrder.count < capacity {
            insertionOrder.append(value)
        } else {
            cache.removeValue(forKey: insertionOrder[nextEviction])
            insertionOrder[nextEviction] = value
            nextEviction = (nextEviction + 1) % capacity
        }
        cache[value] = Parsed(date: date)
        return date
    }
}


nonisolated struct CircuitReplayDriver: Decodable, Identifiable, Sendable {
    let driver_number: Int
    let full_name: String?
    let name_acronym: String?
    let team_colour: String?
    let team_name: String?
    var id: Int { driver_number }
}

nonisolated struct CircuitReplayPosition: Sendable {
    let driverNumber: Int
    let position: Int
    let timestamp: Date
}

nonisolated struct CircuitReplayStanding: Identifiable, Equatable {
    let driverNumber: Int
    var position: Int?
    let acronym: String
    let name: String
    let teamColour: String?
    let teamName: String?
    var interval: String? = nil
    var intervalTitle: String = "to car ahead"
    var positionEstimated = false
    var compound: String? = nil
    var tyreAge: Int? = nil
    var tyreIsNew: Bool? = nil
    var stint: Int? = nil
    var lap: Int? = nil
    var speed: Int? = nil
    var lastLap: String? = nil
    var pitStops: Int? = nil
    var drs: Bool? = nil
    var id: Int { driverNumber }
}

enum CircuitSessionRequestError: LocalizedError {
    case http(Int)
    var errorDescription: String? {
        switch self {
        case .http(401), .http(403):
            return "Local data service access denied."
        case .http(let code): return CircuitL10n.format("Local data service unavailable (HTTP %lld).", code)
        }
    }
}

// Keep the native slider's thumb local while tracking. Parent refreshes and
// downloaded bounds must never overwrite the in-flight touch value.
struct CircuitVerticalTimeline: View {
    @Binding var progress: Double
    var displayedProgress: Double? = nil
    let editingChanged: (Bool) -> Void
    @State private var tracking = false
    @State private var dragProgress: Double = 0
    @Environment(\.scenePhase) private var scenePhase

    private func beginEditing() {
        guard !tracking else { return }
        dragProgress = displayedProgress ?? progress
        tracking = true
        editingChanged(true)
    }

    private func endEditing() {
        guard tracking else { return }
        tracking = false
        editingChanged(false)
    }

    var body: some View {
        GeometryReader { geometry in
            Slider(value: Binding(
                get: { tracking ? dragProgress : displayedProgress ?? progress },
                set: { value in
                    // Some native slider events deliver the value before the
                    // editing callback: capture the range before that write.
                    beginEditing()
                    dragProgress = value
                    progress = value
                }
            ), in: 0...1, onEditingChanged: { editing in
                if editing { beginEditing() } else { endEditing() }
            })
                .tint(.white)
                .frame(width: geometry.size.height, height: 44)
                .rotationEffect(.degrees(90))
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
                .accessibilityLabel(CircuitL10n.text("Position in the session"))
                .accessibilityAdjustableAction { direction in
                    let step: Double
                    switch direction {
                    case .increment: step = 0.01
                    case .decrement: step = -0.01
                    @unknown default: return
                    }
                    beginEditing()
                    dragProgress = min(1, max(0, dragProgress + step))
                    progress = dragProgress
                    endEditing()
                }
        }
        .onDisappear { endEditing() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { endEditing() }
        }
    }
}

nonisolated enum CircuitPlaybackSpeedScale {
    static func quantized(_ value: Double) -> Double {
        let clamped = min(max(value, 0.25), 10)
        if clamped < 0.275 { return 0.25 }
        return min(max((clamped * 10).rounded() / 10, 0.3), 10)
    }
    // Give slow playback and the neighbourhood of 1x enough finger travel.
    static func progress(for speed: Double) -> Double {
        let speed = min(max(speed, 0.25), 10)
        return speed <= 1 ? log(speed / 0.25) / log(4) * 0.4 : 0.4 + log(speed) / log(10) * 0.6
    }
    static func speed(at progress: Double) -> Double {
        let progress = min(max(progress, 0), 1)
        return progress <= 0.4 ? 0.25 * pow(4, progress / 0.4) : pow(10, (progress - 0.4) / 0.6)
    }
    static func label(_ speed: Double) -> String {
        if abs(speed - 0.25) < 0.001 { return String(format: "%.2f×", locale: CircuitL10n.currentLocale, speed) }
        if abs(speed - speed.rounded()) < 0.001 { return "\(Int(speed))×" }
        return String(format: "%.1f×", locale: CircuitL10n.currentLocale, speed)
    }
}

struct CircuitVerticalSpeedSlider: View {
    @Binding var speed: Double
    @State private var dragging = false
    @State private var snappedThisGesture = false
    @State private var progressAnchor: Double = 0
    @State private var translationAnchor: CGFloat = 0
    @State private var fineAnchor: CGFloat?
    @State private var lastCandidate: Double = 1

    var body: some View {
        GeometryReader { geometry in
            let length = max(geometry.size.height - 28, 1)
            let centreX = geometry.size.width / 2
            let thumbY = 14 + CGFloat(CircuitPlaybackSpeedScale.progress(for: speed)) * length
            ZStack(alignment: .topLeading) {
                Capsule().fill(Color.white.opacity(0.2))
                    .frame(width: 3, height: length)
                    .position(x: centreX, y: geometry.size.height / 2)
                Capsule().fill(Color.white)
                    .frame(width: 3, height: max(thumbY - 14, 1))
                    .position(x: centreX, y: 14 + max(thumbY - 14, 1) / 2)
                Rectangle().fill(Color.white.opacity(0.6))
                    .frame(width: 18, height: 1)
                    .position(x: centreX, y: 14 + length * 0.4)
                Ellipse().fill(.white).frame(width: 23, height: 29)
                    .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    .position(x: centreX, y: thumbY)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in adjust(value, length: length) }
                .onEnded { _ in
                    dragging = false
                    fineAnchor = nil
                    snappedThisGesture = false
                })
        }
        .accessibilityElement()
        .accessibilityLabel(CircuitL10n.text("Playback speed"))
        .accessibilityValue(CircuitPlaybackSpeedScale.label(speed))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: speed = CircuitPlaybackSpeedScale.quantized(speed == 0.25 ? 0.3 : speed + 0.1)
            case .decrement: speed = CircuitPlaybackSpeedScale.quantized(speed - 0.1)
            @unknown default: break
            }
        }
    }

    private func adjust(_ value: DragGesture.Value, length: CGFloat) {
        let translation = value.translation.height
        if !dragging {
            dragging = true
            snappedThisGesture = false
            fineAnchor = nil
            progressAnchor = CircuitPlaybackSpeedScale.progress(for: speed)
            translationAnchor = 0
            lastCandidate = speed
        }
        if let anchor = fineAnchor {
            // After the ONE detent, six points of finger travel = 0.1x.
            // Leaving this neighbourhood resumes the broad range continuously.
            let delta = translation - anchor
            let fineSpeed = CircuitPlaybackSpeedScale.quantized(1 + Double(delta / 6) * 0.1)
            speed = fineSpeed
            if abs(delta) > 30 {
                fineAnchor = nil
                progressAnchor = CircuitPlaybackSpeedScale.progress(for: fineSpeed)
                translationAnchor = translation
            }
            return
        }
        let progress = progressAnchor + Double((translation - translationAnchor) / length)
        let candidate = CircuitPlaybackSpeedScale.speed(at: progress)
        let crossedNormalSpeed = (candidate - 1) * (lastCandidate - 1) < 0
        if !snappedThisGesture && (abs(candidate - 1) <= 0.08 || crossedNormalSpeed) {
            snappedThisGesture = true
            fineAnchor = translation
            speed = 1
            UISelectionFeedbackGenerator().selectionChanged()
        } else { speed = CircuitPlaybackSpeedScale.quantized(candidate) }
        lastCandidate = candidate
    }
}

nonisolated struct CircuitCommandCenterPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 22
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Retract the real glass controls into the opener without a rectangular clip.
/// The measurement wrapper stays in place; only its content moves and scales.
struct CircuitCommandRetraction: ViewModifier {
    let visible: Bool
    @State private var centreY: CGFloat = 22

    func body(content: Content) -> some View {
        ZStack {
            content
                .scaleEffect(visible ? 1 : 0.01)
                .offset(y: visible ? 0 : 22 - centreY)
                .opacity(visible ? 1 : 0)
        }
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: CircuitCommandCenterPreferenceKey.self,
                    value: geometry.frame(in: .named("circuitCommandRetractionSpace")).midY)
            }
        }
        .onPreferenceChange(CircuitCommandCenterPreferenceKey.self) { centreY = $0 }
        .allowsHitTesting(visible)
        .accessibilityHidden(!visible)
    }
}

// Preserve layout while hiding an entire command as soon as it crosses
// the column's visible bounds. No partially clipped glass or tappable remnant.
struct CircuitWholeCommandVisibility: ViewModifier {
    let bounds: ClosedRange<CGFloat>?
    @State private var rect: CGRect = .zero
    private var fits: Bool {
        guard let bounds else { return true }
        return rect.height > 0 && rect.minY >= bounds.lowerBound - 0.5
            && rect.maxY <= bounds.upperBound + 0.5
    }
    func body(content: Content) -> some View {
        content
            .opacity(fits ? 1 : 0)
            .animation(nil, value: fits)
            .background {
                GeometryReader { geometry in
                    Color.clear.onChange(of: geometry.frame(in: .named("circuitMediaSurface")), initial: true) { _, frame in
                        rect = frame
                    }
                }
            }
            .allowsHitTesting(fits)
            .accessibilityHidden(!fits)
    }
}

nonisolated struct CircuitMediaBoundsPreferenceKey: PreferenceKey {
    static let defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        value = nextValue()
    }
}

// ============================================================
// MARK: - Slow monochrome halftone background
// ============================================================

/// Geometry in stable wallpaper coordinates, attached to circuit source space.
/// Only visible cells are drawn. One path; no blur or per-dot SwiftUI views.
nonisolated enum CircuitHalftoneField {
    static func path(size: CGSize, visibleRect: CGRect, time: Double,
                     dotSize: Double, dotSpacing: Double, speed: Double) -> Path {
        let width = Double(size.width), height = Double(size.height)
        guard width > 0, height > 0 else { return Path() }
        guard !visibleRect.isNull, visibleRect.minX.isFinite, visibleRect.maxX.isFinite,
              visibleRect.minY.isFinite, visibleRect.maxY.isFinite else { return Path() }
        // Keep grid spacing fixed during camera motion. Its reference-space
        // density depends on viewport size, never on the current zoom factor.
        let spacing = max(max(4, dotSpacing.isFinite ? dotSpacing : 15), sqrt(width * height / 2600))
        let pointScale = max(0, dotSize.isFinite ? dotSize : 1)
        guard pointScale > 0 else { return Path() }
        let unit = min(width, height)
        let t = time * 0.075 * max(0, speed.isFinite ? speed : 1)
        let ax = width * (0.22 + 0.12 * sin(t))
        let ay = height * (0.24 + 0.10 * cos(t * 0.83))
        let bx = width * (0.77 + 0.10 * cos(t * 0.71 + 1.8))
        let by = height * (0.69 + 0.13 * sin(t * 0.64 + 0.8))
        let cx = width * (0.38 + 0.16 * sin(t * 0.51 + 2.6))
        let cy = height * (0.91 + 0.07 * cos(t * 0.57))
        let radiusA = unit * (0.65 + 0.05 * sin(t * 0.90))
        let radiusB = unit * (0.74 + 0.06 * cos(t * 0.72))
        let radiusC = unit * 0.56
        let inverseA = 1 / (radiusA * radiusA)
        let inverseB = 1 / (radiusB * radiusB)
        let inverseC = 1 / (radiusC * radiusC)
        // Extend the grid outside its original viewport; rotation and zooming
        // out must not reveal the rectangular edge of a wallpaper bitmap.
        let margin = spacing
        let firstRow = Int(floor((Double(visibleRect.minY) - margin) / spacing))
        let lastRow = Int(ceil((Double(visibleRect.maxY) + margin) / spacing))
        let firstColumn = Int(floor((Double(visibleRect.minX) - margin) / spacing))
        let lastColumn = Int(ceil((Double(visibleRect.maxX) + margin) / spacing))
        let count = Double(lastRow - firstRow + 1) * Double(lastColumn - firstColumn + 1)
        // At extreme zoom-out, draw a stable subset of the same world grid.
        let step = max(1, Int(ceil(sqrt(max(1, count / 6000)))))
        let rowStart = Int(floor(Double(firstRow) / Double(step))) * step
        let columnStart = Int(floor(Double(firstColumn) / Double(step))) * step
        var dots = Path()
        for row in stride(from: rowStart, through: lastRow, by: step) {
            let y = (Double(row) + 0.5) * spacing
            for column in stride(from: columnStart, through: lastColumn, by: step) {
                let x = (Double(column) + 0.5) * spacing
                let da = ((x-ax)*(x-ax) + (y-ay)*(y-ay)) * inverseA
                let db = ((x-bx)*(x-bx) + (y-by)*(y-by)) * inverseB
                let dc = ((x-cx)*(x-cx) + (y-cy)*(y-cy)) * inverseC
                let intensity = min(1, 0.90 * exp(-3 * da) + 0.80 * exp(-3 * db) + 0.58 * exp(-3 * dc))
                let radius = min(spacing * 0.48, spacing * (0.018 + 0.31 * intensity * intensity) * pointScale)
                dots.addEllipse(in: CGRect(x: CGFloat(x-radius), y: CGFloat(y-radius),
                    width: CGFloat(radius*2), height: CGFloat(radius*2)))
            }
        }
        return dots
    }
}

struct CircuitHalftoneBackground: View {
    let isVisible: Bool
    var referenceSize: CGSize? = nil
    var camera: CGAffineTransform = .identity
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var origin = Date()

    private var animates: Bool { isVisible && scenePhase == .active && !reduceMotion && CIRCUIT_HALFTONE_SPEED > 0 }

    var body: some View {
        Group {
            if CIRCUIT_HALFTONE_BACKGROUND_ENABLED {
                // The slow field has its own clock. Camera changes are supplied
                // by the scene, using the same presentation values as the track.
                TimelineView(.animation(minimumInterval: 1.0 / 12.0, paused: !animates)) { timeline in
                    let time = reduceMotion ? 0 : max(0, timeline.date.timeIntervalSince(origin))
                    Canvas(opaque: true, colorMode: .nonLinear, rendersAsynchronously: false) { context, size in
                        let rect = CGRect(origin: .zero, size: size)
                        context.fill(Path(rect), with: .color(CIRCUIT_HALFTONE_BACKGROUND_COLOR))
                        let determinant = camera.a * camera.d - camera.b * camera.c
                        let transform = abs(determinant) > 0.00000001 ? camera : CGAffineTransform.identity
                        let visible = rect.applying(transform.inverted())
                        let dots = CircuitHalftoneField.path(size: referenceSize ?? size,
                            visibleRect: visible, time: time, dotSize: CIRCUIT_HALFTONE_DOT_SIZE,
                            dotSpacing: CIRCUIT_HALFTONE_DOT_SPACING, speed: CIRCUIT_HALFTONE_SPEED)
                        context.fill(dots.applying(transform), with: .color(CIRCUIT_HALFTONE_DOT_COLOR))
                        // Darken the centre gently to keep the circuit dominant.
                        context.fill(Path(rect), with: .radialGradient(
                            Gradient(colors: [.black.opacity(0.24), .clear]),
                            center: CGPoint(x: size.width * 0.5, y: size.height * 0.48),
                            startRadius: 0, endRadius: min(size.width, size.height) * 0.68))
                    }
                }
            } else {
                Color.black
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
