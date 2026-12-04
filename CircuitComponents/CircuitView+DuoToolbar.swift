import SwiftUI
import Foundation
import Combine

struct CircuitDuoFactsPage {
    let facts: CircuitFactsSnapshot
    let detail: CircuitFactsDetail
}

@MainActor
final class CircuitDuoFactsRouter: ObservableObject {
    @Published var page: CircuitDuoFactsPage?
    @Published var tyreDriver: CircuitStandingsPreviewRow?
}

private struct CircuitDuoFactsRouterKey: EnvironmentKey {
    static let defaultValue: CircuitDuoFactsRouter? = nil
}

extension EnvironmentValues {
    var circuitDuoFactsRouter: CircuitDuoFactsRouter? {
        get { self[CircuitDuoFactsRouterKey.self] }
        set { self[CircuitDuoFactsRouterKey.self] = newValue }
    }
}

// Réglages visuels : ce sont les opacités du fond et de la teinte,
// pas une opacité du matériau système ni des textes.
nonisolated enum CircuitDuoGlassStyle {
    static let panelBackdropOpacity: Double = 0.12
    static let cellBackdropOpacity: Double = 0.02
    static let cellTintOpacity: Double = 0.04
}

private struct CircuitDuoClearGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var circuitDuoClearGlass: Bool {
        get { self[CircuitDuoClearGlassKey.self] }
        set { self[CircuitDuoClearGlassKey.self] = newValue }
    }
}

// Clé partagée par CircuitView et MainTabView, déclarée avec le support Duo.
private struct AppDuoControlsMarginKey: EnvironmentKey {
    static let defaultValue: CGFloat = 21
}

extension EnvironmentValues {
    var appDuoControlsMargin: CGFloat {
        get { self[AppDuoControlsMarginKey.self] }
        set { self[AppDuoControlsMarginKey.self] = newValue }
    }
}

