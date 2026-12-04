// CircuitSheets.swift — extracted from CircuitView(3).swift
import SwiftUI
import Foundation
import UIKit
import CryptoKit

struct CircuitFactsCellGlass: ViewModifier {
    @Environment(\EnvironmentValues.circuitDuoClearGlass) private var usesClearGlass: Bool
    @Environment(\.circuitPanelCellScale) private var cellScale
    @Environment(\.circuitPanelCellAnchor) private var cellAnchor
    @Environment(\.circuitPanelCellOpacity) private var cellOpacity
    let radius: CGFloat
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if usesClearGlass {
                // Le verre est construit avant le contenu : il diffuse la
                // scène derrière la cellule, jamais ses textes ni ses boutons.
                ZStack {
                    GlassEffectContainer(spacing: 0) {
                        RoundedRectangle(cornerRadius: radius)
                            .fill(Color.black.opacity(CircuitDuoGlassStyle.cellBackdropOpacity))
                            .glassEffect(.clear.tint(.white.opacity(CircuitDuoGlassStyle.cellTintOpacity)),
                                         in: RoundedRectangle(cornerRadius: radius))
                    }
                    .scaleEffect(cellScale, anchor: cellAnchor)
                    .opacity(cellOpacity)

                    content
                        .scaleEffect(cellScale, anchor: cellAnchor)
                        .opacity(cellOpacity)
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                content.glassEffect(.regular, in: RoundedRectangle(cornerRadius: radius))
            }
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius))
        }
    }
}

struct CircuitFactsMenuGlassBackground: View {
    @Environment(\EnvironmentValues.circuitDuoClearGlass) private var usesClearGlass: Bool
    @ViewBuilder
    var body: some View {
        if #available(iOS 26.0, *) {
            if usesClearGlass {
                GlassEffectContainer(spacing: 0) {
                    RoundedRectangle(cornerRadius: 30, style: .continuous)
                        .fill(Color.black.opacity(CircuitDuoGlassStyle.panelBackdropOpacity))
                        .glassEffect(.clear, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
                }
            } else {
                RoundedRectangle(cornerRadius: 30, style: .continuous)
                    .fill(Color.clear)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
            }
        } else {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(.ultraThinMaterial)
        }
    }
}

struct CircuitFactsGlassGroup<Content: View>: View {
    @Environment(\.circuitDuoClearGlass) private var usesClearGlass
    private let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    @ViewBuilder
    var body: some View {
        if usesClearGlass {
            // Chaque fond Duo possède son propre conteneur. Les textes restent
            // hors de la passe de composition/réfraction du verre.
            content
        } else if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 0) { content }
        } else {
            content
        }
    }
}

// Liquid Glass for menu labels and the existing filter button.
// Requires the Xcode 26 SDK; older iOS versions use material.
struct CircuitControlGlass<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.circuitDuoClearGlass) private var usesClearGlass

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            if usesClearGlass {
                content
                    .foregroundStyle(.white)
                    .glassEffect(.clear.interactive(), in: shape)
            } else {
                content.glassEffect(.regular.interactive(), in: shape)
            }
        } else {
            content.background(.ultraThinMaterial, in: shape)
        }
    }
}

// ============================================================
// MARK: - SESSION STANDINGS BOTTOM SHEET / TEMPORARY PREVIEW
// ============================================================

enum CircuitStandingsColumn: String, CaseIterable, Identifiable, Hashable {
    case interval, tyres, more
    var id: String { rawValue }
    var title: String {
        switch self {
        case .interval: return "Interval"
        case .tyres: return "Tire / Tire age"
        case .more: return "More"
        }
    }
    var header: String {
        switch self {
        case .interval: return "Interval"
        case .tyres: return "Tire"
        case .more: return "More"
        }
    }
    var icon: String {
        switch self {
        case .interval: return "stopwatch"
        case .tyres: return "circle.circle"
        case .more: return "ellipsis"
        }
    }
}

