import SwiftUI
import UIKit
import Combine
import ThinkingOrbsKit

// Réglages de l'introduction, sans persistance entre deux lancements.
nonisolated enum TechnicalEntranceTiming {
    static let carDuration: TimeInterval = 2.0
    static let materialDuration: TimeInterval = 0.45
    static let timelineStart: TimeInterval = 0.18
    static let tickDelay: TimeInterval = 0.045
    static let tickDuration: TimeInterval = 0.22
    static let labelDuration: TimeInterval = 0.18
    static let totalDuration = carDuration + materialDuration

    static func eased(_ value: Double) -> Double {
        let t = min(1, max(0, value))
        return t * t * (3 - 2 * t)
    }

    static func tickProgress(elapsed: TimeInterval, index: CGFloat) -> CGFloat {
        if elapsed >= totalDuration { return 1 }
        return CGFloat(eased((elapsed - timelineStart - Double(max(0, index)) * tickDelay) / tickDuration))
    }

    static func labelProgress(elapsed: TimeInterval, index: CGFloat) -> Double {
        if elapsed >= totalDuration { return 1 }
        let start = timelineStart + Double(max(0, index)) * tickDelay + tickDuration
        return eased((elapsed - start) / labelDuration)
    }
}

@MainActor
final class TechnicalPageEntrance: ObservableObject {
    // Une seule instance en mémoire : changer d'onglet ne relance pas l'entrée.
    static let shared = TechnicalPageEntrance()

    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var hasStarted = false
    @Published private(set) var calendarResolved = false
    @Published private(set) var timelinePositionReady = false
    private var isActive = false
    private var sequence: Task<Void, Never>?

    var carProgress: Float {
        Float(TechnicalEntranceTiming.eased(elapsed / TechnicalEntranceTiming.carDuration))
    }
    var carOpacity: Double { Double(carProgress) }
    var hasArrived: Bool { elapsed >= TechnicalEntranceTiming.carDuration }
    var isComplete: Bool { elapsed >= TechnicalEntranceTiming.totalDuration }
    var controlsVisible: Bool { hasStarted && elapsed >= 0.08 }
    var materialProgress: CGFloat {
        CGFloat(TechnicalEntranceTiming.eased(
            (elapsed - TechnicalEntranceTiming.carDuration) / TechnicalEntranceTiming.materialDuration))
    }

    func setActive(_ value: Bool) {
        guard isActive != value else { return }
        isActive = value
        if value { runClockIfNeeded() }
        else { sequence?.cancel(); sequence = nil }
    }
    func markCalendarResolved() { if !calendarResolved { calendarResolved = true } }
    func markTimelineReady() { if !timelinePositionReady { timelinePositionReady = true } }

    func startIfNeeded(reduceMotion: Bool) {
        guard !hasStarted else { return }
        hasStarted = true
        if reduceMotion {
            elapsed = TechnicalEntranceTiming.totalDuration
            return
        }
        runClockIfNeeded()
    }

    private func runClockIfNeeded() {
        guard isActive, hasStarted, !isComplete, sequence == nil else { return }
        sequence = Task { @MainActor [weak self] in
            var previous = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                let delta = min(0.1, max(0, now - previous))
                previous = now
                if self.isActive {
                    self.elapsed = min(TechnicalEntranceTiming.totalDuration, self.elapsed + delta)
                }
                if self.isComplete { self.sequence = nil; return }
                do { try await Task.sleep(for: .milliseconds(16)) }
                catch { return }
            }
        }
    }
}

private nonisolated enum TechnicalPUButtonLocation: Hashable {
    case car
    case powerUnits
}

private struct TechnicalPUButtonAnchors: PreferenceKey {
    nonisolated static var defaultValue: [TechnicalPUButtonLocation: Anchor<CGRect>] { [:] }

    nonisolated static func reduce(
        value: inout [TechnicalPUButtonLocation: Anchor<CGRect>],
        nextValue: () -> [TechnicalPUButtonLocation: Anchor<CGRect>]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, next in next })
    }
}

