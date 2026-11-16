import SwiftUI

struct CircuitDecisionRow: View {
    let item: CircuitPenaltyMessage
    private var colour: Color { item.resolved ? .gray : item.confirmed ? .red : .yellow }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark")
                    .font(.system(size: 13, weight: .black, design: .rounded))
                    .foregroundStyle(colour)
                    .frame(width: 12)
                Text(verbatim: item.drivers.count == 1
                    ? CircuitL10n.format("Car #%lld", item.drivers[0])
                    : CircuitL10n.format("Cars %@", item.drivers.map { "#\($0)" }.joined(separator: " · ")))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                Text(Date(timeIntervalSince1970: item.time), style: .time)
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(verbatim: CircuitL10n.decisionStatus(item.statusTitle) + " · " + CircuitL10n.decisionReason(item.reason))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityHint(CircuitL10n.text(item.message))
    }
}

struct CircuitPenaltiesSheet: View {
    let items: [CircuitPenaltyMessage]
    let driverNumber: Int?
    @State private var showsTrackLimits: Bool
    @Environment(\.dismiss) private var dismiss

    init(items: [CircuitPenaltyMessage], driverNumber: Int? = nil) {
        self.items = items
        self.driverNumber = driverNumber
        let hasLimits = items.contains { $0.isTrackLimits }
        let hasIncidents = items.contains { !$0.isTrackLimits }
        _showsTrackLimits = State(initialValue: driverNumber != nil && (hasLimits || !hasIncidents))
    }
    private var filteredItems: [CircuitPenaltyMessage] {
        items.filter { $0.isTrackLimits == showsTrackLimits }
    }
    private var alternateCount: Int {
        items.filter { $0.isTrackLimits != showsTrackLimits }.count
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    Text(verbatim: CircuitL10n.text(showsTrackLimits ? "Track limits" : "Racing incidents"))
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    if filteredItems.isEmpty {
                        Text(verbatim: CircuitL10n.text(showsTrackLimits
                            ? "No track-limit decisions at this time."
                            : "No racing incidents or decisions at this time."))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    ForEach(Array(filteredItems.reversed())) { item in
                        CircuitDecisionRow(item: item)
                    }
                }.padding(16)
            }
            .navigationTitle(CircuitL10n.text(driverNumber.map { CircuitL10n.format("Car #%lld", $0) } ?? "Race decisions"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showsTrackLimits.toggle()
                    } label: {
                        Text(verbatim: CircuitL10n.format("%@ (%lld)", CircuitL10n.text(showsTrackLimits ? "Incidents" : "Track limits"), alternateCount))
                            .font(.caption)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(CircuitL10n.text("Done")) { dismiss() }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Three independent arc segments; no animation clock or per-frame history scan.
struct CircuitDriverAlertBadge: View {
    let alert: CircuitDriverAlert?
    var interactive: Bool = false
    var driverNumber: Int?
    var trackLimitCount: Int = 0
    var messages: [CircuitPenaltyMessage] = []
    @State private var presented = false

    private var iconColour: Color {
        guard let alert else { return .gray }
        return alert.confirmed ? .red : .yellow
    }
    var body: some View {
        ZStack {
            ForEach(0..<3, id: \.self) { segment in
                Circle()
                    .trim(from: CGFloat(segment) / 3 + 0.018, to: CGFloat(segment + 1) / 3 - 0.018)
                    .stroke(segment < min(max(trackLimitCount, 0), 3) ? Color.red : Color.gray.opacity(0.4),
                        style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Image(systemName: "exclamationmark")
                .font(.system(size: 11, weight: .black, design: .rounded))
                .foregroundStyle(iconColour)
        }
        .padding(3)
        .frame(width: interactive ? 28 : 20, height: interactive ? 28 : 20)
        .contentShape(Rectangle())
        .highPriorityGesture(TapGesture().onEnded { presented = true },
            including: interactive ? .all : .none)
        .sheet(isPresented: $presented) {
            CircuitPenaltiesSheet(items: messages, driverNumber: driverNumber)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .accessibilityLabel([
            driverNumber.map { CircuitL10n.format("Car #%lld", $0) } ?? "",
            CircuitL10n.trackLimits(max(0, trackLimitCount)),
            alert.map { CircuitL10n.alertMessage($0.message) } ?? CircuitL10n.text("No active racing incident.")
        ].filter { !$0.isEmpty }.joined(separator: ". "))
        .accessibilityAddTraits(interactive ? .isButton : [])
        .accessibilityAction { if interactive { presented = true } }
    }
}


/// Hollow gray dots fill red from the team marker upwards.
struct CircuitTrackLimitDots: View {
    let count: Int
    let teamColour: Color
    var body: some View {
        Circle().fill(teamColour).frame(width: 5, height: 5)
            .overlay(alignment: .bottom) {
                VStack(spacing: 2) {
                    ForEach((0..<3).reversed(), id: \.self) { index in
                        Circle()
                            .fill(index < min(max(count, 0), 3) ? Color.red : Color.clear)
                            .overlay { Circle().strokeBorder(index < min(max(count, 0), 3)
                                ? Color.red : Color.gray.opacity(0.7), lineWidth: 0.8) }
                            .frame(width: 4, height: 4)
                    }
                    Circle().fill(teamColour).frame(width: 5, height: 5)
                }
            }
            .accessibilityLabel(CircuitL10n.trackLimits(max(0, count)))
    }
}

/// Informative only: taps continue to select / expand the surrounding card.
struct CircuitCompactDriverPenaltyIndicator: View {
    let alert: CircuitDriverAlert?
    let seconds: Int
    private var colour: Color {
        if seconds > 0 { return .red }
        guard let alert else { return .gray }
        return alert.confirmed ? .red : .yellow
    }
    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "exclamationmark")
                .font(.system(size: 8, weight: .black, design: .rounded))
            if seconds > 0 {
                Text(verbatim: CircuitL10n.text("+\(seconds)s")).font(.system(size: 8, weight: .bold, design: .monospaced))
                    .fixedSize()
            }
        }
        .foregroundStyle(colour)
        .allowsHitTesting(false)
        .accessibilityLabel(seconds > 0 ? CircuitL10n.format("+%lld seconds pending penalty", seconds)
            : alert.map { CircuitL10n.alertMessage($0.message) } ?? CircuitL10n.text("No active penalty"))
    }
}