struct CircuitStandingsPreviewRow: Identifiable, Sendable {
    let driverNumber: Int
    let position: Int?
    let name: String
    let team: String
    let teamColour: String
    let interval: String?
    let compound: String?
    let tyreAge: Int?
    let stint: Int?
    let lap: Int?
    let speed: Int?
    let lastLap: String?
    let pitStops: Int?
    let drs: Bool?
    var intervalTitle: String = "to car ahead"
    var id: Int { driverNumber }

    // All names, teams, order and measurements below are fictional.
    // This array is exclusively used by the explicitly labelled preview.
    static let demo: [CircuitStandingsPreviewRow] = {
        let names = [
            "Alex Martin", "Jules Laurent", "Leo Moreau", "Noah Bernard",
            "Ethan Parker", "Luca Rossi", "Theo Wilson", "Oscar Silva",
            "Adam Leroy", "Hugo Costa", "Max Turner", "Nico Keller",
            "Louis Petit", "Victor Lee", "Arthur James", "Enzo Meyer",
            "Felix Novak", "Tom Dubois", "Milan Clark", "Paul Evans",
            "Sacha Weber", "Eliot Brown"
        ]
        let teams = ["Orion Racing", "Nova Motorsport", "Atlas GP", "Pulse Racing",
                     "Apex Motorsport", "Vega GP", "Comet Racing", "Zenith GP",
                     "Falcon Motorsport", "Aurora Racing", "Vertex GP"]
        let colours = ["00D2BE", "FF8000", "E8002D", "3671C6", "229971",
                       "64C4FF", "A259FF", "B6BABD", "52E252", "FF87BC", "FFD447"]
        let compounds = ["M", "H", "S", "M", "I", "H", "S", "M", "W", "H", "M"]
        return names.enumerated().map { index, name in
            let teamIndex = index / 2
            let gap = 0.48 + Double((index * 317) % 2900) / 1000
            return CircuitStandingsPreviewRow(
                driverNumber: 10 + index,
                position: index + 1,
                name: name,
                team: teams[teamIndex],
                teamColour: colours[teamIndex],
                interval: index == 0 ? "LEADER" : String(format: "+%.3f", gap),
                compound: compounds[index % compounds.count],
                tyreAge: 3 + (index * 7) % 27,
                stint: 1 + index % 3,
                lap: 18 - index / 8,
                speed: 288 + (index * 11) % 49,
                lastLap: String(format: "1:%02d.%03d", 31 + index % 6, (index * 173 + 284) % 1000),
                pitStops: index % 3,
                drs: index % 3 == 0
            )
        }
    }()

    static func actual(_ row: CircuitReplayStanding) -> CircuitStandingsPreviewRow {
        CircuitStandingsPreviewRow(
            driverNumber: row.driverNumber, position: row.position,
            name: row.name, team: row.teamName ?? "Team unavailable",
            teamColour: row.teamColour ?? "FFFFFF",
            interval: row.interval, compound: row.compound, tyreAge: row.tyreAge, stint: row.stint,
            lap: row.lap, speed: row.speed, lastLap: row.lastLap, pitStops: row.pitStops, drs: row.drs,
            intervalTitle: row.intervalTitle
        )
    }
}

