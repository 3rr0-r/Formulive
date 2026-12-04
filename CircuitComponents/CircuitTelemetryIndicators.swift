import SwiftUI

nonisolated enum CircuitDRSState: Equatable {
    case unavailable, available, open, unknown

    init(code: Int?) {
        switch code {
        case 0, 1: self = .unavailable
        case 8: self = .available
        case 10, 12, 14: self = .open
        default: self = .unknown
        }
    }
    var highlighted: Bool { self == .available || self == .open }
    var accessibilityValue: String {
        switch self {
        case .unavailable: return "OFF"
        case .available: return "AVAILABLE"
        case .open: return "OPEN"
        case .unknown: return "unknown"
        }
    }
}

/// Evaluate a gap at the detection line; actual electrical deployment is not
/// provided by the telemetry feed.
nonisolated enum CircuitOvertakeEstimate {
    static func available(position: Int?, gap: Double?) -> Bool? {
        guard let position, position > 0 else { return nil }
        if position == 1 { return false }
        guard let gap, gap.isFinite, gap >= 0 else { return nil }
        return gap < 1
    }
}

struct CircuitDRSWingIndicator: View {
    let code: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var state: CircuitDRSState { CircuitDRSState(code: code) }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: "DRS")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
            ZStack {
                // Both blades are inclined when shut. The upper flap opens
                // horizontally; the lower blade stays at its original angle.
                Capsule()
                    .frame(width: 30, height: 4)
                    .rotationEffect(.degrees(-22))
                    .offset(y: 6)
                Capsule()
                    .frame(width: 30, height: 4)
                    .rotationEffect(.degrees(state == .open ? 0 : -22), anchor: .center)
                    .offset(y: -6)
            }
            .foregroundStyle(state.highlighted ? Color.green : Color.gray)
            .frame(width: 40, height: 24)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: state)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("DRS")
        .accessibilityValue(CircuitL10n.text(state.accessibilityValue))
    }
}

struct CircuitOvertakeIndicator: View {
    let estimatedAvailable: Bool?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // One gentle 1.5 s sweep followed by a 2 s rest.
    private let sweepDuration = 1.5
    private let restDuration = 2.0

    private func arrows(highlightPosition: Double?) -> some View {
        HStack(spacing: 1) {
            ForEach(0..<3, id: \.self) { index in
                let strength = highlightPosition.map { max(0, 1 - abs($0 - Double(index))) } ?? 0
                Image(systemName: "chevron.right")
                    .font(.system(size: 20, weight: .heavy))
                    .foregroundStyle(estimatedAvailable == true
                        ? Color(red: 0.20 + 0.12 * strength,
                                green: 0.80 + 0.07 * strength,
                                blue: 0.36 + 0.10 * strength)
                        : Color.gray)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(height: 24)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: CircuitL10n.text("OVERTAKE · EST."))
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .lineLimit(1).minimumScaleFactor(0.7)
            if estimatedAvailable == true, scenePhase != .background, !reduceMotion {
                // The highlight enters and leaves outside the three arrows,
                // so resetting its position is invisible. The constant final
                // keyframe is the pause: all arrows keep their normal green.
                KeyframeAnimator(initialValue: -1.0) { position in
                    arrows(highlightPosition: position)
                } keyframes: { _ in
                    LinearKeyframe(3.0, duration: sweepDuration)
                    MoveKeyframe(-1.0)
                    LinearKeyframe(-1.0, duration: restDuration)
                }
            } else {
                arrows(highlightPosition: nil)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CircuitL10n.text("Overtake Mode (estimated)"))
        .accessibilityValue(CircuitL10n.text(estimatedAvailable.map {
            $0 ? "Estimated available" : "Estimated unavailable"
        } ?? "unknown"))
        .accessibilityHint(CircuitL10n.text("Estimate latched at the last OT D crossing, not actual activation."))
    }
}