extension CircuitView {
    // Trois slots constants, même en tête ou en fin de classement. Réutilise
    // les cartes et les actions existantes sans agrandir les voisins restants.
    var circuitDuoDriverFollowBubbles: some View {
        VStack(spacing: 6) {
            if let error = followTimingError {
                Text(verbatim: CircuitL10n.text(error))
                    .font(.system(size: 10)).foregroundStyle(.orange).lineLimit(2)
            }
            GeometryReader { geometry in
                let cards = followCards.filter { $0.driverNumber >= 0 }
                let centreIndex = cards.firstIndex { $0.driverNumber == followedDriverNumber } ?? 0
                ZStack(alignment: .topLeading) {
                    ForEach(cards) { card in
                        let index = cards.firstIndex { $0.id == card.id } ?? 0
                        let selected = card.driverNumber == followedDriverNumber
                        let slot = selected ? 1 : (index < centreIndex ? 0 : 2)
                        let layout = CircuitFollowCardLayout(index: slot, centreIndex: 1,
                            count: 3, containerWidth: geometry.size.width,
                            selected: selected, expanded: isFollowCardExpanded)
                        followCardButton(card, layout: layout, containerWidth: geometry.size.width)
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            }
            .frame(height: 94)
        }
        .animation(.easeInOut(duration: 0.35), value: isFollowCardExpanded)
        .animation(.easeInOut(duration: 0.4), value: followedDriverNumber)
        .animation(.easeInOut(duration: 0.35), value: followCards.map(\.driverNumber))
    }

    // Ne transporte que l'état des commandes, pas les positions des voitures.
    // Une action utilise toujours les mêmes State/Binding que la vue Circuit.
    var circuitDuoToolbarRevision: String {
        guard usesVerticalCircuitToolbar, isCircuitPageVisible else { return "circuit|inactive" }
        var parts: [String] = ["circuit"]
        parts.append(String(describing: selectedCircuitSessionKey))
        parts.append(String(describing: selectedCircuitID))
        parts.append(String(describing: circuitSceneMode))
        parts.append(String(describing: isPaddockExpanded))
        parts.append(String(describing: haveCircuitDuoControlsAppeared))
        parts.append(String(describing: circuitCommandsAreVisible))
        parts.append(String(describing: activeSessionPanel))
        parts.append(String(describing: circuitDuoIsCompact))
        parts.append(String(describing: followedDriverNumber))
        parts.append(String(describing: focusedMarkerLabel))
        parts.append(String(describing: penaltiesUnread))
        parts.append(String(describing: isCircuitInfoPresented))
        parts.append(String(describing: isPitLanePresented))
        parts.append(String(describing: isSessionWeatherVisible))
        parts.append(String(describing: isFilterPopoverPresented))
        parts.append(activeFilters.map { String(describing: $0) }.sorted().joined(separator: ","))
        parts.append(String(describing: isCircuitTransitioning))
        parts.append(String(describing: isSessionPlaying))
        parts.append(String(describing: isLoadingCars))
        parts.append(String(describing: playbackDate))
        parts.append(String(describing: playbackWallClock))
        parts.append(String(describing: playbackSpeed))
        parts.append(String(describing: isSpeedEditorOpen))
        parts.append(String(describing: followsSessionLive))
        parts.append(String(describing: liveStatus))
        parts.append(String(describing: liveVideoDelay))
        parts.append(String(describing: isScrubbingSession))
        parts.append(String(describing: sessionTimelineBounds))
        parts.append(String(describing: replayDataStart))
        parts.append(String(describing: replayDataEnd))
        parts.append(String(describing: driverFollowZoom))
        parts.append(String(describing: realisticSunlight))
        parts.append(String(describing: isSolarTimePresented))
        parts.append(String(describing: gridPresentation.session?.id))
        parts.append(String(describing: circuit3DIsAvailable))
        parts.append(String(describing: trackPoints.isEmpty))
        parts.append(String(describing: duoCircuitFooterHeight))
        parts.append(String(describing: duoCircuitRailBottom))
        parts.append(circuitAppLanguage)
        return parts.joined(separator: "|")
    }

    func circuitDisplaySceneRect(in size: CGSize) -> CGRect {
        guard usesVerticalCircuitToolbar else { return circuitSceneRect(in: size) }
        if isPaddockExpanded, selectedCircuitSession == nil {
            return CGRect(origin: .zero, size: size)
        }
        if usesDuoInfoPanel, isCircuitInfoPresented || isPenaltiesPresented || isPitLanePresented {
            // Le panneau occupe la moitié gauche de la surface utile, la toolbar
            // latérale étant déjà exclue. Les deux moteurs reçoivent ce cadrage.
            let margin = max(CGFloat(12), min(duoInfoPanelMargin, size.width / 12))
            return CGRect(x: size.width / 2 + margin, y: margin,
                          width: max(1, size.width / 2 - margin * 2),
                          height: max(1, size.height - margin * 2))
        }
        // En largeur compacte, l'infographie est une feuille classique : ce
        // cadrage reste identique à l'ouverture, le circuit restant derrière.
        // Les commandes occupent la bande latérale : leur masquage ne doit
        // plus modifier la caméra. Les réserves des sélecteurs/suivi restent fixes.
        let top = min(CGFloat(76), size.height * 0.2)
        let bottom = followedDriverNumber == nil
            ? min(CGFloat(120), size.height * 0.32)
            : min(CGFloat(205), size.height * 0.42)
        return CGRect(x: 0, y: top, width: max(80, size.width),
                      height: max(80, size.height - top - bottom))
    }

    // Ordre explicite sur Duo. Ne pas réutiliser sessionControlRail ici :
    // la version installée y insère déjà la commande de rendu avant le lecteur.
    func circuitDuoSessionRail(bounds: ClosedRange<CGFloat>, mediaSliderHeight: CGFloat = 120) -> some View {
        VStack(alignment: .trailing, spacing: 10) {
            if activeSessionPanel != .media {
                sessionIconButton("play", label: "Playback controls",
                    bounds: nil) {
                    withAnimation(.easeInOut(duration: 0.25)) { activeSessionPanel = .media }
                }
                .circuitDuoCommandEntrance(isVisible: haveCircuitDuoControlsAppeared && circuitCommandsAreVisible, index: 1)
                .modifier(CircuitDuoMenuAvoidance(bottom: bounds.upperBound))
            }

            if sessionShowsReturnToLive {
                returnToLiveButton(bounds: nil)
                    .circuitDuoCommandEntrance(isVisible: haveCircuitDuoControlsAppeared && circuitCommandsAreVisible, index: 1)
                    .modifier(CircuitDuoMenuAvoidance(bottom: bounds.upperBound))
            }

            if activeSessionPanel == .media, circuitCommandsAreVisible {
                TimelineView(.animation(minimumInterval: 0.2, paused: !isSessionPlaying)) { timeline in
                    circuitDuoVerticalMediaPanel(height: mediaSliderHeight, at: timeline.date,
                        avoidanceBottom: bounds.upperBound)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Button {
                AppHaptics.shared.play(.tap)
                penaltiesUnread = false
                withAnimation(.easeInOut(duration: 0.3)) {
                    isCircuitInfoPresented = false
                    isPenaltiesPresented = true
                }
            } label: {
                Image(systemName: "exclamationmark")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(penaltiesUnread ? Color.red : Color.white)
                    .symbolEffect(.pulse, options: .repeating, isActive: penaltiesUnread)
                    .frame(width: 44, height: 44)
                    .modifier(CircuitControlGlass(shape: Circle()))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(CircuitL10n.text("Race decisions"))
            .circuitDuoCommandEntrance(isVisible: haveCircuitDuoControlsAppeared && circuitCommandsAreVisible, index: 2)
                .modifier(CircuitDuoMenuAvoidance(bottom: bounds.upperBound))

            sessionIconButton("cloud.sun", label: "Show weather", selected: isSessionWeatherVisible, bounds: nil) {
                withAnimation(.easeInOut(duration: 0.25)) { isSessionWeatherVisible.toggle() }
            }
            .circuitDuoCommandEntrance(isVisible: haveCircuitDuoControlsAppeared && circuitCommandsAreVisible, index: 3)
            .modifier(CircuitDuoMenuAvoidance(bottom: bounds.upperBound))

            sessionIconButton("stopwatch", label: "Pit lane", assetName: "PitstopGun", selected: isPitLanePresented, bounds: nil) {
                presentPitLane()
            }
            .circuitDuoCommandEntrance(isVisible: haveCircuitDuoControlsAppeared && circuitCommandsAreVisible, index: 3)
            .modifier(CircuitDuoMenuAvoidance(bottom: bounds.upperBound))

            sessionIconButton("list.number", label: "Session standings",
                              selected: isCircuitInfoPresented, bounds: nil) {
                activeSessionPanel = nil
                presentCircuitInfo()
            }
            .circuitDuoCommandEntrance(isVisible: haveCircuitDuoControlsAppeared && circuitCommandsAreVisible, index: 3)
                .modifier(CircuitDuoMenuAvoidance(bottom: bounds.upperBound))

            Group {
                followZoomMenu
                    
                    .circuitDuoCommandEntrance(isVisible: haveCircuitDuoControlsAppeared && circuitCommandsAreVisible, index: 4)
                .modifier(CircuitDuoMenuAvoidance(bottom: bounds.upperBound))
                if followedDriverNumber != nil || focusedMarkerLabel != nil {
                    sessionIconButton("arrow.up.left.and.arrow.down.right", label: "Overview", bounds: nil) {
                        returnToCircuitOverview()
                    }
                    .circuitDuoCommandEntrance(isVisible: haveCircuitDuoControlsAppeared && circuitCommandsAreVisible, index: 5)
                .modifier(CircuitDuoMenuAvoidance(bottom: bounds.upperBound))
                }
            }
            if circuit3DIsAvailable {
                circuitSceneModeButton.appHapticTap()
                    .circuitDuoCommandEntrance(
                        isVisible: haveCircuitDuoControlsAppeared && circuitCommandsAreVisible, index: 6)
                    .modifier(CircuitDuoMenuAvoidance(bottom: bounds.upperBound))
            }
        }
        .frame(width: 44, alignment: .topTrailing)
    }

    private func circuitDuoSpeedButton(avoidanceBottom: CGFloat? = nil) -> some View {
        Button {
            AppHaptics.shared.play(.tap)
            withAnimation(.easeInOut(duration: 0.2)) { isSpeedEditorOpen.toggle() }
        } label: {
            VStack(spacing: 2) {
                Image(systemName: isSpeedEditorOpen ? "clock" : "speedometer")
                    .font(.system(size: 16, weight: .semibold))
                if !isSpeedEditorOpen {
                    Text(verbatim: CircuitPlaybackSpeedScale.label(playbackSpeed))
                        .font(.system(size: 8, weight: .semibold))
                }
            }
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .modifier(CircuitControlGlass(shape: Circle()))
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CircuitL10n.text(isSpeedEditorOpen
            ? "Return to the timeline" : "Adjust playback speed"))
        .modifier(CircuitDuoMenuAvoidance(bottom: avoidanceBottom))
    }

    private var circuitDuoControlsToggle: some View {
        Button {
            AppHaptics.shared.play(.tap)
            if activeSessionPanel == .media {
                dismissSessionMedia()
            } else {
                isFilterPopoverPresented = false
                withAnimation(.easeInOut(duration: 0.35)) { areCircuitControlsVisible.toggle() }
            }
        } label: {
            Image(systemName: "chevron.forward")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .rotationEffect(.degrees(circuitCommandsAreVisible ? 90 : -90))
                .frame(width: 44, height: 44)
                .modifier(CircuitControlGlass(shape: Circle()))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CircuitL10n.text(activeSessionPanel == .media
            ? "Close playback controls"
            : (circuitCommandsAreVisible ? "Hide circuit controls" : "Show circuit controls")))
    }

    private func circuitDuoMediaButton(_ icon: String, label: String,
                                       avoidanceBottom: CGFloat? = nil,
                                       action: @escaping () -> Void) -> some View {
        Button(action: { AppHaptics.shared.play(.tap); action() }) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .modifier(CircuitControlGlass(shape: Circle()))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(CircuitL10n.text(label))
        .modifier(CircuitDuoMenuAvoidance(bottom: avoidanceBottom))
    }

    private func circuitDuoVerticalMediaPanel(height: CGFloat, at now: Date,
                                               avoidanceBottom: CGFloat) -> some View {
        VStack(spacing: 10) {
            VStack(spacing: 10) {
                circuitDuoMediaButton(isSessionPlaying ? "pause.fill" : "play.fill",
                    label: isSessionPlaying ? "Pause" : "Play session",
                    avoidanceBottom: avoidanceBottom) { toggleSessionPlayback() }
            }
            .disabled(loadedSessionTimelineBounds == nil || isLoadingCars)
            Group {
                if isSpeedEditorOpen {
                    CircuitVerticalSpeedSlider(speed: playbackSpeedBinding)
                } else {
                    CircuitPlaybackTimeRuler(progress: sessionTimelineProgress,
                        displayedProgress: sessionTimelineFraction(at: now),
                        duration: sessionTimelineBounds?.duration ?? 0, axis: .vertical,
                        editingChanged: setSessionTimelineEditing)
                }
            }
            .frame(width: 44, height: isSpeedEditorOpen ? height : height * 1.7)
            .modifier(CircuitDuoMenuAvoidance(bottom: avoidanceBottom))
            circuitDuoSpeedButton(avoidanceBottom: avoidanceBottom)
        }
        .frame(width: 44)
    }

    @ViewBuilder
    private func circuitDuoFooter() -> some View {
        if !trackPoints.isEmpty {
            // Dernier slot de page, toujours juste au-dessus du menu global.
            // Le filtre reste accessible même lorsque le lecteur ou les
            // autres commandes sont repliés, y compris en Overview.
            filterMenu.circuitDuoCommandEntrance(
                isVisible: haveCircuitDuoControlsAppeared, index: 0)
        }
    }

    var circuitDuoToolbarControls: some View {
        GeometryReader { geometry in
            let height = max(1, geometry.size.height)
            let footerSpace = duoCircuitFooterHeight > 0 ? duoCircuitFooterHeight + 10 : 0
            let availableRailBottom = max(0, height - footerSpace)
            let railBottom = min(availableRailBottom,
                duoCircuitRailBottom > 0 ? duoCircuitRailBottom : availableRailBottom)
            ZStack(alignment: .bottom) {
                VStack(spacing: 10) {
                    if !trackPoints.isEmpty, !isPaddockExpanded, selectedCircuitSession != nil {
                        circuitDuoControlsToggle
                            .circuitDuoCommandEntrance(isVisible: haveCircuitDuoControlsAppeared, index: 0)
                        ScrollView(.vertical) {
                            circuitDuoSessionRail(bounds: 0...railBottom,
                                mediaSliderHeight: max(80, min(128, height * 0.22)))
                        }.appScrollHaptics(axis: .vertical)
                        .scrollIndicators(.hidden)
                        .scrollClipDisabled()
                        .mask { Rectangle().padding(.horizontal, -32) }
                        .frame(maxHeight: .infinity, alignment: .top)
                        .onGeometryChange(for: CGFloat.self) {
                            $0.frame(in: .named("circuitMediaSurface")).maxY
                        } action: { bottom in
                            if abs(bottom - duoCircuitRailBottom) > 0.5 {
                                duoCircuitRailBottom = bottom
                            }
                        }
                    } else if !trackPoints.isEmpty, circuit3DIsAvailable {
                        ScrollView(.vertical) {
                            // Le Spacer réserve déjà la marge de disparition.
                            // Ne pas ajouter un espacement qui réduirait 3D
                            // alors que son slot tient entièrement à l'écran.
                            VStack(spacing: 0) {
                                // En 3D, le bouton d'éclairage s'ajoute sous « 2D » : deux boutons à loger.
                                Spacer(minLength: max(0, height - footerSpace
                                    - (circuitSceneMode == .threeD ? 98 : 44) - 28))
                                circuitSceneModeButton.appHapticTap()
                                    .circuitDuoCommandEntrance(
                                        isVisible: haveCircuitDuoControlsAppeared && circuitCommandsAreVisible, index: 0)
                                    .modifier(CircuitDuoMenuAvoidance(bottom: height - footerSpace))
                            }
                        }.appScrollHaptics(axis: .vertical)
                        .scrollIndicators(.hidden)
                        .scrollClipDisabled()
                        .mask { Rectangle().padding(.horizontal, -32) }
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .padding(.bottom, footerSpace)

                // Le pied ne participe jamais au défilement du lecteur.
                // Son bord inférieur suit celui de l'espace libéré par le menu.
                VStack(spacing: 10) { circuitDuoFooter() }
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { value in
                        if abs(value - duoCircuitFooterHeight) > 0.5 { duoCircuitFooterHeight = value }
                    }
            }
            .frame(width: 48, height: height, alignment: .bottom)
            .coordinateSpace(name: "circuitCommandRetractionSpace")
            .coordinateSpace(name: "circuitMediaSurface")
            .animation(.easeInOut(duration: 0.3), value: circuitCommandsAreVisible)
            .animation(.easeInOut(duration: 0.3), value: activeSessionPanel)
            .animation(.easeOut(duration: 0.3), value: selectedCircuitSessionKey)
            .animation(.easeOut(duration: 0.3), value: circuit3DIsAvailable)
        }
        .environment(\.locale, CircuitL10n.locale(language: circuitAppLanguage))
    }

}

extension View {
    @ViewBuilder
    func circuitDuoToolbar<Tools: View>(isVertical: Binding<Bool>, isActive: Bool,
                                      revision: String,
                                      @ViewBuilder tools: @escaping () -> Tools) -> some View {
        if #available(iOS 27.1, *) {
            modifier(CircuitDuoToolbarModifier(isVertical: isVertical, isActive: isActive,
                                               revision: revision, tools: tools))
        } else {
            self
        }
    }
}

@available(iOS 27.1, *)
private struct CircuitDuoToolbarModifier<Tools: View>: ViewModifier {
    @Environment(\.appVerticalEdge) private var verticalEdge
    @Environment(\.toolbarVerticalEdge) private var systemEdge
    @Binding var isVertical: Bool
    let isActive: Bool
    let revision: String
    let tools: () -> Tools

    func body(content: Content) -> some View {
        Group {
            if verticalEdge != nil {
                // La toolbar est latérale : aucune réserve haute de barre
                // horizontale ne doit s'ajouter à la marge commune des listes.
                // Les marges explicites protègent les commandes en haut/bas.
                // Sur iPad, la barre d'état reste en haut : sa zone sûre est conservée.
                content
                    .environment(\.circuitDuoClearGlass, true)
                    .ignoresSafeArea(.container, edges: systemEdge != nil ? [.top, .bottom] : [])
            } else {
                content
            }
        }
        .preference(key: AppVerticalToolbarContentKey.self,
                    value: verticalEdge != nil && isActive
                        ? AppVerticalToolbarContent(revision: revision,
                            bottomView: AnyView(tools().environment(\.circuitDuoClearGlass, true)))
                        : AppVerticalToolbarContent())
        .onChange(of: verticalEdge, initial: true) { _, edge in
            isVertical = edge != nil
        }
    }
}

// Chaque commande anime sa propre arrivée, même si la page a déjà terminé
// son animation d'entrée lorsque la commande devient nécessaire.
private struct CircuitDuoCommandEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isVisible: Bool
    let index: Int
    @State private var appeared = false

    func body(content: Content) -> some View {
        let shown = appeared && isVisible
        content
            .offset(x: shown || reduceMotion ? 0 : 32)
            .opacity(shown ? 1 : 0)
            .animation(.easeOut(duration: reduceMotion ? 0.15 : 0.3)
                .delay(shown ? Double(index) * 0.025 : 0), value: shown)
            .transition(.move(edge: .trailing).combined(with: .opacity))
            .allowsHitTesting(shown)
            .accessibilityHidden(!shown)
            .task {
                await Task.yield()
                guard !Task.isCancelled else { return }
                appeared = true
            }
            .onDisappear { appeared = false }
    }
}

private extension View {
    func circuitDuoCommandEntrance(isVisible: Bool, index: Int) -> some View {
        modifier(CircuitDuoCommandEntrance(isVisible: isVisible, index: index))
    }
}

// Frise locale : la graduation défile sous un repère fixe. Un déplacement
// conserve la même échelle, quelle que soit la durée totale de la session.
struct CircuitPlaybackTimeRuler: View {
    @Binding var progress: Double
    let displayedProgress: Double
    let duration: TimeInterval
    let axis: Axis
    let editingChanged: (Bool) -> Void
    var majorTickSeconds: Int = 60
    var minorTickSeconds: Int = 10
    var secondsPerPoint: Double = 1.25
    var timeLabelOffset: TimeInterval = 0
    var selectionFraction: CGFloat = 0.5
    @Environment(\.scenePhase) private var scenePhase
    @State private var tracking = false
    @State private var originTime: TimeInterval = 0
    @State private var dragTime: TimeInterval = 0
    @State private var rubberTime: TimeInterval = 0
    @State private var hapticStep: Int?
    @State private var hapticMinute: Int?
    @State private var hapticEdge = 0
    @State private var dragSamples: [(time: TimeInterval, translation: Double)] = []
    @State private var inertiaTask: Task<Void, Never>?
    @State private var inertiaGeneration = UUID()
    @State private var isCoasting = false
    @State private var tickBirths: [Int: TimeInterval] = [:]
    @State private var tickCleanupTask: Task<Void, Never>?

    private var activeDuration: TimeInterval { max(0, duration) }
    private var elapsed: TimeInterval {
        (tracking ? dragTime : min(1, max(0, displayedProgress)) * activeDuration) + rubberTime
    }

    private func label(_ seconds: TimeInterval) -> String {
        let shifted = Int((seconds + timeLabelOffset).rounded())
        let value = abs(shifted)
        let sign = shifted < 0 ? "−" : ""
        if value >= 3600 {
            return sign + String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
        }
        return sign + String(format: "%02d:%02d", value / 60, value % 60)
    }

    private func beginEditing() {
        if isCoasting {
            cancelInertia()
            rubberTime = 0
            originTime = dragTime
            dragSamples = []
            prepareDragHaptics()
            return
        }
        guard !tracking, duration > 0 else { return }
        originTime = min(1, max(0, displayedProgress)) * activeDuration
        dragTime = originTime
        rubberTime = 0
        dragSamples = []
        tracking = true
        prepareDragHaptics()
        editingChanged(true)
    }

    private func prepareDragHaptics() {
        hapticStep = Int(floor(dragTime / 10))
        hapticMinute = Int(floor(dragTime / 60))
        hapticEdge = 0
        AppHaptics.shared.prepare()
    }

    private func dragHaptics(requested: Double) {
        let edge = requested < -2 ? -1 : (requested > activeDuration + 2 ? 1 : 0)
        if edge != 0 {
            if edge != hapticEdge { AppHaptics.shared.play(.boundary) }
        } else {
            let step = Int(floor(dragTime / 10))
            let minute = Int(floor(dragTime / 60))
            if let hapticMinute, minute != hapticMinute { AppHaptics.shared.play(.minute) }
            else if let hapticStep, step != hapticStep { AppHaptics.shared.play(.selection) }
            hapticStep = step; hapticMinute = minute
        }
        hapticEdge = edge
    }

    private func cancelInertia() {
        inertiaGeneration = UUID()
        inertiaTask?.cancel()
        inertiaTask = nil
        isCoasting = false
    }

    private func applyTime(_ requested: TimeInterval) {
        dragTime = min(activeDuration, max(0, requested))
        let excess = (requested - dragTime) / secondsPerPoint
        rubberTime = (excess < 0 ? -1 : 1) * 32 * (1 - exp(-abs(excess) / 50)) * secondsPerPoint
        progress = activeDuration > 0 ? dragTime / activeDuration : 0
    }

    private func endEditing() {
        cancelInertia()
        rubberTime = 0
        guard tracking else { return }
        tracking = false
        editingChanged(false)
    }

    private func rebound() {
        let start = rubberTime
        guard abs(start) > 0.05 else { endEditing(); return }
        if hapticEdge == 0 { AppHaptics.shared.play(.boundary) }
        cancelInertia()
        isCoasting = true
        let generation = inertiaGeneration
        let started = ProcessInfo.processInfo.systemUptime
        inertiaTask = Task { @MainActor in
            while !Task.isCancelled, inertiaGeneration == generation {
                let time = ProcessInfo.processInfo.systemUptime - started
                rubberTime = start * exp(-time / 0.12) * cos(time * 16)
                if time >= 0.65 { endEditing(); return }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
    }

    private func coast(after value: DragGesture.Value) {
        guard tracking, activeDuration > 0 else { endEditing(); return }
        let actual = Double(axis == .vertical ? value.translation.height : value.translation.width)
        let predicted = Double(axis == .vertical ? value.predictedEndTranslation.height : value.predictedEndTranslation.width)
        applyTime(originTime - actual * secondsPerPoint)
        if abs(rubberTime) > 0.05 { rebound(); return }
        let released = value.time.timeIntervalSinceReferenceDate
        let recent = dragSamples.filter { released - $0.time <= 0.10 }
        let velocity: Double
        if let first = recent.first, released - first.time >= 0.025 {
            velocity = (actual - first.translation) / (released - first.time)
        } else { velocity = 0 }
        let extra = predicted - actual
        // A deliberate flick keeps inertia. Release jitter, a held finger and
        // predictions inconsistent with the final movement do not move the time.
        guard abs(actual) >= 12, abs(velocity) >= 160, abs(extra) >= 18,
              extra * velocity > 0 else { endEditing(); return }
        let start = dragTime
        let delta = -extra * secondsPerPoint
        cancelInertia()
        isCoasting = true
        let generation = inertiaGeneration
        let started = ProcessInfo.processInfo.systemUptime
        inertiaTask = Task { @MainActor in
            while !Task.isCancelled, inertiaGeneration == generation {
                let time = ProcessInfo.processInfo.systemUptime - started
                let remaining = exp(-time / 0.24)
                let finished = abs(delta) * remaining < 0.05 || time >= 1.6
                applyTime(finished ? start + delta : start + delta * (1 - remaining))
                if abs(rubberTime) > 0.05 { rebound(); return }
                if finished { endEditing(); return }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            }
        }
    }

    private func revealNewTicks(from oldDuration: TimeInterval) {
        guard duration > oldDuration, oldDuration > 0 else { return }
        let interval = Double(minorTickSeconds)
        let first = max(Int(floor(oldDuration / interval)) + 1, Int(floor(max(0, elapsed - 300) / interval)))
        let last = min(Int(floor(duration / interval)), Int(ceil((elapsed + 300) / interval)))
        guard first <= last else { return }
        let now = ProcessInfo.processInfo.systemUptime
        for index in first...last { tickBirths[index] = now + min(0.25, Double(index - first) * 0.025) }
        tickCleanupTask?.cancel()
        tickCleanupTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            tickBirths = [:]
            tickCleanupTask = nil
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: tickBirths.isEmpty)) { _ in
        Canvas { context, size in
            let vertical = axis == .vertical
            let length = vertical ? size.height : size.width
            let selection = length * selectionFraction
            let minor = Double(minorTickSeconds)
            let pastWindow = Double(selection) * secondsPerPoint
            let futureWindow = Double(length - selection) * secondsPerPoint
            let first = max(0, Int(floor((elapsed - pastWindow) / minor)))
            let last = min(Int(floor(activeDuration / minor)),
                           Int(ceil((elapsed + futureWindow) / minor)))
            if first <= last {
                for index in first...last {
                    let time = Double(index) * minor
                    let position = selection + CGFloat((time - elapsed) / secondsPerPoint)
                    let major = (index * minorTickSeconds).isMultiple(of: majorTickSeconds)
                    let fade = max(0, min(1, min(position, length - position) / 18))
                    let birth = tickBirths[index]
                    let appearance = birth.map { min(1, max(0, (ProcessInfo.processInfo.systemUptime - $0) / 0.3)) } ?? 1
                    context.opacity = Double(fade) * appearance
                    var tick = Path()
                    if vertical {
                        tick.move(to: CGPoint(x: size.width - CGFloat(major ? 12 : 6) * CGFloat(appearance), y: position))
                        tick.addLine(to: CGPoint(x: size.width - 1, y: position))
                    } else {
                        tick.move(to: CGPoint(x: position, y: 2))
                        tick.addLine(to: CGPoint(x: position, y: 2 + CGFloat(major ? 13 : 7) * CGFloat(appearance)))
                    }
                    context.stroke(tick, with: .color(.white.opacity(major ? 0.8 : 0.4)), lineWidth: 1)
                    // Limiter les minutes à ±1 min 10 du repère, avec
                    // un fondu sur les dix dernières secondes de la fenêtre.
                    let distance = abs(time - elapsed)
                    if major && distance < 70 {
                        context.opacity = Double(fade) * appearance * min(1, (70 - distance) / 10)
                        let text = Text(verbatim: label(time))
                            .font(.system(size: 7, weight: .medium, design: .monospaced))
                            .foregroundColor(.white)
                        context.draw(text, at: vertical
                            ? CGPoint(x: 14, y: position)
                            : CGPoint(x: position, y: 29))
                    }
                }
            }
            context.opacity = 1
            var pointer = Path()
            if vertical {
                pointer.move(to: CGPoint(x: size.width - 17, y: selection))
                pointer.addLine(to: CGPoint(x: size.width, y: selection))
            } else {
                pointer.move(to: CGPoint(x: selection, y: 0))
                pointer.addLine(to: CGPoint(x: selection, y: 19))
            }
            context.stroke(pointer, with: .color(.white), lineWidth: 2)
        }
        }
        .contentShape(Rectangle())
        // Le défilement commencé sur la frise agit sur le temps, pas sur
        // la ScrollView contenant les autres commandes de la toolbar.
        .highPriorityGesture(DragGesture(minimumDistance: 2)
            .onChanged { value in
                beginEditing()
                guard tracking, activeDuration > 0 else { return }
                let translation = Double(axis == .vertical ? value.translation.height : value.translation.width)
                let time = value.time.timeIntervalSinceReferenceDate
                dragSamples.append((time, translation))
                dragSamples.removeAll { time - $0.time > 0.15 }
                let requested = originTime - translation * secondsPerPoint
                applyTime(requested)
                dragHaptics(requested: requested)
            }
            .onEnded { value in coast(after: value) })
        .allowsHitTesting(duration > 0)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(CircuitL10n.text("Position in the session"))
        .accessibilityValue(label(elapsed))
        .accessibilityAdjustableAction { direction in
            guard duration > 0 else { return }
            beginEditing()
            let step: Double
            switch direction {
            case .increment: step = 10
            case .decrement: step = -10
            @unknown default: endEditing(); return
            }
            let requested = dragTime + step
            applyTime(requested)
            dragHaptics(requested: requested)
            endEditing()
        }
        .onChange(of: duration) { old, new in
            if tracking {
                dragTime = min(max(0, new), dragTime)
                progress = new > 0 ? dragTime / new : 0
            }
            if new < old { tickBirths = [:] }
            revealNewTicks(from: old)
        }
        .onDisappear { endEditing(); tickCleanupTask?.cancel(); tickBirths = [:] }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { endEditing() }
        }
    }
}

// Mesurer le slot indépendamment de la transformation pour éviter une boucle
// géométrique. Une commande disparaît entière avant de croiser le menu.
private struct CircuitDuoMenuAvoidance: ViewModifier {
    let bottom: CGFloat?
    @State private var layoutFrame: CGRect = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visibleFraction: CGFloat {
        guard let bottom else { return 1 }
        guard !layoutFrame.isEmpty else { return 0 }
        // Pleine taille jusqu'au bord réel. Le dézoom ne commence qu'une
        // fois le slot engagé au-delà ; sa forme entière reste dans la zone.
        return min(1, max(0, (bottom - layoutFrame.minY) / layoutFrame.height))
    }

    private var visibility: CGFloat {
        let fraction = visibleFraction
        return CGFloat(1 - log(1 + 9 * Double(1 - fraction)) / log(10))
    }

    private var downwardOffset: CGFloat {
        guard let bottom, !layoutFrame.isEmpty, !reduceMotion else { return 0 }
        let free = max(0, bottom - layoutFrame.minY - layoutFrame.height * visibility)
        return min((1 - visibility) * 20, free)
    }

    func body(content: Content) -> some View {
        let amount = visibility
        content
            .scaleEffect(reduceMotion ? 1 : max(0.001, amount), anchor: .top)
            .offset(y: downwardOffset)
            .opacity(Double(amount))
            .background {
                GeometryReader { geometry in
                    Color.clear.onChange(of: geometry.frame(in: .named("circuitMediaSurface")), initial: true) { _, frame in
                        layoutFrame = frame
                    }
                }
            }
            // Suivre directement le scroll : une animation retardée laisserait
            // le bouton trop grand pendant qu'il traverse la limite de découpe.
            .animation(nil, value: amount)
            .allowsHitTesting(amount > 0.98)
            .accessibilityHidden(amount < 0.98)
    }
}

// Liste générale : les track limits restent consultables sur chaque pilote.
// Le même contenu sert au panneau Duo et à la feuille classique.
struct CircuitRaceDecisionsContent: View {
    let items: [CircuitPenaltyMessage]
    let driverNames: [Int: String]
    @Environment(\.circuitDuoClearGlass) private var isDuoPanel
    @State private var scrollHeight: CGFloat = 0
    private var incidents: [CircuitPenaltyMessage] { items.filter { !$0.isTrackLimits } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                if incidents.isEmpty {
                    Text(verbatim: CircuitL10n.text("No racing incidents or decisions at this time."))
                        .font(.subheadline).foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                }
                ForEach(Array(incidents.reversed())) { item in
                    CircuitNamedDecisionRow(item: item, driverNames: driverNames)
                        .modifier(CircuitPanelScrollEffect(enabled: isDuoPanel,
                            viewportHeight: scrollHeight))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 20)
        }.appScrollHaptics(axis: .vertical)
        .scrollBounceBehavior(.basedOnSize)
        .scrollClipDisabled(isDuoPanel)
        .coordinateSpace(name: "circuitPanelListScroll")
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            if abs(height - scrollHeight) > 0.5 { scrollHeight = height }
        }
        .background { CircuitFactsMenuGlassBackground().ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .foregroundStyle(.white)
    }
}

struct CircuitRaceDecisionsSheet: View {
    let items: [CircuitPenaltyMessage]
    let driverNames: [Int: String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CircuitRaceDecisionsContent(items: items, driverNames: driverNames)
                .navigationTitle(CircuitL10n.text("Race decisions"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(CircuitL10n.text("Done")) { AppHaptics.shared.play(.tap); dismiss() }
                    }
                }
        }
        .preferredColorScheme(.dark)
    }
}

private struct CircuitPanelCellScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

private struct CircuitPanelCellAnchorKey: EnvironmentKey {
    static let defaultValue: UnitPoint = .center
}

private struct CircuitPanelCellOpacityKey: EnvironmentKey {
    static let defaultValue: Double = 1
}

extension EnvironmentValues {
    var circuitPanelCellOpacity: Double {
        get { self[CircuitPanelCellOpacityKey.self] }
        set { self[CircuitPanelCellOpacityKey.self] = newValue }
    }

    var circuitPanelCellScale: CGFloat {
        get { self[CircuitPanelCellScaleKey.self] }
        set { self[CircuitPanelCellScaleKey.self] = newValue }
    }

    var circuitPanelCellAnchor: UnitPoint {
        get { self[CircuitPanelCellAnchorKey.self] }
        set { self[CircuitPanelCellAnchorKey.self] = newValue }
    }
}

// Liquid Glass extrait son fond dans une couche distincte. Le modifier de
// cellule applique donc la même échelle au contenu et au fond séparément.
struct CircuitPanelScrollEffect: ViewModifier {
    let enabled: Bool
    let viewportHeight: CGFloat
    @State private var slot: CGRect = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visibleFraction: CGFloat {
        guard viewportHeight > 0, slot.height > 0 else { return 1 }
        let visible = max(0, min(slot.maxY, viewportHeight) - max(slot.minY, 0))
        return min(1, visible / slot.height)
    }

    // Courbe à vitesse et accélération nulles aux deux extrémités.
    // Évite le départ brutal de l'ancienne courbe logarithmique près de 100 %.
    private func eased(_ value: CGFloat) -> CGFloat {
        let t = min(1, max(0, value))
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            let fraction = visibleFraction
            // Le premier 18 % du passage au bord ne fait que s'estomper.
            // Ensuite, réduction et fondu continuent ensemble ; au retour,
            // la taille se stabilise doucement avant la fin du fade-in.
            let scale = eased(fraction / 0.82)
            let fade = eased(fraction)
            let alpha = Double(fade * fade)
            content
                .environment(\.circuitPanelCellScale, reduceMotion ? 1 : max(0.001, scale))
                .environment(\.circuitPanelCellAnchor, slot.minY < 0 ? .bottom : .top)
                .environment(\.circuitPanelCellOpacity, alpha)
                // Le lecteur géométrique est hors des couches transformées :
                // il mesure toujours le slot d'origine, sans rétroaction.
                .background {
                    GeometryReader { geometry in
                        Color.clear.onChange(of: geometry.frame(in: .named("circuitPanelListScroll")), initial: true) { _, frame in
                            slot = frame
                        }
                    }
                }
                .animation(nil, value: fraction)
                .allowsHitTesting(alpha > 0.1)
                .accessibilityHidden(alpha < 0.1)
        } else {
            content
        }
    }
}

private struct CircuitNamedDecisionRow: View {
    let item: CircuitPenaltyMessage
    let driverNames: [Int: String]
    private var colour: Color { item.resolved ? .gray : item.confirmed ? .red : .yellow }

    private var driversLabel: AttributedString {
        var result = AttributedString()
        for (index, number) in item.drivers.enumerated() {
            if index > 0 { result.append(AttributedString(" · ")) }
            var car = AttributedString(item.drivers.count == 1
                ? CircuitL10n.format("Car #%lld", number) : "#\(number)")
            car.font = .subheadline.weight(.semibold)
            result.append(car)
            if let name = driverNames[number], !name.isEmpty {
                var driver = AttributedString(" " + name)
                driver.font = .caption
                driver.foregroundColor = .gray
                result.append(driver)
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark")
                    .font(.system(size: 13, weight: .black, design: .rounded))
                    .foregroundStyle(colour).frame(width: 12)
                Text(driversLabel)
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(Date(timeIntervalSince1970: item.time), style: .time)
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            Text(verbatim: CircuitL10n.decisionStatus(item.statusTitle)
                + " · " + CircuitL10n.decisionReason(item.reason))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(CircuitFactsCellGlass(radius: 14))
        .accessibilityElement(children: .combine)
        .accessibilityHint(CircuitL10n.text(item.message))
    }
}