struct CircuitSessionStandingsSheet: View {
    @Environment(\.circuitDuoClearGlass) private var isDuoPanel
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppPreferenceKey.distance) private var distanceUnit = AppDistanceUnit.kilometres
    let circuitName: String
    let sessionTitle: String
    let elapsed: String
    let followsLive: Bool
    @Binding var rows: [CircuitReplayStanding]
    @Binding var column: CircuitStandingsColumn
    let isLoading: Bool
    let error: String?
    @Binding var detent: PresentationDetent
    let retry: () -> Void

    let followableDrivers: Set<Int>
    let followDriver: (Int) -> Void
    let sessionKey: Int
    let replayDate: Date?
    let driverAlerts: [Int: CircuitDriverAlert]
    let trackLimitCounts: [Int: Int]
    let driverDecisionMessages: [Int: [CircuitPenaltyMessage]]
    let penaltyMessages: [CircuitPenaltyMessage]
    @Binding var penaltiesUnread: Bool
    let network: URLSession?
    @State private var tyreDriver: CircuitStandingsPreviewRow?
    @State private var standingsScrollHeight: CGFloat = 0

    // Real standings by default. A clearly labelled preview remains optional.
    @State private var usesDemoData = false

    private var displayedRows: [CircuitStandingsPreviewRow] {
        usesDemoData ? CircuitStandingsPreviewRow.demo : rows.map { CircuitStandingsPreviewRow.actual($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                if !isDuoPanel {
                    header
                }
            }
            .contentShape(Rectangle())
            .highPriorityGesture(standingsHeaderDragGesture)
            .accessibilityAction(named: Text(verbatim: CircuitL10n.text("Expand standings"))) {
                AppHaptics.shared.play(.tap)
                expandStandingsSheet()
            }

            ScrollView {
                CircuitFactsGlassGroup {
                    LazyVStack(spacing: 6) {
                        if !usesDemoData, let error {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(verbatim: CircuitL10n.text(error)).font(.footnote)
                                Button(CircuitL10n.text("Retry"), action: { AppHaptics.shared.play(.tap); retry() })
                                    .font(.footnote.weight(.semibold))
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .modifier(CircuitFactsCellGlass(radius: 18))
                        }

                        CircuitLoadingStatus(label: "Loading standings…",
                            isLoading: !usesDemoData && isLoading && rows.isEmpty)
                            .padding(!usesDemoData && isLoading && rows.isEmpty ? 24 : 0)

                        ForEach(displayedRows) { row in
                            driverBubble(row)
                                .modifier(CircuitPanelScrollEffect(enabled: isDuoPanel,
                                    viewportHeight: standingsScrollHeight))
                        }

                        if !usesDemoData && !isLoading && rows.isEmpty && error == nil {
                            Text(verbatim: CircuitL10n.text("No positions available at this time."))
                                .font(.footnote).foregroundStyle(.secondary)
                                .padding(20)
                        }

                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 30)
                    .animation(.easeInOut(duration: 0.4), value: displayedRows.map(\.driverNumber))
                }
            }.appScrollHaptics(axis: .vertical)
            .scrollBounceBehavior(.basedOnSize)
            .scrollClipDisabled(isDuoPanel)
            .coordinateSpace(name: "circuitPanelListScroll")
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if abs(height - standingsScrollHeight) > 0.5 { standingsScrollHeight = height }
            }
        }
        .background {
            CircuitFactsMenuGlassBackground().ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
        .tint(.white)
        .sheet(item: $tyreDriver) { driver in
            CircuitWeekendTyreSheet(driver: driver, sessionKey: sessionKey,
                replayDate: replayDate, network: network)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                standingsColumnMenu
                Spacer(minLength: 0)
                Button {
                    AppHaptics.shared.play(.tap)
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .modifier(CircuitControlGlass(shape: Circle()))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(CircuitL10n.text("Close"))
            }
            if usesDemoData {
                Label(CircuitL10n.text("PREVIEW · FICTIONAL DATA"), systemImage: "eye")
                    .font(.system(size: 10, weight: .bold)).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 8)
    }

    private var standingsColumnMenu: some View {
        AppHapticMenu(items: [
            .section("columns", CircuitStandingsColumn.allCases.map { option in
                AppHapticMenuItem(id: String(describing: option), title: CircuitL10n.text(option.title),
                    symbol: option.icon, selected: column == option) { column = option }
            }),
            .section("preview", [AppHapticMenuItem(id: "preview", title: "Preview — fictional data",
                selected: usesDemoData) { usesDemoData.toggle() }])
        ],
            accessibilityTitle: CircuitL10n.text("Filter standings information")) {
            Image(systemName: "line.3.horizontal.decrease")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 36, height: 36)
                .modifier(CircuitControlGlass(shape: Circle()))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CircuitL10n.text("Filter standings information"))
    }


    private var standingsHeaderDragGesture: some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                let vertical = value.translation.height
                guard abs(vertical) > abs(value.translation.width) * 1.15 else { return }
                if vertical < -18 {
                    expandStandingsSheet()
                }
            }
            .onEnded { value in
                let vertical = value.translation.height
                guard abs(vertical) > abs(value.translation.width) * 1.15 else { return }
                if vertical < -18 || value.predictedEndTranslation.height < -40 {
                    expandStandingsSheet()
                } else if vertical > 36, detent == .large {
                    AppHaptics.shared.play(.snap)
                    withAnimation(.easeInOut(duration: 0.25)) { detent = .medium }
                }
            }
    }

    private func expandStandingsSheet() {
        guard detent != .large else { return }
        AppHaptics.shared.play(.snap)
        withAnimation(.easeInOut(duration: 0.25)) { detent = .large }
    }

    private func driverBubble(_ row: CircuitStandingsPreviewRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                Text(verbatim: CircuitL10n.text(row.position.map { String($0) } ?? "—"))
                    .contentTransition(.numericText())
                    .font(.system(size: 25, weight: .bold, design: .rounded))
                    .foregroundStyle(row.position == 1 ? Color.yellow : Color.white)
                    .frame(width: 46, alignment: .leading)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(verbatim: row.name)
                            .font(.system(size: 16, weight: .semibold))
                            .lineLimit(1).minimumScaleFactor(0.65)
                        CircuitDriverAlertBadge(alert: usesDemoData ? nil : driverAlerts[row.driverNumber], interactive: true,
                            driverNumber: row.driverNumber,
                            trackLimitCount: usesDemoData ? 0 : trackLimitCounts[row.driverNumber] ?? 0,
                            messages: usesDemoData ? [] : driverDecisionMessages[row.driverNumber] ?? [])
                    }
                    HStack(spacing: 6) {
                        Circle()
                            .fill(Color(uiColor: UIColor(hex: row.teamColour)))
                            .frame(width: 5, height: 5)
                        Text(verbatim: CircuitL10n.text("#\(row.driverNumber) · " + row.team))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                primaryInfo(row)
                    .frame(width: 72, alignment: .trailing)
                Button {
                    AppHaptics.shared.play(.tap)
                    followDriver(row.driverNumber)
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 30, height: 36)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(usesDemoData || !followableDrivers.contains(row.driverNumber))
                .accessibilityLabel(CircuitL10n.format("Follow %@", row.name))
            }

            if column == .tyres {
                HStack(spacing: 8) {
                    detailPill("Stint", value: row.stint.map { String($0) } ?? "—")
                    detailPill("Tire age", value: row.tyreAge.map { "\($0) laps" } ?? "—")
                }
            } else if column == .more {
                HStack(spacing: 8) {
                    detailPill("Lap", value: row.lap.map { String($0) } ?? "—")
                    detailPill("Last lap", value: row.lastLap ?? "—")
                }
                HStack(spacing: 8) {
                    detailPill("Pit stops", value: row.pitStops.map { String($0) } ?? "—")
                    detailPill("DRS", value: row.drs.map { $0 ? "ON" : "OFF" } ?? "—")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .modifier(CircuitFactsCellGlass(radius: 20))
        .contentShape(Rectangle())
        .onTapGesture {
            AppHaptics.shared.play(.tap)
            if column == .tyres && !usesDemoData { openTyres(row) }
        }
        .accessibilityAction(named: Text(verbatim: CircuitL10n.text("Weekend tyre sets"))) {
            AppHaptics.shared.play(.tap)
            if column == .tyres && !usesDemoData { openTyres(row) }
        }
        .accessibilityElement(children: .contain)
    }

    @Environment(\.circuitDuoFactsRouter) private var duoRouter

    private func openTyres(_ row: CircuitStandingsPreviewRow) {
        if isDuoPanel, let duoRouter {
            withAnimation(.easeInOut(duration: 0.3)) { duoRouter.tyreDriver = row }
        } else {
            tyreDriver = row
        }
    }

    @ViewBuilder
    private func primaryInfo(_ row: CircuitStandingsPreviewRow) -> some View {
        switch column {
        case .interval:
            VStack(alignment: .trailing, spacing: 4) {
                Text(verbatim: CircuitL10n.text(row.interval ?? "—"))
                    .contentTransition(.numericText())
                    .animation(.easeInOut(duration: 0.2), value: row.interval)
                    .font(.system(size: 16, weight: .bold, design: .monospaced))
                    .lineLimit(1).minimumScaleFactor(0.65)
                if row.position != 1 {
                    Text(verbatim: CircuitL10n.text(row.intervalTitle))
                        .lineLimit(1)
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.45))
                }
            }
        case .tyres:
            HStack(spacing: 7) {
                Text(verbatim: CircuitL10n.text(row.compound ?? "—"))
                    .font(.system(size: 15, weight: .heavy, design: .rounded))
                    .foregroundStyle(tyreColour(row.compound))
                    .frame(width: 30, height: 30)
                    .background(Color.black.opacity(0.35), in: Circle())
                    .overlay(Circle().strokeBorder(tyreColour(row.compound), lineWidth: 2))
                Text(verbatim: row.tyreAge.map(CircuitL10n.laps) ?? "—")
                    .font(.system(size: 11, weight: .semibold))
                    .multilineTextAlignment(.trailing)
            }
        case .more:
            VStack(alignment: .trailing, spacing: 3) {
                Text(verbatim: distanceUnit.speedText(row.speed.map { Double($0) }))
                    .font(.system(size: 20, weight: .bold, design: .rounded))
                Text(verbatim: distanceUnit.speedSymbol)
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.5))
            }
        }
    }

    private func detailPill(_ title: String, value: String) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: CircuitL10n.text(title)).foregroundStyle(.white.opacity(0.45))
            Text(verbatim: CircuitL10n.text(value)).fontWeight(.semibold)
        }
        .font(.system(size: 10))
        .lineLimit(1).minimumScaleFactor(0.7)
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06), in: Capsule())
    }

    private func tyreColour(_ compound: String?) -> Color {
        switch compound {
        case "S": return .red
        case "M": return .yellow
        case "H": return .white
        case "I": return .green
        case "W": return .blue
        default: return .gray
        }
    }
}