struct F1TechnicalView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var entrance = TechnicalPageEntrance.shared
    @Environment(\.appBottomMenuTrailingSpace) private var appBottomMenuTrailingSpace
    @Environment(\.appBottomMenuBottomSpace) private var appBottomMenuBottomSpace
    @Environment(\.appBottomControlsOffset) private var appBottomControlsOffset
    private let technicalHorizontalMargin: CGFloat = 8
    private let technicalTopMargin: CGFloat = 4
    /// Barre latérale (Duo) : même marge que les autres pages, mesurée depuis le coin de l'écran.
    @Environment(\.appDuoControlsMargin) private var duoMargin
    private let technicalBottomMargin: CGFloat = 16
    var isActive: Bool = true
    var showsTimeline: Bool = TechnicalTimelineSettings.isVisible
    @StateObject private var sceneState = TechnicalSceneState()
    @StateObject private var updatesState = TechnicalFIAUpdatesState()
    private var document: TechnicalFIAUpdatesDocument? { updatesState.document }
    @State private var dataError: String?
    @AppStorage("technicalSelectedTeam") private var teamID = ""
    @AppStorage(AppPreferenceKey.language) private var language = "system"
    @StateObject private var callout = TechnicalCalloutState()
    @State private var showingPowerUnits = false
    @State private var timelineIsFocused = false
    @State private var timelineDismissalToken = 0
    @State private var timelineTop: CGFloat = 0
    @State private var timelineControlY: CGFloat = 0
    @State private var teamRowWidth: CGFloat = 0
    @State private var teamTrailingWidth: CGFloat = 0
    @ScaledMetric(relativeTo: .headline) private var teamNameFontSize: CGFloat = 17
    @StateObject private var puInventory = TechnicalPUInventoryState()
    @StateObject private var duoControls = TechnicalDuoControlsState()
    @State private var showingOpacitySlider = false
    @State private var usesVerticalToolbar = false
    @State private var technicalViewHeight: CGFloat = 600
    @State private var technicalGlobalFrame: CGRect = .zero
    @State private var duoTimelineFrame: CGRect = .zero
    @State private var duoPreviewIndex = 0
    @State private var duoTimelineScrollOffset: CGFloat = 0
    @State private var duoTimelineIsCondensed = true
    @State private var duoTimelineIsScrolling = false
    @State private var duoCircuitTargetFrame: CGRect = .zero
    @State private var duoTimelineFocusY: CGFloat = 0
    @AppStorage("technicalTranslucentOpacity") private var translucentOpacity = Double(TechnicalCarSettings.unchangedPartsOpacity)
    private var technicalLoading: Bool {
        isActive && dataError == nil && sceneState.error == nil && (sceneState.package == nil || updatesState.isLoading)
    }
    private var team: TechnicalFIAUpdatesTeam? {
        document?.teams.first { $0.id == teamID } ?? document?.teams.first
    }
    private var showsOpacityControls: Bool {
        updatesState.available && !showingPowerUnits && puInventory.progress == 0
    }
    private var canStartEntrance: Bool {
        let timelineReady = !showsTimeline || entrance.timelinePositionReady
            || (entrance.calendarResolved && puInventory.events.isEmpty)
        let updatesReady = puInventory.selectedEventID == nil
            || updatesState.available || updatesState.error != nil
        return isActive && scenePhase != .background && sceneState.package != nil
            && timelineReady && updatesReady
    }
    private var canAdvanceEntrance: Bool {
        isActive && scenePhase != .background && sceneState.package != nil
    }
    private var displayedUnchangedPartsOpacity: CGFloat {
        let destination: CGFloat = updatesState.available ? CGFloat(translucentOpacity) : 1
        return 1 + (destination - 1) * entrance.materialProgress
    }
    var body: some View {
        VStack(spacing: 0) {
            // Au-dessus de la zone voiture (qui peut déborder sous la barre latérale) : les boutons restent atteignables.
            header.zIndex(1)
            if let error = dataError ?? sceneState.error {
                ContentUnavailableView {
                    Label(TechnicalL10n.string("Unable to load"), systemImage: "exclamationmark.triangle")
                } description: { Text(error) } actions: {
                    Button(TechnicalL10n.string("Retry")) {
                        AppHaptics.shared.play(.tap)
                        Task { await load() }
                    }
                }
            } else if let document, let team {
                // Barre latérale : la voiture passe sous la barre au lieu d'être coupée par une bande noire.
                carArea(document: document, team: team)
                    .ignoresSafeArea(.container, edges: usesVerticalToolbar ? .trailing : [])
            } else {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .coordinateSpace(name: "technical-screen")
        .overlay(alignment: .topLeading) {
            GeometryReader { geometry in
                if !usesVerticalToolbar, showsTimeline, timelineControlY > timelineTop, dataError == nil, sceneState.error == nil {
                    // Only the narrow ruler accepts scroll gestures. Its text
                    // extends into the header's circuit row without reserving PU width.
                    TechnicalPUTimeline(state: puInventory, entrance: entrance,
                        teamColor: Color(uiColor: UIColor(technicalHex: team?.colorHex ?? "#B0B0B0")),
                        showsCarUpdates: !showingPowerUnits,
                        displayedEventID: updatesState.loadedEventID,
                        dataLoading: updatesState.isLoading, dataError: updatesState.error,
                        controlY: timelineControlY - timelineTop,
                        dismissalToken: timelineDismissalToken,
                        onInteractionChanged: { timelineIsFocused = $0 })
                        .frame(width: max(88, geometry.size.width - 8 - technicalHorizontalMargin - pilotControlWidth - 12),
                               height: max(80, geometry.size.height - timelineTop))
                        .offset(x: 8, y: timelineTop)
                }
            }
        }
        .technicalDuoToolbar(isVertical: $usesVerticalToolbar, isActive: isActive,
                             revision: duoToolbarRevision, bottomHeight: duoControlsHeight,
                             bottomTools: { duoControlsContent }) { duoToolbarContent }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { technicalViewHeight = $0 }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { technicalGlobalFrame = $0 }
        .overlay(alignment: .topTrailing) {
            if usesVerticalToolbar, showsTimeline { duoTimelineCodes }
        }
        .onChange(of: usesVerticalToolbar, initial: true) { _, value in
            puInventory.usesDuoLayout = value
            if value { syncDuoControls() }
        }
        .onChange(of: duoToolbarRevision, initial: true) { _, _ in
            if usesVerticalToolbar { syncDuoControls() }
        }
        .onChange(of: translucentOpacity) { _, value in
            if usesVerticalToolbar, abs(duoControls.opacity - value) > 0.0001 { duoControls.opacity = value }
        }
        .onChange(of: duoControls.opacity) { _, value in
            if usesVerticalToolbar, abs(translucentOpacity - value) > 0.0001 {
                translucentOpacity = value
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .environment(\.locale, TechnicalL10n.locale)
        .onAppear { entrance.setActive(canAdvanceEntrance) }
        .onChange(of: scenePhase) { _, _ in entrance.setActive(canAdvanceEntrance) }
        .onChange(of: sceneState.package != nil) { _, _ in entrance.setActive(canAdvanceEntrance) }
        .task(id: canStartEntrance) {
            if canStartEntrance { entrance.startIfNeeded(reduceMotion: reduceMotion) }
        }
        .task(id: isActive) { if isActive { await load() } }
        .task(id: "calendar|\(isActive)|\(AppServerConfig.archivesBaseURL)") {
            guard isActive else { return }
            while !Task.isCancelled {
                await puInventory.loadEvents(base: AppServerConfig.archivesBaseURL,
                                             year: TechnicalPUServerConfig.year, preferred: nil)
                entrance.markCalendarResolved()
                do { try await Task.sleep(for: .seconds(TechnicalPUServerConfig.refreshInterval)) }
                catch { break }
            }
        }
        .task(id: "snapshot|\(isActive)|\(puInventory.selectedEventID ?? "")|\(puInventory.events.first(where: { $0.id == puInventory.selectedEventID })?.canShowPowerUnits ?? false)|\(AppServerConfig.archivesBaseURL)") {
            guard isActive, let eventID = puInventory.selectedEventID else { return }
            while !Task.isCancelled {
                await puInventory.load(base: AppServerConfig.archivesBaseURL,
                                       year: TechnicalPUServerConfig.year, eventID: eventID)
                do { try await Task.sleep(for: .seconds(TechnicalPUServerConfig.refreshInterval)) }
                catch { break }
            }
        }
        .task(id: "carUpdates|\(isActive)|\(puInventory.selectedEventID ?? "")|\(puInventory.events.first(where: { $0.id == puInventory.selectedEventID })?.canShowCarUpdates ?? false)|\(AppServerConfig.archivesBaseURL)") {
            guard isActive, let eventID = puInventory.selectedEventID else { return }
            while !Task.isCancelled {
                let present = puInventory.events.first(where: { $0.id == eventID })?.canShowCarUpdates ?? false
                await updatesState.load(base: AppServerConfig.archivesBaseURL, year: TechnicalPUServerConfig.year,
                                        circuit: eventID, hasSubmission: present,
                                        isCurrent: { puInventory.selectedEventID == eventID })
                if let document { await sceneState.loadIfNeeded(document: document) }
                do { try await Task.sleep(for: .seconds(TechnicalPUServerConfig.refreshInterval)) }
                catch { break }
            }
        }
        .onChange(of: puInventory.selectedEventID) { _, _ in callout.reset() }
        .onChange(of: document?.source.sha256) { _, _ in
            callout.reset()
            if let team { puInventory.selectTeam(id: team.id, name: team.name) }
        }
        .onChange(of: teamID) { _, _ in
            callout.reset()
            if let team { puInventory.selectTeam(id: team.id, name: team.name) }
        }
        .onChange(of: isActive) { _, active in
            entrance.setActive(canAdvanceEntrance)
            if !active { callout.reset() }
        }
        .onDisappear { entrance.setActive(false); callout.reset() }
    }
    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                // Keep the loading slot mounted: background refreshes must not
                // shift the title or animate the geometry of the glass controls.
                TechnicalLoadingOrb(isLoading: technicalLoading)
                Spacer(minLength: 8)
                if usesVerticalToolbar, let team {
                    Text(updatesState.available ? updateCountLabel(team.updates.count) : "—")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .contentTransition(.opacity)
                        .opacity(Double(1 - puInventory.progress))
                        .accessibilityHidden(puInventory.progress > 0.95)
                        .animation(.easeInOut(duration: 0.2), value: team.updates.count)
                }
                powerUnitsButtonPlaceholder(.powerUnits)
            }
            // Barre latérale : cette rangée (état de chargement, nombre de mises à jour) ne réserve plus de hauteur ;
            // le sélecteur d'écurie remonte dans le coin haut gauche.
            .frame(height: usesVerticalToolbar ? 0 : nil, alignment: .top)
            .allowsHitTesting(!usesVerticalToolbar)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .named("technical-screen")).maxY
            } action: { value in
                if abs(value - timelineTop) > 0.5 { timelineTop = value }
            }
            if usesVerticalToolbar {
                duoHeader
            } else {
                // Sans titre, les rangées remontent en vue normale et reprennent leur place d'origine en vue PU.
                VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    // Bouton PU en haut à droite (même place qu'en vue PU), sélecteur d'écurie juste à sa gauche.
                    Spacer(minLength: 0)
                    if let document, let team {
                        teamSelector(document: document, team: team)
                            .frame(width: teamButtonWidth(team.name))
                            .offset(y: -58)
                            .appControlEntrance(isVisible: entrance.controlsVisible, index: 0)
                            .allowsHitTesting(entrance.isComplete)
                            .accessibilityHidden(!entrance.isComplete)
                    }
                    powerUnitsButtonPlaceholder(.car).offset(y: -58)
                }
                // Premier pilote : à sa place d'origine (extrémité droite de la rangée), non remonté.
                .overlay(alignment: .trailing) {
                    ZStack(alignment: .trailing) {
                        pilotButton(at: 0)
                            .frame(width: pilotControlWidth * CGFloat(puInventory.progress))
                            .clipped()
                            .opacity(Double(puInventory.progress))
                            .allowsHitTesting(puInventory.progress > 0.9)
                            .accessibilityHidden(!puInventory.isVisible)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { value in
                        if abs(value - teamTrailingWidth) > 0.5 { teamTrailingWidth = value }
                    }
                }
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { value in
                    if abs(value - teamRowWidth) > 0.5 { teamRowWidth = value }
                }
                HStack(spacing: 12) {
                    // This row stays mounted in both modes, below the team/PU row.
                    VStack(alignment: usesVerticalToolbar ? .trailing : .leading, spacing: 2) {
                        Text(currentTimelineEvent?.displayTitle
                             ?? document?.title ?? TechnicalL10n.string("FIA data"))
                            .font(.subheadline.weight(.medium)).lineLimit(1).minimumScaleFactor(0.75)
                            .opacity(showsTimeline ? 0 : 1)
                            .accessibilityHidden(showsTimeline)
                            .onGeometryChange(for: CGFloat.self) { proxy in
                                proxy.frame(in: .named("technical-screen")).midY
                            } action: { value in
                                if abs(value - timelineControlY) > 0.5 { timelineControlY = value }
                            }
                        if let event = currentTimelineEvent,
                           let date = TechnicalPUServerDocument.calendarDate(event.asOfDate) {
                            Text(date, format: .dateTime.day().month(.abbreviated).year())
                                .font(.caption).foregroundStyle(.secondary)
                                .opacity(showsTimeline ? 0 : 1)
                                .accessibilityHidden(showsTimeline)
                        }
                    }
                    .padding(.leading, showsTimeline && !usesVerticalToolbar ? 32 : 0)
                    .frame(maxWidth: usesVerticalToolbar ? .infinity : nil,
                           alignment: usesVerticalToolbar ? .trailing : .leading)
                    if !usesVerticalToolbar { Spacer(minLength: 0) }
                    ZStack(alignment: .trailing) {
                        if !usesVerticalToolbar, let team {
                            Text(updatesState.available ? updateCountLabel(team.updates.count) : "—")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding(.trailing, 8)
                                .opacity(Double(1 - puInventory.progress))
                                .accessibilityHidden(puInventory.isVisible)
                        }
                        pilotButton(at: 1)
                            .frame(width: pilotControlWidth * CGFloat(puInventory.progress))
                            .clipped()
                            .opacity(Double(puInventory.progress))
                            .allowsHitTesting(puInventory.progress > 0.9)
                            .accessibilityHidden(!puInventory.isVisible)
                    }
                }
                }
            }
        }
        .padding(.horizontal, usesVerticalToolbar ? duoMargin : technicalHorizontalMargin)
        .padding(.top, usesVerticalToolbar ? max(0, duoMargin - 10) : technicalTopMargin)
        .padding(.bottom, 8)
        .overlayPreferenceValue(TechnicalPUButtonAnchors.self) { anchors in
            GeometryReader { geometry in
                if !usesVerticalToolbar, let carAnchor = anchors[.car], let puAnchor = anchors[.powerUnits] {
                    let carRect = geometry[carAnchor]
                    let puRect = geometry[puAnchor]
                    let progress = min(1, max(0, CGFloat(puInventory.progress)))

                    // Un seul bouton reste monté pendant tout le changement.
                    // Le déplacement suit la progression existante de la vue PU.
                    powerUnitsButton
                        .appControlEntrance(isVisible: entrance.controlsVisible, index: 1)
                        .allowsHitTesting(entrance.isComplete)
                        .accessibilityHidden(!entrance.isComplete)
                        .position(
                            x: carRect.midX + (puRect.midX - carRect.midX) * progress,
                            y: carRect.midY + (puRect.midY - carRect.midY) * progress
                        )
                        .transition(.identity)
                        .transaction { $0.animation = nil }
                }
            }
        }
    }

    private var duoHeader: some View {
        let progress = CGFloat(puInventory.progress)
        let driverWidth = max(64, min(124, (technicalGlobalFrame.width - 200) / 2))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if let document, let team {
                    teamSelector(document: document, team: team)
                        .frame(width: teamButtonWidth(team.name))
                        .appControlEntrance(isVisible: entrance.controlsVisible, index: 0)
                        // Utilisable dès que le bouton apparaît : il n'a pas à attendre la fin de l'entrée de la voiture.
                        .allowsHitTesting(entrance.controlsVisible)
                }
                HStack(spacing: 8) {
                    pilotButton(at: 0).frame(width: driverWidth)
                    pilotButton(at: 1).frame(width: driverWidth)
                }
                .opacity(Double(progress))
                .offset(x: -8 * (1 - progress))
                .scaleEffect(0.96 + 0.04 * progress, anchor: .leading)
                .allowsHitTesting(progress > 0.9)
                .accessibilityHidden(progress < 0.9)
                Spacer(minLength: 0)
            }
            // Cette zone réserve la place au nom et à la date au-dessus des
            // colonnes. Le texte lui-même reste le même dans l'overlay de frise.
            ZStack(alignment: .topTrailing) {
                Color.clear
                if !showsTimeline {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(currentTimelineEvent?.displayTitle ?? document?.title ?? TechnicalL10n.string("FIA data"))
                            .font(.subheadline.weight(.medium)).lineLimit(1)
                        if let event = currentTimelineEvent,
                           let date = TechnicalPUServerDocument.calendarDate(event.asOfDate) {
                            Text(date, format: .dateTime.day().month(.abbreviated).year())
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .frame(height: duoCircuitReservedHeight)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                if duoCircuitTargetFrame != frame { duoCircuitTargetFrame = frame }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { teamRowWidth = $0 }
    }

    private var duoTimelineHeight: CGFloat {
        // Un cadre fixe évite un second saut natif lorsque l'opacité disparaît.
        max(72, min(240, technicalViewHeight - 212 - 104 - 160))
    }

    private var duoTimelineTopExtension: CGFloat {
        TechnicalTimelineSettings.tickPitch * 2
    }

    private var duoFixedTimelineFocusY: CGFloat {
        // Deux graduations supplémentaires au-dessus, sans abaisser le foyer.
        max(24, duoTimelineHeight / 2 - 20) + duoTimelineTopExtension
    }

    private var duoPowerUnitControlY: CGFloat {
        guard duoCircuitTargetFrame.height > 0, duoTimelineFrame.height > 0 else {
            return max(6 + duoTimelineTopExtension, duoFixedTimelineFocusY - 28)
        }
        // Nom et date dans la réserve au-dessus des en-têtes, sans déplacer
        // la fenêtre native de la frise. Le foyer reste dans cette fenêtre.
        let target = duoCircuitTargetFrame.minY + 10 - duoTimelineFrame.minY
        return max(6 + duoTimelineTopExtension, min(duoFixedTimelineFocusY, target))
    }

    private var duoCircuitReservedHeight: CGFloat {
        // Deux lignes de libellé suffisent. Ne pas agrandir tout l'en-tête
        // depuis les coordonnées de la barre native : ce vide amputait le tableau.
        44
    }

    private func powerUnitsButtonPlaceholder(_ location: TechnicalPUButtonLocation) -> some View {
        Color.clear
            .frame(width: usesVerticalToolbar ? 0 : 48, height: usesVerticalToolbar ? 0 : 48)
            .anchorPreference(key: TechnicalPUButtonAnchors.self, value: .bounds) {
                [location: $0]
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    @ViewBuilder private func pilotButton(at index: Int) -> some View {
        if puInventory.teamDrivers.indices.contains(index) {
            let driver = puInventory.teamDrivers[index]
            let color = Color(uiColor: UIColor(technicalHex: team?.colorHex ?? "#B0B0B0"))
            Button { AppHaptics.shared.play(.tap); puInventory.driverID = driver.id } label: {
                Text(driver.name)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1).minimumScaleFactor(0.75)
                    .foregroundStyle(driver.id == puInventory.driverID ? color : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 10).padding(.vertical, 10)
                    .glassEffect(.regular.interactive(), in: Capsule())
                    .overlay {
                        Capsule().stroke(color.opacity(driver.id == puInventory.driverID ? 0.55 : 0), lineWidth: 1)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityValue(driver.id == puInventory.driverID ? TechnicalL10n.string("Selected") : "")
        } else {
            Color.clear.frame(height: 36).accessibilityHidden(true)
        }
    }

    private var powerUnitsButton: some View {
        Button {
            AppHaptics.shared.play(.tap)
            callout.reset(); showingOpacitySlider = false
            timelineIsFocused = false
            showingPowerUnits.toggle()
            puInventory.setPresented(showingPowerUnits)
        } label: {
            Image(systemName: showingPowerUnits ? "xmark" : "engine.combustion.fill")
                .font(.title3).frame(width: 48, height: 48)
                .glassEffect(.regular.interactive(), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!puInventory.isVisible && (puInventory.isLoading || puInventory.isCalendarLoading) && puInventory.drivers.isEmpty)
        .accessibilityLabel(showingPowerUnits ? TechnicalL10n.string("Return to car") : TechnicalL10n.string("Power unit usage and quotas"))
    }

    private var currentTimelineEvent: TechnicalPUTimelineEvent? {
        puInventory.events.first { $0.id == puInventory.selectedEventID }
    }

    private var pilotControlWidth: CGFloat {
        teamRowWidth > 0 ? min(124, max(88, teamRowWidth * 0.36)) : 124
    }

    private var teamLeadingInset: CGFloat {
        guard showsTimeline && !usesVerticalToolbar else { return 0 }
        return teamRowWidth > 0 ? min(68, teamRowWidth * 0.20) : 68
    }

    private func teamButtonWidth(_ name: String) -> CGFloat? {
        guard teamRowWidth > 0 else { return nil }
        let font = UIFont.systemFont(ofSize: teamNameFontSize, weight: .semibold)
        let nameWidth = ceil((name as NSString).size(withAttributes: [.font: font]).width)
        // Two 8-point gaps, colour dot, chevron and horizontal capsule padding.
        let adornments = CGFloat(9 + 16 + 26) + teamNameFontSize * 0.7
        let natural = nameWidth + adornments + 1
        let available = max(0, teamRowWidth - 48 - teamTrailingWidth - 36)
        return min(natural, available)
    }

    private func teamSelector(document: TechnicalFIAUpdatesDocument, team: TechnicalFIAUpdatesTeam) -> some View {
        AppHapticMenu(items: document.teams.map { item in
            AppHapticMenuItem(id: item.id, title: teamMenuTitle(item), selected: teamID == item.id) {
                teamID = item.id
            }
        },
            accessibilityTitle: TechnicalL10n.string("Choose team")) {
            HStack(spacing: 8) {
                Circle().fill(Color(uiColor: UIColor(technicalHex: team.colorHex))).frame(width: 9, height: 9)
                Text(team.name)
                    .font(.system(size: teamNameFontSize, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .layoutPriority(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: teamNameFontSize * 0.7, weight: .bold))
                    .frame(width: teamNameFontSize * 0.7)
                    .foregroundStyle(.secondary)
            }
            .frame(width: teamButtonWidth(team.name).map { max(0, $0 - 26) }, alignment: .leading)
            .padding(.horizontal, 13).padding(.vertical, 10)
            .glassEffect(.regular.interactive(), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(TechnicalL10n.string("Choose team"))
    }

    private func updateCountLabel(_ count: Int) -> String {
        TechnicalL10n.updates(count)
    }

    private func teamMenuTitle(_ item: TechnicalFIAUpdatesTeam) -> String {
        // Menu latéral étroit : « 2 updates » ferait passer les lignes à la ligne et la liste déborderait de l'écran.
        let count = usesVerticalToolbar ? String(item.updates.count) : updateCountLabel(item.updates.count)
        let title = updatesState.available ? item.name + " · " + count : item.name
        return title.replacingOccurrences(of: " ", with: "\u{00A0}")
    }

    private func carArea(document: TechnicalFIAUpdatesDocument, team: TechnicalFIAUpdatesTeam) -> some View {
        GeometryReader { geometry in
            ZStack {
                if let package = sceneState.package {
                    TechnicalCarScene(package: package, team: team, isActive: isActive,
                                      translucentOpacity: displayedUnchangedPartsOpacity,
                                      entranceProgress: entrance.carProgress,
                                      entranceInProgress: !entrance.hasArrived,
                                      powerUnitInventory: puInventory,
                                      selectedPart: callout.part, selectionToken: callout.selectionToken, selectionFocused: callout.isFocused,
                                      onAnchorChanged: { point in
                                          callout.updateAnchor(point.map { displayedCarPoint($0, size: geometry.size) })
                                      }) { part, point in
                        if part != nil || callout.part != nil { AppHaptics.shared.play(.tap) }
                        if let part {
                            callout.present(part: part, point: displayedCarPoint(point, size: geometry.size), size: geometry.size)
                        } else { callout.dismiss() }
                    }
                    .scaleEffect(duoUpgradeScale)
                    .clipped()
                    .opacity(entrance.carOpacity)
                    .allowsHitTesting(entrance.isComplete)
                    .accessibilityLabel(TechnicalL10n.string("3D car. Drag to rotate, pinch to zoom, tap an opaque part."))
                }
                if let selectedPart = callout.part, let anchor = callout.anchor {
                    let updates = team.updates(for: selectedPart)
                    if !updates.isEmpty {
                        let dot = anchor
                        let selectionToken = callout.selectionToken
                        let placement = TechnicalCalloutPlacement(size: geometry.size,
                            preferredCentre: callout.preferredCentre, expanded: callout.isExpanded,
                            contentHeight: callout.contentHeight, dot: dot, isDuo: usesVerticalToolbar)
                        ZStack {
                            TechnicalCalloutLine(dot: dot, bubbleEdge: placement.lineEnd, progress: callout.lineProgress)
                                .stroke(.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                                .allowsHitTesting(false)
                            Circle().fill(.white)
                                .frame(width: 6, height: 6)
                                .scaleEffect(callout.dotScale)
                                .position(dot)
                                .allowsHitTesting(false)
                            TechnicalUpdateBubble(updates: updates, isExpanded: $callout.isExpanded,
                                onContentHeightChange: { height in
                                    callout.updateContentHeight(height, for: selectionToken)
                                })
                                .id(selectionToken)
                                .frame(width: placement.width, height: placement.height)
                                .scaleEffect(callout.bubbleScale)
                                .opacity(callout.bubbleOpacity)
                                .position(placement.centre)
                                .allowsHitTesting(callout.bubbleOpacity > 0.9 && callout.isFocused)
                                .accessibilityAction(.escape) { AppHaptics.shared.play(.tap); callout.dismiss() }
                        }
                        .opacity(callout.anchorVisible ? 1 : 0)
                        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: callout.isExpanded)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if showingPowerUnits || puInventory.progress > 0 {
                    TechnicalPUInventoryOverlay(state: puInventory,
                        teamColor: Color(uiColor: UIColor(technicalHex: team.colorHex)))
                }
            }
            .overlay {
                if showingPowerUnits && timelineIsFocused && showsTimeline {
                    // Préserve la fermeture au toucher hors de la timeline,
                    // sans flou ni assombrissement de la scène.
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture {
                            AppHaptics.shared.play(.tap)
                            timelineDismissalToken &+= 1
                            timelineIsFocused = false
                        }
                }
            }
            .overlay(alignment: .bottom) {
                if !showingPowerUnits && puInventory.progress == 0, let error = updatesState.error {
                    Text(error).font(.caption).multilineTextAlignment(.center)
                        .padding(10).frame(maxWidth: 300)
                        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
                        .padding(.horizontal, technicalBottomMargin)
                        .padding(.trailing, appBottomMenuTrailingSpace)
                        .padding(.bottom, technicalBottomMargin + appBottomMenuBottomSpace
                            + (updatesState.available ? 52 : 0))
                        .offset(y: appBottomControlsOffset)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                ZStack(alignment: .bottomTrailing) {
                    if !usesVerticalToolbar && showsOpacityControls {
                        // Replié : réserve le cercle de navigation à droite.
                        // Ouvert : place cette rangée au-dessus de la barre.
                        opacityControls(availableWidth: max(44,
                            geometry.size.width - 2 * technicalBottomMargin
                                - appBottomMenuTrailingSpace))
                            .padding(.trailing, technicalBottomMargin + appBottomMenuTrailingSpace)
                            .padding(.bottom, technicalBottomMargin + appBottomMenuBottomSpace)
                            .offset(y: appBottomControlsOffset)
                            .appControlEntrance(isVisible: entrance.controlsVisible, index: 2)
                            .allowsHitTesting(entrance.isComplete)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: showsOpacityControls)
                .allowsHitTesting(!usesVerticalToolbar && showsOpacityControls)
                .accessibilityHidden(usesVerticalToolbar || !showsOpacityControls)
            }
            .coordinateSpace(name: "technical-car-area")
        }
    }

    private var duoToolbarRevision: String {
        // Instructions séparées et conversions explicites pour éviter une
        // résolution de surcharges trop coûteuse sur un unique tableau.
        var parts: [String] = []
        parts.reserveCapacity(18)
        parts.append(showingPowerUnits ? "1" : "0")
        parts.append(showsOpacityControls ? "1" : "0")
        parts.append(showingOpacitySlider ? "1" : "0")
        parts.append(showsTimeline ? "1" : "0")
        parts.append(entrance.controlsVisible ? "1" : "0")
        parts.append(entrance.isComplete ? "1" : "0")
        parts.append(String(describing: technicalViewHeight))
        parts.append(puInventory.isVisible ? "1" : "0")
        parts.append(puInventory.isLoading ? "1" : "0")
        parts.append(puInventory.isCalendarLoading ? "1" : "0")
        parts.append(puInventory.drivers.isEmpty ? "1" : "0")
        parts.append(language)
        parts.append(team?.id ?? "")
        parts.append(updatesState.loadedEventID ?? "")
        parts.append(dataError ?? "")
        parts.append(sceneState.error ?? "")
        parts.append(String(describing: duoCircuitTargetFrame.minY))
        parts.append(String(describing: duoTimelineFrame.minY))
        return parts.joined(separator: "|")
    }

    private var duoControlsHeight: CGFloat { showsOpacityControls ? 104 : 48 }

    private var duoControlsContent: some View {
        TechnicalDuoControlsView(state: duoControls)
            .environment(\.locale, TechnicalL10n.locale)
    }

    private func syncDuoControls() {
        // Les actions lisent les bindings vivants, pas une copie de la vue
        // transmise par préférence. Le popover reste local au composant stable.
        let presented = $showingPowerUnits
        let opacityPresented = $showingOpacitySlider
        let focused = $timelineIsFocused
        let inventory = puInventory
        let calloutState = callout
        duoControls.onTogglePowerUnits = {
            calloutState.reset()
            opacityPresented.wrappedValue = false
            focused.wrappedValue = false
            let next = !presented.wrappedValue
            presented.wrappedValue = next
            inventory.setPresented(next)
        }
        if duoControls.powerUnitsVisible != showingPowerUnits {
            duoControls.powerUnitsVisible = showingPowerUnits
        }
        if duoControls.opacityVisible != showsOpacityControls { duoControls.opacityVisible = showsOpacityControls }
        if duoControls.controlsVisible != entrance.controlsVisible { duoControls.controlsVisible = entrance.controlsVisible }
        if duoControls.controlsEnabled != entrance.isComplete { duoControls.controlsEnabled = entrance.isComplete }
        let available = !(!puInventory.isVisible && (puInventory.isLoading || puInventory.isCalendarLoading)
                          && puInventory.drivers.isEmpty)
        if duoControls.powerUnitsEnabled != available { duoControls.powerUnitsEnabled = available }
        if abs(duoControls.opacity - translucentOpacity) > 0.0001 { duoControls.opacity = translucentOpacity }
    }

    private var duoToolbarContent: some View {
        let timelineHeight = duoTimelineHeight
        return VStack(spacing: 0) {
            if showsTimeline, dataError == nil, sceneState.error == nil {
                TechnicalPUTimeline(state: puInventory, entrance: entrance,
                    teamColor: Color(uiColor: UIColor(technicalHex: team?.colorHex ?? "#B0B0B0")),
                    showsCarUpdates: !showingPowerUnits, isToolbarCompact: true, isReversed: true,
                    onFrameChanged: { duoTimelineFrame = $0 },
                    onPreviewChanged: { duoPreviewIndex = $0 },
                    onScrollOffsetChanged: { duoTimelineScrollOffset = $0 },
                    onCondensedChanged: { duoTimelineIsCondensed = $0 },
                    onFocusChanged: { duoTimelineFocusY = $0 },
                    onScrollActivityChanged: { duoTimelineIsScrolling = $0 },
                    displayedEventID: updatesState.loadedEventID,
                    dataLoading: updatesState.isLoading, dataError: updatesState.error,
                    controlY: duoFixedTimelineFocusY,
                    powerUnitControlY: duoPowerUnitControlY,
                    dismissalToken: timelineDismissalToken,
                    onInteractionChanged: { timelineIsFocused = $0 })
                    .frame(width: 48, height: timelineHeight + duoTimelineTopExtension)
                    .padding(.top, -duoTimelineTopExtension)
            }
        }
        .frame(width: 48)
        .environment(\.locale, TechnicalL10n.locale)
    }

    private var duoUpgradeScale: CGFloat {
        usesVerticalToolbar ? 1 + 0.4 * CGFloat(1 - puInventory.progress) : 1
    }

    private func displayedCarPoint(_ point: CGPoint, size: CGSize) -> CGPoint {
        guard usesVerticalToolbar else { return point }
        return CGPoint(x: size.width / 2 + (point.x - size.width / 2) * duoUpgradeScale,
                y: size.height / 2 + (point.y - size.height / 2) * duoUpgradeScale)
    }

    private var duoTimelineCodes: some View {
        GeometryReader { geometry in
            let localFocus = duoTimelineFocusY > 0 ? duoTimelineFocusY : duoFixedTimelineFocusY
            let focusY = duoTimelineFrame.minY + localFocus - technicalGlobalFrame.minY
            let reach = TechnicalTimelineSettings.eventPitch + TechnicalTimelineSettings.tickPitch * 1.5
            let firstVisibleY = max(0, focusY - reach)
            let settledIndex = puInventory.events.firstIndex { $0.id == puInventory.selectedEventID } ?? duoPreviewIndex
            let selectedIndex = duoTimelineIsScrolling ? duoPreviewIndex : settledIndex
            ForEach(Array(puInventory.events.enumerated()), id: \.element.id) { index, event in
                let selected = index == selectedIndex
                // Le libellé sélectionné appartient au foyer. Il ne doit pas
                // sortir du masque des graduations lors d'un scroll programmatique.
                let tickY = focusY + CGFloat(index) * TechnicalTimelineSettings.eventPitch - duoTimelineScrollOffset
                let y = selected && !duoTimelineIsScrolling ? focusY : tickY
                let distance = abs(y - focusY)
                // Fondu traversant : le code disparaît avant de laisser place
                // au nom. Une seule chaîne est dessinée, sans superposition.
                // La distance réelle au foyer pilote tout, même sous inertie.
                let nameProgress = !duoTimelineIsScrolling
                    ? (selected ? CGFloat(1) : CGFloat(0))
                    : max(CGFloat(0), min(1, 1 - distance / 32))
                let showsFullName = nameProgress >= 0.5
                let textOpacity = Double(abs(nameProgress * 2 - 1))
                let dateOpacity = Double(max(0, nameProgress * 2 - 1))
                let order = max(0, ((y - firstVisibleY) / TechnicalTimelineSettings.tickPitch).rounded())
                let reveal = TechnicalEntranceTiming.labelProgress(elapsed: entrance.elapsed, index: order)
                let labelWidth = min(CGFloat(250), max(100, geometry.size.width * 0.42))
                if duoTimelineFrame.height > 0,
                   selected || (y >= max(0, duoTimelineFrame.minY - technicalGlobalFrame.minY)
                    && y <= min(geometry.size.height, duoTimelineFrame.maxY - technicalGlobalFrame.minY)) {
                    Text(showsFullName ? event.displayTitle : event.displayCode)
                        .font(showsFullName ? Font.subheadline.weight(.medium)
                            : Font.system(size: 10, weight: .medium, design: .rounded))
                        .contentTransition(.identity)
                        .tracking(showsFullName ? 0 : 0.7)
                        .foregroundStyle(showsFullName ? .primary : .secondary)
                        .opacity(textOpacity)
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .frame(width: labelWidth, height: 24, alignment: .trailing)
                        .overlay(alignment: .topTrailing) {
                            if let date = TechnicalPUServerDocument.calendarDate(event.asOfDate) {
                                Text(date, format: .dateTime.day().month(.abbreviated).year())
                                    .font(.caption).foregroundStyle(.secondary)
                                    .lineLimit(1).opacity(dateOpacity).offset(y: 18)
                            }
                        }
                    .position(x: geometry.size.width - 8 - labelWidth / 2, y: y)
                    .opacity((duoTimelineIsCondensed && !selected ? 0 : 1) * reveal)
                    .animation(.easeOut(duration: 0.16), value: duoTimelineIsScrolling)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func opacityControls(availableWidth: CGFloat) -> some View {
        HStack(spacing: 8) {
            if showingOpacitySlider {
                HStack(spacing: 8) {
                    Slider(value: $translucentOpacity.appHapticSteps(), in: 0...1, step: 0.01)
                        .tint(.white)
                        .frame(width: min(125, max(40, availableWidth - 126)))
                        .accessibilityLabel(TechnicalL10n.string("Translucent parts opacity"))
                    Text(translucentOpacity, format: .percent.precision(.fractionLength(0)))
                        .font(.caption.monospacedDigit())
                        .frame(width: 42, alignment: .trailing)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .glassEffect(.regular, in: Capsule())
                .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .trailing)))
            }
            Button {
                AppHaptics.shared.play(.tap)
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    showingOpacitySlider.toggle()
                }
            } label: {
                Image(systemName: "circle.lefthalf.filled")
                    .font(.title3)
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(TechnicalL10n.string("Adjust opacity"))
            .accessibilityValue("\(Int((translucentOpacity * 100).rounded())) %")
        }
    }

    private func clamp(_ value: CGFloat, low: CGFloat, high: CGFloat) -> CGFloat {
        min(max(value, low), max(low, high))
    }
    @MainActor private func load() async {
        guard isActive else { return }
        do {
            try updatesState.prepareAssets()
            dataError = nil
            if let document, !document.teams.contains(where: { $0.id == teamID }), let first = document.teams.first { teamID = first.id }
            if let team { puInventory.selectTeam(id: team.id, name: team.name) }
            if let document { await sceneState.loadIfNeeded(document: document) }
        } catch { dataError = error.localizedDescription }
    }
}
private struct TechnicalUpdateBubble: View {
    let updates: [TechnicalFIAUpdate]
    @Binding var isExpanded: Bool
    let onContentHeightChange: (CGFloat) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(updates.indices, id: \.self) { index in
                    let update = updates[index]
                    VStack(alignment: .leading, spacing: 8) {
                        Text(update.component).font(.subheadline.bold())
                        field(TechnicalL10n.string("Primary reason"), update.reason)
                        HStack(alignment: .bottom, spacing: 8) {
                            field(TechnicalL10n.string("Geometric differences"), update.geometry)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if index == updates.count - 1 { expansionButton }
                        }
                        if isExpanded {
                            field(TechnicalL10n.string("How the update works"), update.description)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(12)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                onContentHeightChange(height)
            }
        }.appScrollHaptics(axis: .vertical)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20))
    }

    private var expansionButton: some View {
        Button {
            AppHaptics.shared.play(.tap)
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { isExpanded.toggle() }
        } label: {
            Image(systemName: isExpanded ? "minus" : "plus")
                .font(.caption.weight(.semibold))
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isExpanded
            ? TechnicalL10n.string("Collapse details")
            : TechnicalL10n.string("How the update works"))
    }

    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
        .textSelection(.enabled)
    }
}

@MainActor private final class TechnicalCalloutState: ObservableObject {
    @Published private(set) var part: String?
    @Published private(set) var selectionToken = UUID()
    @Published private(set) var anchor: CGPoint?
    @Published private(set) var anchorVisible = true
    @Published private(set) var preferredCentre = CGPoint(x: 0.5, y: 0.25)
    @Published private(set) var dotScale: CGFloat = 0
    @Published private(set) var lineProgress: CGFloat = 0
    @Published private(set) var bubbleOpacity = 0.0
    @Published private(set) var bubbleScale: CGFloat = 0.82
    @Published private(set) var contentHeight: CGFloat = 0
    @Published private(set) var isFocused = false
    @Published var isExpanded = false
    private struct SelectionRequest {
        let part: String
        let point: CGPoint
        let size: CGSize
    }
    private var pending: SelectionRequest?
    private var sequence: Task<Void, Never>?
    private var isClosing = false

    func present(part: String, point: CGPoint, size: CGSize) {
        // Keep the current callout mounted until its entire closing animation ends.
        // Rapid taps replace only the pending request, never the visible callout.
        pending = SelectionRequest(part: part, point: point, size: size)
        if self.part == nil { openPending() }
        else { beginClosing() }
    }

    private func openPending() {
        guard let request = pending else { return }
        pending = nil; sequence?.cancel()
        var transaction = Transaction(); transaction.disablesAnimations = true
        withTransaction(transaction) {
            part = request.part; selectionToken = UUID(); contentHeight = 0
            anchor = request.point; anchorVisible = true
            preferredCentre = TechnicalCalloutPlacement.initialCentre(size: request.size, anchor: request.point)
            dotScale = 0; lineProgress = 0; bubbleOpacity = 0; bubbleScale = 0.82
            isExpanded = false; isClosing = false; isFocused = true
        }
        sequence = Task { @MainActor [weak self] in
            guard await Self.pause(0.02), let self else { return }
            withAnimation(.easeOut(duration: 0.14)) { self.dotScale = 1 }
            guard await Self.pause(0.14) else { return }
            withAnimation(.easeOut(duration: 0.24)) { self.lineProgress = 1 }
            guard await Self.pause(0.24) else { return }
            withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                self.bubbleScale = 1; self.bubbleOpacity = 1
            }
        }
    }

    func dismiss() {
        pending = nil
        beginClosing()
    }

    private func beginClosing() {
        guard part != nil, !isClosing else { return }
        sequence?.cancel(); isClosing = true; isFocused = false
        sequence = Task { @MainActor [weak self] in
            guard let self else { return }
            withAnimation(.easeOut(duration: 0.16)) { self.bubbleOpacity = 0 }
            guard await Self.pause(0.16) else { return }
            withAnimation(.easeInOut(duration: 0.24)) { self.lineProgress = 0 }
            guard await Self.pause(0.24) else { return }
            withAnimation(.easeIn(duration: 0.12)) { self.dotScale = 0 }
            guard await Self.pause(0.12) else { return }
            self.clearVisualState()
            if self.pending != nil { self.openPending() }
            else { self.sequence = nil }
        }
    }

    func updateContentHeight(_ height: CGFloat, for token: UUID) {
        guard token == selectionToken, height.isFinite, height > 0,
              abs(height - contentHeight) > 0.5 else { return }
        if bubbleOpacity > 0 {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { contentHeight = height }
        } else { contentHeight = height }
    }

    func updateAnchor(_ point: CGPoint?) {
        if let point { anchor = point }
        if anchorVisible != (point != nil) {
            withAnimation(.easeInOut(duration: 0.15)) { anchorVisible = point != nil }
        }
    }

    func reset() {
        sequence?.cancel(); sequence = nil; pending = nil
        clearVisualState()
    }

    private func clearVisualState() {
        part = nil; anchor = nil; isFocused = false; isClosing = false; contentHeight = 0
        dotScale = 0; lineProgress = 0; bubbleOpacity = 0; bubbleScale = 0.82
        isExpanded = false; anchorVisible = true
    }

    private static func pause(_ seconds: Double) async -> Bool {
        do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return !Task.isCancelled }
        catch { return false }
    }
}

private struct TechnicalCalloutPlacement {
    let width: CGFloat
    let height: CGFloat
    let centre: CGPoint
    let lineEnd: CGPoint

    private static func dimensions(size: CGSize, expanded: Bool, contentHeight: CGFloat = 0) -> CGSize {
        let limit = min(expanded ? 360.0 : 220.0, max(60, size.height * (expanded ? 0.58 : 0.36)))
        let naturalHeight = contentHeight > 0 ? contentHeight : (expanded ? 220 : 140)
        return CGSize(width: min(290, max(100, min(size.width - 24, size.width * 0.72))),
                      height: min(naturalHeight, limit))
    }

    static func initialCentre(size: CGSize, anchor: CGPoint) -> CGPoint {
        let box = dimensions(size: size, expanded: false)
        let right = anchor.x < size.width * 0.5
        let above = anchor.y > size.height * 0.45
        let x = anchor.x + (right ? box.width * 0.45 : -box.width * 0.45)
        let y = anchor.y + (above ? -(box.height / 2 + 40) : box.height / 2 + 40)
        return CGPoint(x: x / max(1, size.width), y: y / max(1, size.height))
    }

    init(size: CGSize, preferredCentre: CGPoint, expanded: Bool, contentHeight: CGFloat, dot: CGPoint, isDuo: Bool = false) {
        let box = Self.dimensions(size: size, expanded: expanded, contentHeight: contentHeight)
        width = box.width; height = box.height
        let halfW = box.width / 2, halfH = box.height / 2
        var cx = min(max(12 + halfW, preferredCentre.x * size.width), max(12 + halfW, size.width - halfW - 12))
        var cy = min(max(12 + halfH, preferredCentre.y * size.height), max(12 + halfH, size.height - halfH - 12))
        if isDuo {
            let carBounds = CGRect(x: size.width * 0.20, y: size.height * 0.22,
                                   width: size.width * 0.60, height: size.height * 0.56)
            let candidates = [
                CGPoint(x: 16 + halfW, y: 16 + halfH),
                CGPoint(x: max(16 + halfW, size.width - halfW - 16), y: 16 + halfH),
                CGPoint(x: 16 + halfW, y: max(16 + halfH, size.height - halfH - 16)),
                CGPoint(x: max(16 + halfW, size.width - halfW - 16),
                        y: max(16 + halfH, size.height - halfH - 16))]
            func score(_ point: CGPoint) -> CGFloat {
                let rect = CGRect(x: point.x - halfW, y: point.y - halfH,
                                  width: box.width, height: box.height)
                let overlap = rect.intersection(carBounds)
                let area = overlap.isNull ? 0 : overlap.width * overlap.height
                let distance = hypot(point.x - dot.x, point.y - dot.y)
                return area * 100 + distance
            }
            if let target = candidates.min(by: { score($0) < score($1) }) {
                cx = target.x; cy = target.y
            }
        }
        centre = CGPoint(x: cx, y: cy)
        let dx = dot.x - cx, dy = dot.y - cy
        let ratio = max(max(abs(dx) / halfW, abs(dy) / halfH), 0.001)
        lineEnd = ratio >= 1 ? CGPoint(x: cx + dx / ratio, y: cy + dy / ratio) : dot
    }
}

private struct TechnicalCalloutLine: Shape {
    var dot: CGPoint
    var bubbleEdge: CGPoint
    var progress: CGFloat
    typealias Pair = AnimatablePair<CGFloat, CGFloat>
    var animatableData: AnimatablePair<CGFloat, AnimatablePair<Pair, Pair>> {
        get { AnimatablePair(progress, AnimatablePair(Pair(dot.x, dot.y), Pair(bubbleEdge.x, bubbleEdge.y))) }
        set {
            progress = newValue.first
            dot = CGPoint(x: newValue.second.first.first, y: newValue.second.first.second)
            bubbleEdge = CGPoint(x: newValue.second.second.first, y: newValue.second.second.second)
        }
    }
    func path(in rect: CGRect) -> Path {
        var path = Path(); path.move(to: dot); path.addLine(to: bubbleEdge)
        // Both drawing and erasing are anchored at the dot.
        return path.trimmedPath(from: 0, to: min(1, max(0, progress)))
    }
}

private struct TechnicalLoadingOrb: View {
    let isLoading: Bool
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        ZStack {
            if isLoading {
                ThinkingOrb(state: .working, size: .px20, theme: .dark,
                            paused: scenePhase == .background, displaySize: 24)
                    .transition(.opacity)
            }
        }
        .frame(width: 24, height: 24)
        .clipped()
        .animation(.easeInOut(duration: 0.22), value: isLoading)
        .allowsHitTesting(false)
        .accessibilityLabel(TechnicalL10n.string("Loading 3D model"))
        .accessibilityHidden(!isLoading)
    }
}

private struct TechnicalUpdateContents: View {
    let update: TechnicalFIAUpdate
    let documentNumber: Int
    var compact = false
    var showDescription = true
    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            Text(update.component).font(compact ? .subheadline.bold() : .title3.bold())
            field(TechnicalL10n.string("Primary reason"), update.reason)
            field(TechnicalL10n.string("Geometric differences"), update.geometry)
            if showDescription {
                field(TechnicalL10n.string("How the update works"), update.description)
            }
            if !compact {
                if !update.mappingNote.isEmpty {
                    Text(TechnicalL10n.string(update.parts.isEmpty
                        ? "No region of this model is associated with this component."
                        : "Representative area on this generic model; the small devices described are not all modelled separately."))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(TechnicalL10n.format("FIA · Doc %lld · p. %lld", Int64(documentNumber), Int64(update.sourcePage)))
                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
    private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(compact ? .caption : .subheadline).fixedSize(horizontal: false, vertical: true)
        }
    }
}


@MainActor
private final class TechnicalDuoControlsState: ObservableObject {
    @Published var powerUnitsVisible = false
    @Published var opacityVisible = false
    @Published var controlsVisible = false
    @Published var controlsEnabled = false
    @Published var powerUnitsEnabled = false
    @Published var opacity: Double = 0.1
    var onTogglePowerUnits: (() -> Void)?
}

private struct TechnicalDuoControlsView: View {
    @ObservedObject var state: TechnicalDuoControlsState
    @State private var showingOpacity = false

    var body: some View {
        VStack(spacing: 12) {
            Button {
                AppHaptics.shared.play(.tap)
                showingOpacity = false
                state.onTogglePowerUnits?()
            } label: {
                Image(systemName: state.powerUnitsVisible ? "xmark" : "engine.combustion.fill")
                    .font(.title3).frame(width: 48, height: 48)
                    .glassEffect(.regular.interactive(), in: Circle())
            }
            .buttonStyle(.plain)
            .disabled(!state.powerUnitsEnabled)
            .accessibilityLabel(state.powerUnitsVisible ? TechnicalL10n.string("Return to car")
                                                       : TechnicalL10n.string("Power unit usage and quotas"))
            .appControlEntrance(isVisible: state.controlsVisible, index: 1)

            if state.opacityVisible {
                Button { AppHaptics.shared.play(.tap); showingOpacity.toggle() } label: {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.title3).frame(width: 44, height: 44)
                        .glassEffect(.regular.interactive(), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(TechnicalL10n.string("Adjust opacity"))
                .accessibilityValue("\(Int((state.opacity * 100).rounded())) %")
                .popover(isPresented: $showingOpacity) {
                    HStack(spacing: 8) {
                        Slider(value: $state.opacity.appHapticSteps(), in: 0...1, step: 0.01)
                            .frame(width: 110)
                            .accessibilityLabel(TechnicalL10n.string("Translucent parts opacity"))
                        Text(state.opacity, format: .percent.precision(.fractionLength(0)))
                            .font(.caption.monospacedDigit()).frame(width: 34, alignment: .trailing)
                    }
                    .padding(10)
                    .presentationCompactAdaptation(.popover)
                }
            }
        }
        .frame(width: 48)
        .disabled(!state.controlsEnabled)
        .onChange(of: state.opacityVisible) { _, visible in
            if !visible { showingOpacity = false }
        }
    }
}

private extension View {
    @ViewBuilder
    func technicalDuoToolbar<Tools: View, Bottom: View>(isVertical: Binding<Bool>, isActive: Bool,
                                         revision: String, bottomHeight: CGFloat,
                                         @ViewBuilder bottomTools: @escaping () -> Bottom,
                                         @ViewBuilder tools: @escaping () -> Tools) -> some View {
        if #available(iOS 27.1, *) {
            modifier(TechnicalDuoToolbarModifier(isVertical: isVertical, isActive: isActive,
                                                  revision: revision, bottomHeight: bottomHeight,
                                                  bottomTools: bottomTools, tools: tools))
        } else {
            self
        }
    }
}

@available(iOS 27.1, *)
private struct TechnicalDuoToolbarModifier<Tools: View, Bottom: View>: ViewModifier {
    @Environment(\.appVerticalEdge) private var verticalEdge
    @Environment(\.toolbarVerticalEdge) private var systemEdge
    @Binding var isVertical: Bool
    let isActive: Bool
    let revision: String
    let bottomHeight: CGFloat
    let bottomTools: () -> Bottom
    let tools: () -> Tools

    func body(content: Content) -> some View {
        content
            .ignoresSafeArea(.container, edges: systemEdge != nil ? [.top, .bottom] : [])
            .preference(key: AppVerticalToolbarContentKey.self,
                        value: verticalEdge != nil && isActive
                            ? AppVerticalToolbarContent(revision: revision, view: AnyView(tools()),
                                                        bottomView: AnyView(bottomTools()), bottomHeight: bottomHeight)
                            : AppVerticalToolbarContent())
            .onChange(of: verticalEdge, initial: true) { _, edge in
                isVertical = edge != nil
            }
    }
}