/// Weekend inventory is an estimate: the feed has ages, not unique tyre-set IDs.
struct CircuitWeekendTyreSheet: View {
    let driver: CircuitStandingsPreviewRow
    let sessionKey: Int
    let replayDate: Date?
    let network: URLSession?
    @State private var snapshot: CircuitWeekendTyreSnapshot?
    @State private var loadedDate: Date?
    @State private var loadedScope: ObjectIdentifier?
    @State private var message: String?
    @State private var loading = false
    @State private var expandedSets: Set<String> = []
    @State private var tyreScrollHeight: CGFloat = 0
    @Environment(\.circuitDuoClearGlass) private var isDuoPanel

    private var requestID: String {
        "\(sessionKey)|\(driver.driverNumber)|\(Int((replayDate ?? .distantPast).timeIntervalSince1970 / 5))|\(network.map { String(describing: ObjectIdentifier($0)) } ?? "none")"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !isDuoPanel {
                    Text(verbatim: driver.name).font(.title2.bold())
                }
                CircuitLoadingStatus(label: "Loading weekend…", isLoading: loading && snapshot == nil)
                if let message { Text(verbatim: CircuitL10n.text(message)).font(.footnote).foregroundStyle(.secondary) }
                if let snapshot, loadedScope == network.map({ ObjectIdentifier($0) }),
                   let loadedDate, let replayDate, loadedDate <= replayDate {
                    if !snapshot.allocation_known {
                        Text(verbatim: CircuitL10n.text("Historical dry allocation varies by driver; only observed dry sets are listed."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !snapshot.missing_sessions.isEmpty {
                        Text(verbatim: CircuitL10n.format("Incomplete archive: %@", snapshot.missing_sessions.map(CircuitL10n.text).joined(separator: ", ")))
                            .font(.caption).foregroundStyle(.orange)
                    }
                    ForEach(snapshot.sets.filter { $0.fitted }) { tyre in
                        compoundHeader(tyre.compound)
                        tyreCard(tyre)
                    }
                    ForEach(["SOFT", "MEDIUM", "HARD", "INTERMEDIATE", "WET"], id: \.self) { compound in
                        let sets = snapshot.sets.filter { $0.compound == compound && !$0.fitted }
                        if !sets.isEmpty {
                            compoundHeader(compound)
                            ForEach(sets) { tyre in tyreCard(tyre) }
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }.appScrollHaptics(axis: .vertical)
        .scrollClipDisabled(isDuoPanel)
        .coordinateSpace(name: "circuitPanelListScroll")
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if abs(height - tyreScrollHeight) > 0.5 { tyreScrollHeight = height }
        }
        .background { CircuitFactsMenuGlassBackground().ignoresSafeArea() }
        .preferredColorScheme(.dark).foregroundStyle(.white)
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .task(id: requestID) {
            guard let network, let replayDate else {
                snapshot = nil; message = "Weekend history unavailable with the current source."; return
            }
            let scope = ObjectIdentifier(network)
            if loadedScope != scope || (loadedDate.map { $0 > replayDate } ?? false) { snapshot = nil }
            loading = true
            defer { loading = false }
            do {
                let service = CircuitFollowTimingService(network: network)
                let value = try await service.tyreSets(session: sessionKey, driver: driver.driverNumber,
                    before: replayDate, baseURL: CircuitLiveTimingConfig.baseURL)
                try Task.checkCancellation()
                snapshot = value; loadedDate = replayDate; loadedScope = scope
                message = value == nil ? "Weekend history unavailable with the current source." : nil
            } catch {
                if !Task.isCancelled { snapshot = nil; message = "Weekend history unavailable: " + error.localizedDescription }
            }
        }
    }

    private func color(_ compound: String) -> Color {
        switch compound {
        case "SOFT": return .red
        case "MEDIUM": return .yellow
        case "HARD": return .white
        case "INTERMEDIATE": return .green
        default: return .blue
        }
    }

    private func reference(_ compound: String) -> (Double, String)? {
        switch compound {
        case "SOFT": return (15, "approx. 10–15 laps")
        case "MEDIUM": return (25, "approx. 15–25 laps")
        case "HARD": return (50, "approx. 25–50+ laps")
        default: return nil
        }
    }

    private func compoundHeader(_ compound: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: CircuitL10n.compound(compound).capitalized)
                .font(.headline)
            Spacer(minLength: 4)
            if let life = reference(compound) {
                Text(verbatim: CircuitL10n.text(life.1))
                    .font(.caption2).foregroundStyle(.gray)
                    .multilineTextAlignment(.trailing)
            }
        }
        .padding(.top, 6)
    }

    // Les teintes du détail et les segments de la barre partagent le même indice.
    private func usageColor(_ index: Int, count: Int, compound: String) -> Color {
        let t = count > 1 ? Double(index) / Double(count - 1) : 0.5
        // Couleurs assez claires pour rester lisibles sur le verre sombre.
        switch compound {
        case "SOFT":
            return Color(red: 1, green: 0.66 - 0.34 * t, blue: 0.69 - 0.31 * t)
        case "MEDIUM":
            return Color(red: 1, green: 0.91 - 0.29 * t, blue: 0.42 - 0.12 * t)
        case "HARD":
            return Color(white: 0.94 - 0.28 * t)
        case "INTERMEDIATE":
            return Color(red: 0.64 - 0.24 * t, green: 0.96 - 0.18 * t, blue: 0.66 - 0.12 * t)
        case "WET":
            return Color(red: 0.65 - 0.22 * t, green: 0.84 - 0.16 * t, blue: 1)
        default:
            return Color(white: 0.94 - 0.28 * t)
        }
    }

    private func usageBar(_ tyre: CircuitWeekendTyreSet, expanded: Bool) -> some View {
        let capacity = max(1, max(reference(tyre.compound)?.0 ?? 0, Double(tyre.total_laps)))
        return Canvas { context, size in
            let track = CGRect(origin: .zero, size: size)
            context.fill(Path(roundedRect: track, cornerRadius: size.height / 2),
                         with: .color(.white.opacity(0.12)))
            let usedWidth = size.width * min(1, Double(max(0, tyre.total_laps)) / capacity)
            context.fill(Path(CGRect(x: 0, y: 0, width: usedWidth, height: size.height)),
                         with: .color(color(tyre.compound)))
        }
        .overlay {
            // Cette couche reste montée : son opacité s'interpole réellement,
            // contrairement au changement immédiat des couleurs dans Canvas.
            Canvas { context, size in
                for (index, use) in tyre.uses.enumerated() {
                    let start = min(capacity, Double(max(0, use.start_laps)))
                    let end = min(capacity, Double(max(use.start_laps, use.total_laps)))
                    let rect = CGRect(x: size.width * start / capacity, y: 0,
                                      width: size.width * max(0, end - start) / capacity,
                                      height: size.height)
                    context.fill(Path(rect), with: .color(usageColor(index, count: tyre.uses.count, compound: tyre.compound)))
                }
            }
            .opacity(expanded ? 1 : 0)
            .animation(.easeInOut(duration: 0.25), value: expanded)
        }
        .frame(height: 6)
        .clipShape(Capsule())
        .accessibilityLabel(CircuitL10n.laps(tyre.total_laps))
    }

    private func tyreCard(_ tyre: CircuitWeekendTyreSet) -> some View {
        let expanded = expandedSets.contains(tyre.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(verbatim: CircuitL10n.text(String(tyre.compound.prefix(1))))
                    .font(.system(size: 16, weight: .bold, design: .rounded))
                    .foregroundStyle(color(tyre.compound))
                    .frame(width: 34, height: 34)
                    .overlay(Circle().strokeBorder(color(tyre.compound), lineWidth: 3))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: CircuitL10n.format("Set %@", tyre.id.replacingOccurrences(of: tyre.compound + "-", with: "")))
                            .font(.subheadline.weight(.semibold))
                        if tyre.fitted {
                            HStack(spacing: 4) {
                                Circle().fill(.green).frame(width: 6, height: 6)
                                Text(verbatim: CircuitL10n.text("fitted"))
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(.green)
                        }
                        Spacer(minLength: 4)
                        Text(verbatim: tyre.total_laps == 0
                             ? CircuitL10n.text("New") : CircuitL10n.laps(tyre.total_laps))
                            .font(.caption).monospacedDigit()
                            .foregroundStyle(tyre.total_laps == 0 ? Color.green : Color.white.opacity(0.75))
                    }
                    HStack(spacing: 8) {
                        usageBar(tyre, expanded: expanded)
                        if !tyre.uses.isEmpty {
                            Button {
                                AppHaptics.shared.play(.tap)
                                withAnimation(.easeInOut(duration: 0.25)) {
                                    if expanded { expandedSets.remove(tyre.id) }
                                    else { expandedSets.insert(tyre.id) }
                                }
                            } label: {
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 12, weight: .semibold))
                                    .rotationEffect(.degrees(expanded ? 180 : 0))
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(CircuitL10n.text(expanded ? "Hide sessions" : "Show sessions"))
                            .accessibilityValue(CircuitL10n.text(expanded ? "Expanded" : "Collapsed"))
                        }
                    }
                }
            }
            if expanded {
                VStack(spacing: 10) {
                    ForEach(Array(tyre.uses.enumerated()), id: \.offset) { index, use in
                        HStack(spacing: 8) {
                            Text(verbatim: CircuitL10n.text(use.label))
                                .font(.caption.weight(.semibold))
                            Spacer(minLength: 4)
                            Text(verbatim: CircuitL10n.format("Age %lld → %lld", use.start_laps, use.total_laps))
                                .font(.caption2).foregroundStyle(.secondary)
                            Text(verbatim: "+" + CircuitL10n.laps(max(0, use.total_laps - use.start_laps)))
                                .font(.caption.weight(.semibold)).monospacedDigit()
                                .foregroundStyle(usageColor(index, count: tyre.uses.count, compound: tyre.compound))
                        }
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if tyre.matching == "ambiguous_age" {
                Text(verbatim: CircuitL10n.text("One of several sets with the same age (estimated)."))
                    .font(.caption2).foregroundStyle(.secondary)
            } else if tyre.matching == "unmatched" {
                Text(verbatim: CircuitL10n.text("Earlier usage could not be matched."))
                    .font(.caption2).foregroundStyle(.orange)
            } else if tyre.matching == "allocation_exceeded" {
                Text(verbatim: CircuitL10n.text("Observed beyond reference allocation."))
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
        .padding(14)
        .modifier(CircuitFactsCellGlass(radius: 18))
        .modifier(CircuitPanelScrollEffect(enabled: isDuoPanel,
            viewportHeight: tyreScrollHeight))
    }
}
