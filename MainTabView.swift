import SwiftUI
import UIKit
import Observation

// Animation d'entrée commune, indépendante des animations de sélection.
private struct AppControlEntrance: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isVisible: Bool
    let index: Int
    let anchor: UnitPoint

    func body(content: Content) -> some View {
        content
            .scaleEffect(reduceMotion || isVisible ? 1 : 0.82, anchor: anchor)
            .opacity(isVisible ? 1 : 0)
            .animation(
                reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.82)
                    .delay(Double(index) * 0.055),
                value: isVisible
            )
            .allowsHitTesting(isVisible)
            .accessibilityHidden(!isVisible)
    }
}

extension View {
    func appControlEntrance(isVisible: Bool, index: Int,
                            anchor: UnitPoint = .center) -> some View {
        modifier(AppControlEntrance(isVisible: isVisible, index: index, anchor: anchor))
    }
}

private struct AppBottomMenuTrailingSpaceKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}
private struct AppBottomMenuBottomSpaceKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}
private struct AppBottomControlsOffsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}
private struct AppBottomFilterPaddingKey: EnvironmentKey {
    static let defaultValue: CGFloat? = nil
}

struct AppBottomMenuLiftKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct AppVerticalEdgeKey: EnvironmentKey {
    static let defaultValue: HorizontalEdge? = nil
}

private struct AppIsInnerScreenKey: EnvironmentKey {
    static let defaultValue = false
}

/// Largeur que le menu vertical (Duo ouvert) occupe de chaque côté de l'écran : marge, menu, espace. Zéro sans menu vertical.
struct AppMenuInset: Equatable {
    var leading: CGFloat = 0
    var trailing: CGFloat = 0
}

private struct AppMenuInsetKey: EnvironmentKey {
    static let defaultValue = AppMenuInset()
}

extension EnvironmentValues {
    var appMenuInset: AppMenuInset {
        get { self[AppMenuInsetKey.self] }
        set { self[AppMenuInsetKey.self] = newValue }
    }
    /// Bord du menu vertical : barre latérale du système (Duo ouvert) ou rail dessiné par l'app (iPad).
    var appVerticalEdge: HorizontalEdge? {
        get { self[AppVerticalEdgeKey.self] }
        set { self[AppVerticalEdgeKey.self] = newValue }
    }
    /// iPhone Duo ouvert ou iPad en largeur régulière : menu vertical et mises en page de l'écran intérieur.
    var appIsInnerScreen: Bool {
        get { self[AppIsInnerScreenKey.self] }
        set { self[AppIsInnerScreenKey.self] = newValue }
    }
    var appBottomFilterPadding: CGFloat? {
        get { self[AppBottomFilterPaddingKey.self] }
        set { self[AppBottomFilterPaddingKey.self] = newValue }
    }
    var appBottomMenuTrailingSpace: CGFloat {
        get { self[AppBottomMenuTrailingSpaceKey.self] }
        set { self[AppBottomMenuTrailingSpaceKey.self] = newValue }
    }
    var appBottomMenuBottomSpace: CGFloat {
        get { self[AppBottomMenuBottomSpaceKey.self] }
        set { self[AppBottomMenuBottomSpaceKey.self] = newValue }
    }
    var appBottomControlsOffset: CGFloat {
        get { self[AppBottomControlsOffsetKey.self] }
        set { self[AppBottomControlsOffsetKey.self] = newValue }
    }
}

@MainActor
protocol AppMenuDefersCollapse: AnyObject {}

@MainActor
@Observable
final class AppMenuInteractionCoordinator {
    private var activeInteractions: Set<UUID> = []
    private var collapsePending = false
    private(set) var collapseRevision = 0
    var isBusy: Bool { !activeInteractions.isEmpty }

    func beginInteraction() -> UUID {
        let token = UUID()
        activeInteractions.insert(token)
        collapsePending = true
        return token
    }
    func endInteraction(_ token: UUID) {
        activeInteractions.remove(token)
        deliverCollapseIfPossible()
    }
    func requestCollapse() {
        collapsePending = true
        deliverCollapseIfPossible()
    }
    private func deliverCollapseIfPossible() {
        guard !isBusy, collapsePending else { return }
        collapsePending = false
        collapseRevision &+= 1
    }
}

// Seule la racine déclare la toolbar.
struct AppVerticalToolbarContent: Equatable {
    var revision: String = ""
    var view: AnyView? = nil
    var bottomView: AnyView? = nil
    var bottomHeight: CGFloat = 0
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.revision == rhs.revision && (lhs.view == nil) == (rhs.view == nil)
            && (lhs.bottomView == nil) == (rhs.bottomView == nil) && lhs.bottomHeight == rhs.bottomHeight
    }
}
struct AppVerticalToolbarContentKey: PreferenceKey {
    static var defaultValue: AppVerticalToolbarContent { AppVerticalToolbarContent() }
    static func reduce(value: inout AppVerticalToolbarContent,
                       nextValue: () -> AppVerticalToolbarContent) {
        let next = nextValue()
        if next.view != nil || next.bottomView != nil { value = next }
    }
}

struct MainTabView: View {
    private enum Tab: Hashable, CaseIterable {
        case home, grid, circuit, technical, predictions, settings
        /// La grille 3D n'a pas d'entrée de menu : on y arrive depuis l'analyse des Grands Prix.
        static let allCases: [Tab] = [.home, .circuit, .technical, .predictions, .settings]
        var icon: String {
            switch self {
            case .home: return "house.fill"
            case .grid: return "square.grid.2x2.fill"
            case .circuit: return "point.topleft.down.to.point.bottomright.curvepath"
            case .technical: return "wrench.and.screwdriver.fill"
            case .predictions: return "gamecontroller.fill" // repli : le menu dessine l'envahisseur pixel art
            case .settings: return "gearshape.fill"
            }
        }
        var title: String {
            switch self {
            case .home: return String(localized: "Accueil", locale: CircuitL10n.locale(language: UserDefaults.standard.string(forKey: AppPreferenceKey.language) ?? "system"))
            case .grid: return CircuitL10n.text("Grid")
            case .circuit: return CircuitL10n.text("Circuit")
            case .technical: return TechnicalL10n.string("Technical")
            case .predictions: return String(localized: "Game", locale: CircuitL10n.locale(language: UserDefaults.standard.string(forKey: AppPreferenceKey.language) ?? "system"))
            case .settings: return CircuitL10n.text("Settings")
            }
        }
    }

    @Environment(F1Selection.self) private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppPreferenceKey.language) private var language = "system"

    @State private var selectedTab: Tab = .home
    /// Dernière page affichée sous le panneau Réglages (barre latérale).
    @State private var lastContentTab: Tab = .home
    @State private var settingsMounted = false
    @State private var settingsShown = false
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var pendingHomeRoute: FormuliveHomeRoute?
    @State private var pageBottomMenuLift: CGFloat = 0
    @State private var pageVerticalToolbar = AppVerticalToolbarContent()
    @State private var verticalMenuWindowFrame: CGRect = .zero
    @State private var verticalControlsTopWindowFrame: CGRect = .zero
    @State private var verticalSystemStatusFrame: CGRect = .zero
    @State private var verticalWindowBounds: CGRect = .zero
    @State private var isMenuExpanded = true
    @State private var menuProgress: CGFloat = 1
    @State private var inactivityID = UUID()
    @State private var menuInteractions = AppMenuInteractionCoordinator()
    @State private var hasMenuAppeared = false
    /// Glissement du doigt sur la barre : index d'ancrage de la bulle + abscisse du doigt.
    private struct MenuDrag { var anchor: Int; var x: CGFloat }
    @State private var menuDrag: MenuDrag?
    @State private var bubbleOn = false
    @State private var bubbleL: CGFloat = 0
    @State private var bubbleR: CGFloat = 0
    @State private var bubbleSlot: CGFloat = 60
    @State private var bubbleTask: Task<Void, Never>?

    private let collapseDelay: Duration = .seconds(15)
    private let collapsedDiameter: CGFloat = 44
    private let expandedHeight: CGFloat = 64
    // Conserve la hauteur de ligne validée (50 pt) en ajoutant le cinquième onglet.
    private var verticalMenuSize: CGSize {
        CGSize(width: 48, height: 2 * verticalMenuPadding + 50 * CGFloat(Tab.allCases.count))
    }
    private var verticalMenuWidth: CGFloat { verticalMenuSize.width }
    private let verticalMenuPadding: CGFloat = 6
    private let horizontalMargin: CGFloat = 16
    private let expandedScreenMargin: CGFloat = 21
    private var bottomMargin: CGFloat { isMenuExpanded ? 0 : 16 }
    private let controlsGap: CGFloat = 8

    private var menuAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.42, dampingFraction: 0.86)
            .speed(1 / AppDebug.menuSlowdown)
    }
    private var reservedTrailingSpace: CGFloat {
        isMenuExpanded ? 0 : collapsedDiameter + controlsGap
    }
    private func reservedBottomSpace(bottomSafeArea: CGFloat) -> CGFloat {
        isMenuExpanded ? max(0, expandedHeight + expandedScreenMargin - bottomSafeArea) : 0
    }

    var body: some View {
        Group {
            if #available(iOS 27.1, *) {
                AppAdaptiveTabBarHost { edge, usesSystemBar in
                    // La barre d'outils du système ne sert que là où elle sait être verticale.
                    let verticalEdge = usesSystemBar ? edge : nil
                    return NavigationStack {
                        GeometryReader { geometry in
                            mainContent(bottomSafeArea: geometry.safeAreaInsets.bottom,
                                        verticalEdge: edge)
                        }
                        .overlay(alignment: .trailing) {
                            if edge != nil, !usesSystemBar { padRail }
                        }
                        .background {
                            AppTrailingSafeArea(inset: edge != nil && !usesSystemBar
                                ? expandedScreenMargin + verticalMenuWidth + 12 : 0)
                                .frame(width: 0, height: 0)
                        }
                        .onPreferenceChange(AppVerticalToolbarContentKey.self) { content in
                            pageVerticalToolbar = content
                        }
                        .toolbar {
                            if verticalEdge != nil, selectedTab == .technical,
                               let tools = pageVerticalToolbar.view {
                                ToolbarItem(placement: .topBarPinnedTrailing) {
                                    tools
                                        .environment(menuInteractions)
                                        .environment(\.locale, CircuitL10n.locale(language: language))
                                }
                                .axisBehavior(.verticalPreferred)
                                .sharedBackgroundVisibility(.hidden)
                            }
                            if verticalEdge != nil, selectedTab == .circuit {
                                ToolbarItem(placement: .cancellationAction) {
                                    Color.clear.frame(width: 48, height: 44)
                                        .background {
                                            AppWindowFrameReader(onChange: { verticalControlsTopWindowFrame = $0 },
                                                onSystemStatusChange: { verticalSystemStatusFrame = $0 })
                                        }
                                        .allowsHitTesting(false)
                                        .accessibilityHidden(true)
                                }
                                .axisBehavior(.verticalPreferred)
                                .sharedBackgroundVisibility(.hidden)
                            }
                            if verticalEdge != nil {
                                ToolbarItem(placement: .bottomBar) {
                                    verticalMorphingMenu
                                        .offset(y: 5)
                                        .environment(menuInteractions)
                                        .environment(\.locale, CircuitL10n.locale(language: language))
                                }
                                .axisBehavior(.verticalPreferred)
                                .sharedBackgroundVisibility(.hidden)
                            }
                        }
                        .toolbar(verticalEdge != nil && (selectedTab == .technical || selectedTab == .circuit) ? .visible : .hidden,
                                 for: .navigationBar)
                        .toolbarBackground(.hidden, for: .navigationBar)
                        .toolbar(verticalEdge == nil ? .hidden : .visible, for: .bottomBar)
                        .toolbarBackground(.hidden, for: .bottomBar)
                    }
                }
            } else {
                GeometryReader { geometry in
                    mainContent(bottomSafeArea: geometry.safeAreaInsets.bottom, verticalEdge: nil)
                }
            }
        }
        .sheet(item: $pendingHomeRoute) { route in
            NavigationStack {
                Group {
                    if route == .standings { StandingsView(year: selection.selectedYear) }
                    else { FormuliveHomePendingView(route: route) }
                }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button { pendingHomeRoute = nil } label: {
                                Image(systemName: "xmark")
                            }
                            .accessibilityLabel(Text("Fermer"))
                        }
                    }
            }
            .environment(\.locale, CircuitL10n.locale(language: language))
            .preferredColorScheme(.dark)
        }
    }

    private var verticalMorphingMenu: some View {
        let axis = MenuAxis(vertical: true)
        let thickness = verticalMenuWidth
        return menuSurface(axis, size: CGSize(width: thickness,
                                              height: isMenuExpanded ? verticalMenuSize.height : thickness),
                           fullLength: verticalMenuSize.height)
            // L'encombrement ouvert reste constant ; le cercle est ancré en bas.
            .frame(width: thickness, height: verticalMenuSize.height, alignment: .bottomTrailing)
            .background {
                AppWindowFrameReader(onChange: { verticalMenuWindowFrame = $0 },
                                     onWindowBoundsChange: { verticalWindowBounds = $0 })
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .appControlEntrance(isVisible: hasMenuAppeared, index: 0, anchor: .bottom)
    }

    /// iPad : même colonne que sur le Duo ouvert (outils de la page en haut, menu en bas).
    private var padRail: some View {
        VStack(spacing: 0) {
            Group {
                if selectedTab == .technical, let tools = pageVerticalToolbar.view {
                    tools
                } else {
                    Color.clear.frame(width: verticalMenuWidth, height: 44).allowsHitTesting(false)
                }
            }
            .background {
                AppWindowFrameReader(onChange: { verticalControlsTopWindowFrame = $0 })
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            Spacer(minLength: 0)
            verticalMorphingMenu
        }
        .padding(.vertical, 8)
        .padding(.trailing, expandedScreenMargin)
        .environment(menuInteractions)
        .environment(\.locale, CircuitL10n.locale(language: language))
        .ignoresSafeArea(.container, edges: .trailing)
    }

    private func mainContent(bottomSafeArea: CGFloat,
                             verticalEdge: HorizontalEdge?) -> some View {
        let isVerticalMenu = verticalEdge != nil
        let menuLift: CGFloat = !isVerticalMenu && selectedTab == .circuit && pageBottomMenuLift > 0
            ? pageBottomMenuLift + (isMenuExpanded ? max(0, bottomSafeArea - 5) : 0) : 0
        let bottomReservation: CGFloat = isVerticalMenu ? 0 : reservedBottomSpace(bottomSafeArea: bottomSafeArea)
        let controlsOffset: CGFloat = isVerticalMenu || isMenuExpanded
            ? 0 : bottomSafeArea + bottomMargin - expandedScreenMargin
        let menuOffset = (isMenuExpanded ? bottomSafeArea - expandedScreenMargin : controlsOffset) - menuLift
        let menuBottom = bottomMargin - menuOffset
        let filterPadding = isMenuExpanded
            ? menuBottom + expandedHeight + 12 + controlsOffset
            : menuBottom + collapsedDiameter + controlsGap + controlsOffset
        let menuScreenMargin: CGFloat = verticalWindowBounds.width > 0 && verticalMenuWindowFrame.width > 0
            ? max(0, verticalEdge == .leading
                ? verticalMenuWindowFrame.minX - verticalWindowBounds.minX
                : verticalWindowBounds.maxX - verticalMenuWindowFrame.maxX)
            : expandedScreenMargin

        return ZStack(alignment: .bottom) {
            pages(overlaysSettings: true)
                .environment(\.appSettingsPresented, selectedTab == .settings)
                .environment(\.appDuoControlsMargin, menuScreenMargin)
                .environment(\.appIsInnerScreen, isVerticalMenu && sizeClass == .regular)
                .environment(\.appMenuInset, {
                    let inset = menuScreenMargin + verticalMenuWidth + 12
                    return AppMenuInset(leading: verticalEdge == .leading ? inset : 0, trailing: verticalEdge == .trailing ? inset : 0)
                }())
            .environment(\.openGrid3D, { year, sessionKey in
                selection.selectedYear = year
                selection.selectedSessionKey = sessionKey
                select(.grid)
            })
                .onChange(of: isVerticalMenu && sizeClass == .regular, initial: true) { _, inner in
                    HomeDriverWidget.compactShapes = inner
                }
                .environment(\.appBottomMenuTrailingSpace, isVerticalMenu ? 0 : reservedTrailingSpace)
                .environment(\.appBottomMenuBottomSpace, bottomReservation)
                .environment(\.appBottomControlsOffset, controlsOffset)
                .environment(\.appBottomFilterPadding, isVerticalMenu ? nil : filterPadding)
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    Color.clear
                        .frame(height: selectedTab == .circuit || selectedTab == .technical ? 0 : bottomReservation)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            if settingsMounted {
                if sizeClass == .regular {
                    // Écran large : un toucher hors du panneau le ferme.
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { select(lastContentTab) }
                        .accessibilityHidden(true)
                        .allowsHitTesting(settingsShown)
                }
                AppSettingsPanel(isWide: sizeClass == .regular,
                                 bottomInset: isVerticalMenu ? 0 : (isMenuExpanded ? bottomReservation + bottomSafeArea : 56))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                    // Le panneau sort de derrière le bouton Réglages du menu, et y retourne en se fermant
                    // (état explicite : l'ouverture et la fermeture sont le même mouvement, dans les deux sens).
                    .scaleEffect(settingsShown ? 1 : 0.04, anchor: .bottomTrailing)
                    .opacity(settingsShown ? 1 : 0)
                    .allowsHitTesting(settingsShown)
            }
            if !isVerticalMenu {
                morphingMenu
                    .appControlEntrance(isVisible: hasMenuAppeared, index: 0, anchor: .bottom)
                    .padding(.horizontal, isMenuExpanded ? expandedScreenMargin : horizontalMargin)
                    .padding(.bottom, bottomMargin)
                    .offset(y: menuOffset)
                    .animation(menuAnimation, value: menuLift)
            }
        }
        .onPreferenceChange(AppBottomMenuLiftKey.self) { lift in pageBottomMenuLift = lift }
                .background {
            if isVerticalMenu, selectedTab == .technical || selectedTab == .circuit,
               let controls = pageVerticalToolbar.bottomView, verticalMenuWindowFrame.height > 0,
               (selectedTab == .circuit) == pageVerticalToolbar.revision.hasPrefix("circuit|"),
               selectedTab != .circuit || verticalControlsTopWindowFrame.height > 0 {
                let menuHeight = isMenuExpanded ? verticalMenuSize.height : verticalMenuWidth
                let controlsBottom = verticalMenuWindowFrame.maxY - menuHeight - 12
                let hasSideStatus = !verticalSystemStatusFrame.isEmpty
                    && verticalSystemStatusFrame.width < verticalWindowBounds.width * 0.4
                    && abs(verticalSystemStatusFrame.midX - verticalMenuWindowFrame.midX)
                        < max(verticalSystemStatusFrame.width, verticalMenuWidth)
                let circuitTop = hasSideStatus
                    ? verticalSystemStatusFrame.maxY + 12 : verticalControlsTopWindowFrame.minY
                let controlsTop = selectedTab == .circuit
                    ? circuitTop : controlsBottom - pageVerticalToolbar.bottomHeight
                let controlFrame = CGRect(
                    x: verticalMenuWindowFrame.midX - verticalMenuWidth / 2,
                    y: controlsTop, width: verticalMenuWidth,
                    height: max(0, controlsBottom - controlsTop))
                AppWindowControlsHost(
                    content: AnyView(controls.environment(menuInteractions)
                        .environment(\.locale, CircuitL10n.locale(language: language))),
                    revision: pageVerticalToolbar.revision, frame: controlFrame,
                    animated: !reduceMotion)
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
            }
        }
        .task {
            guard !hasMenuAppeared else { return }
            await Task.yield()
            guard !Task.isCancelled else { return }
            hasMenuAppeared = true
        }
        .environment(menuInteractions)
        .environment(\.locale, CircuitL10n.locale(language: language))
        .task { await AppStartupSync.shared.run(year: selection.selectedYear) }
        // Le direct s'enregistre dès le lancement, quel que soit l'onglet affiché.
        .task { await CircuitLiveRecorder.shared.run() }
        .task(id: AppMenuInactivityKey(revision: inactivityID, isVerticalMenu: isVerticalMenu)) {
            guard isMenuExpanded, scenePhase != .background, !menuInteractions.isBusy else { return }
            do { try await Task.sleep(for: collapseDelay) } catch { return }
            guard !Task.isCancelled else { return }
            collapseMenu()
        }
        .onChange(of: scenePhase) { _, _ in restartCollapseDelay() }
        .onChange(of: selectedTab) { _, tab in
            if tab != .settings { lastContentTab = tab }
            setSettingsPresented(tab == .settings)
            restartCollapseDelay()
        }
        .onChange(of: menuInteractions.isBusy) { _, _ in restartCollapseDelay() }
        .onChange(of: menuInteractions.collapseRevision) { _, _ in collapseMenu() }
    }

    /// Avec la barre latérale, Réglages n'est plus une page : c'est un panneau de verre sur la page précédente.
    private func pages(overlaysSettings: Bool) -> some View {
        let tabSelection = overlaysSettings
            ? Binding(get: { lastContentTab }, set: { selectedTab = $0 })
            : $selectedTab
        return TabView(selection: tabSelection) {
            HomeView(
                season: Binding(get: { selection.selectedYear },
                                set: { selection.selectedYear = $0 }),
                onOpen: openHomeRoute
            )
                .tabItem { Label(Tab.home.title, systemImage: Tab.home.icon) }
                .tag(Tab.home)
                .toolbar(.hidden, for: .tabBar)

            F1ModelView(isActive: selectedTab == .grid)
                .tabItem { Label(Tab.grid.title, systemImage: Tab.grid.icon) }
                .tag(Tab.grid)
                .toolbar(.hidden, for: .tabBar)
            CircuitView()
                .tabItem { Label(Tab.circuit.title, systemImage: Tab.circuit.icon) }
                .tag(Tab.circuit)
                .toolbar(.hidden, for: .tabBar)
            F1TechnicalView(isActive: selectedTab == .technical)
                .tabItem { Label(Tab.technical.title, systemImage: Tab.technical.icon) }
                .tag(Tab.technical)
                .toolbar(.hidden, for: .tabBar)
            PredictionsView()
                .tabItem { Label(Tab.predictions.title, systemImage: Tab.predictions.icon) }
                .tag(Tab.predictions)
                .toolbar(.hidden, for: .tabBar)
            if !overlaysSettings {
                AppSettingsView()
                    .tabItem { Label(Tab.settings.title, systemImage: Tab.settings.icon) }
                    .tag(Tab.settings)
                    .toolbar(.hidden, for: .tabBar)
            }
        }
    }

    private func openHomeRoute(_ route: FormuliveHomeRoute) {
        AppHaptics.shared.play(.tap)
        switch route {
        case .raceCenter: selectedTab = .circuit
        case .technical: selectedTab = .technical
        case .standings, .statistics, .results, .raceControl, .documents:
            // À remplacer par les écrans de données lors de leur implémentation.
            pendingHomeRoute = route
        }
        restartCollapseDelay()
    }

    private var morphingMenu: some View {
        GeometryReader { geometry in
            let axis = MenuAxis(vertical: false)
            menuSurface(axis, size: CGSize(width: isMenuExpanded ? geometry.size.width : collapsedDiameter,
                                           height: isMenuExpanded ? expandedHeight : collapsedDiameter),
                        fullLength: geometry.size.width)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: isMenuExpanded ? .bottom : .bottomTrailing)
        }
        .frame(height: expandedHeight)
    }

    /// Même barre pour les deux orientations : `axis` transpose longueur et épaisseur.
    private func menuSurface(_ axis: MenuAxis, size: CGSize, fullLength: CGFloat) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                menuContents(axis, size: size, fullLength: fullLength)
                    .glassEffect(.regular.interactive(), in: Capsule())
            } else {
                menuContents(axis, size: size, fullLength: fullLength)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        .overlay(alignment: .topLeading) {
            bubbleLayers(axis, slot: fullLength / CGFloat(Tab.allCases.count), size: size)
        }
        .background {
            AppMenuOutsideInteractionObserver(isEnabled: isMenuExpanded, onOutsideInteraction: collapseMenu)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func menuContents(_ axis: MenuAxis, size: CGSize, fullLength: CGFloat) -> some View {
        GeometryReader { geometry in
            let tabs = Tab.allCases
            let slot = fullLength / CGFloat(tabs.count)
            let rect = bubbleRect(cross: axis.cross(geometry.size))
            let real = axis.real(rect)
            ZStack {
                ForEach(Array(tabs.enumerated()), id: \.element) { index, tab in
                    menuButton(tab, index: index, axis: axis, fullLength: fullLength, containerSize: geometry.size,
                               inBubble: bubbleOn && abs(rect.midX - slot * (CGFloat(index) + 0.5)) < rect.width / 2 - slot * 0.3)
                }
            }
            // Sous la bulle, seules les icônes bleues déformées restent visibles : plus de double image blanche/bleue.
            .mask {
                if bubbleOn, isMenuExpanded {
                    Rectangle().overlay {
                        Capsule().frame(width: real.width, height: real.height)
                            .position(x: real.midX, y: real.midY).blendMode(.destinationOut)
                    }.compositingGroup()
                } else { Rectangle() }
            }
            .contentShape(Rectangle())
            .simultaneousGesture(isMenuExpanded ? menuGlide(axis, slot: slot) : nil)
        }
        .frame(width: size.width, height: size.height)
    }

    /// Icône + libellé d'un onglet : source unique, utilisée par la barre ET par la copie bleue sous la bulle.
    /// Taille fixe + scaleEffect : un changement de police s'anime depuis le bord gauche et décalait l'icône.
    private func menuFace(_ tab: Tab, expanded: Bool, compact: Bool = false) -> some View {
        ZStack {
            Group {
                if tab == .predictions {
                    PixelInvaderIcon().frame(width: 38, height: 27)
                } else {
                    Image(systemName: tab.icon).font(.system(size: 22, weight: .semibold))
                }
            }
                .scaleEffect(expanded ? (compact ? 16.0 / 22.0 : 1) : (compact ? 15.0 : 18.0) / 22.0)
                .offset(y: expanded ? (compact ? -8 : -9) : 0)
            Text(tab.title)
                .font(compact ? .system(size: 9, weight: .medium) : .caption2)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 3)
                .offset(y: compact ? 13 : 18)
                .opacity(expanded ? 1 : 0)
        }
    }

    private func bubbleTintedIcons(_ axis: MenuAxis, slot: CGFloat, size: CGSize) -> some View {
        let cross = axis.cross(size)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(Tab.allCases.enumerated()), id: \.element) { index, tab in
                menuFace(tab, expanded: true, compact: axis.vertical)
                .foregroundStyle(Color.accentColor)
                .frame(width: axis.size(along: slot, cross: cross).width, height: axis.size(along: slot, cross: cross).height)
                .position(axis.point(along: slot * (CGFloat(index) + 0.5), cross: cross / 2))
            }
        }
        .frame(width: axis.size(along: slot * CGFloat(Tab.allCases.count), cross: cross).width,
               height: axis.size(along: slot * CGFloat(Tab.allCases.count), cross: cross).height,
               alignment: .topLeading)
    }

    /// Calques de la bulle, dessinés HORS de la surface de verre de la barre : celle-ci rogne ses enfants.
    @ViewBuilder
    private func bubbleLayers(_ axis: MenuAxis, slot: CGFloat, size: CGSize) -> some View {
        if bubbleOn, isMenuExpanded, #available(iOS 26.0, *) {
            let cross = axis.cross(size)
            let rect = bubbleRect(cross: cross)
            let real = axis.real(rect)
            let alongScale = min(1.25, max(0.85, rect.width / (bubbleSlot + Self.bubbleExtraWidth)))
            let crossScale = rect.height / (cross + Self.bubbleExtraHeight)
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(width: real.width, height: real.height)
                    .glassEffect(.clear, in: Capsule())
                    .offset(x: real.minX, y: real.minY)
                // Filtre bleu AU-DESSUS du verre (aligné exactement sur les icônes blanches), étiré comme la goutte :
                // la déformation vient du rapport largeur/hauteur de la bulle, pas de la lentille.
                bubbleTintedIcons(axis, slot: slot, size: size)
                    .scaleEffect(x: axis.vertical ? crossScale : alongScale, y: axis.vertical ? alongScale : crossScale,
                                 anchor: axis.vertical
                                    ? UnitPoint(x: 0.5, y: rect.midX / max(1, size.height))
                                    : UnitPoint(x: rect.midX / max(1, size.width), y: 0.5))
                    .mask(alignment: .topLeading) {
                        Capsule().frame(width: real.width, height: real.height).offset(x: real.minX, y: real.minY)
                    }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }

    /// Bulle « goutte » : volume à peu près conservé (étirée = plus basse, comprimée = plus haute).
    /// La bulle dépasse un peu de la barre / de sa case (valeurs communes à tous les calculs de la bulle).
    private static let bubbleExtraWidth: CGFloat = 30
    private static let bubbleExtraHeight: CGFloat = 10

    /// Rectangle en coordonnées abstraites : x = le long de la barre, y = en travers.
    private func bubbleRect(cross height: CGFloat) -> CGRect {
        let width = max(1, bubbleR - bubbleL)
        let rest = bubbleSlot + Self.bubbleExtraWidth
        let squash = min(1.1, max(0.68, sqrt(rest / width)))
        let h = (height + Self.bubbleExtraHeight) * squash // dépasse un peu de la barre : le verre ne déforme plus les bords des icônes
        return CGRect(x: bubbleL, y: (height - h) / 2, width: width, height: h)
    }

    /// Bords visés : au repos, l'icône active ; pendant le glissement, la bulle reste ancrée et s'étire vers le doigt.
    private func bubbleTargets() -> (l: CGFloat, r: CGFloat) {
        let w = bubbleSlot + Self.bubbleExtraWidth
        let index = menuDrag?.anchor ?? (Tab.allCases.firstIndex(of: selectedTab) ?? 0)
        let c = bubbleSlot * (CGFloat(index) + 0.5)
        guard let d = menuDrag else { return (c - w / 2, c + w / 2) }
        let pull = (d.x - c) * 0.85
        return (min(c - w / 2, c + pull - w / 2), max(c + w / 2, c + pull + w / 2))
    }

    /// Ressorts indépendants par bord : le bord avant file, le bord arrière traîne puis rattrape en rebondissant
    /// (effet élastique / visqueux) ; ralenti avec le debug du menu.
    private func runBubbleSimulation() {
        bubbleTask?.cancel()
        bubbleTask = Task { @MainActor in
            var last = CACurrentMediaTime()
            var vl: CGFloat = 0, vr: CGFloat = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(8))
                let now = CACurrentMediaTime()
                let dt = CGFloat(min(0.05, now - last) / AppDebug.menuSlowdown); last = now
                let t = bubbleTargets()
                let forward = (t.l + t.r) >= (bubbleL + bubbleR)
                // Bord avant : raide ; bord arrière : mou et peu amorti.
                func step(_ e: inout CGFloat, _ v: inout CGFloat, _ target: CGFloat, leading: Bool) {
                    let k: CGFloat = leading ? 520 : 150, zeta: CGFloat = leading ? 0.7 : 0.38
                    let c = 2 * zeta * sqrt(k)
                    for _ in 0..<4 {
                        let h = dt / 4
                        v += (-k * (e - target) - c * v) * h
                        e += v * h
                    }
                }
                step(&bubbleL, &vl, t.l, leading: !forward)
                step(&bubbleR, &vr, t.r, leading: forward)
                if menuDrag == nil, abs(vl) + abs(vr) < 2, abs(bubbleL - t.l) + abs(bubbleR - t.r) < 0.6 {
                    bubbleL = t.l; bubbleR = t.r
                    withAnimation(.easeOut(duration: 0.25)) { bubbleOn = false }
                    return
                }
            }
        }
    }

    private func menuGlide(_ axis: MenuAxis, slot: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .local)
            .onChanged { v in
                let count = Tab.allCases.count
                func nearest(_ x: CGFloat) -> Int { min(count - 1, max(0, Int(x / slot))) }
                restartCollapseDelay()
                if menuDrag == nil {
                    bubbleSlot = slot
                    menuDrag = MenuDrag(anchor: nearest(axis.along(v.startLocation)), x: axis.along(v.location))
                    if !bubbleOn {
                        let t = bubbleTargets(); bubbleL = t.l; bubbleR = t.r
                        withAnimation(.easeOut(duration: 0.15)) { bubbleOn = true }
                    }
                    AppHaptics.shared.play(.tap)
                    runBubbleSimulation()
                }
                let x = min(slot * CGFloat(count), max(0, axis.along(v.location)))
                var d = menuDrag!
                d.x = x
                // « Aimanté » : ne bascule qu'une fois le doigt bien dans l'icône voisine.
                let target = nearest(x)
                if target != d.anchor, abs(x - slot * (CGFloat(target) + 0.5)) < slot * 0.3 {
                    d.anchor = target
                    AppHaptics.shared.play(.selection)
                }
                menuDrag = d
            }
            .onEnded { _ in
                guard let d = menuDrag else { return }
                let tab = Tab.allCases[d.anchor]
                if tab == .settings || selectedTab == .settings { select(tab) } else { withAnimation(menuAnimation) { selectedTab = tab } }
                menuDrag = nil // la simulation referme la bulle sur l'icône, puis la fait disparaître
            }
    }

    private func menuButton(_ tab: Tab, index: Int, axis: MenuAxis, fullLength: CGFloat,
                            containerSize: CGSize, inBubble: Bool) -> some View {
        let tabs = Tab.allCases
        let count = CGFloat(tabs.count)
        let selectedIndex = tabs.firstIndex(of: selectedTab) ?? 0
        let isSelected = index == selectedIndex
        let isVisible = isMenuExpanded || isSelected
        let diameter = axis.vertical ? verticalMenuWidth : collapsedDiameter
        let cross = axis.cross(containerSize)
        let itemSize = axis.size(along: isMenuExpanded ? fullLength / count : diameter, cross: cross)
        return Button {
            AppHaptics.shared.play(.tap)
            if isMenuExpanded {
                select(tab)
                restartCollapseDelay()
            } else { expandMenu() }
        } label: {
            ZStack {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                    .padding(5)
                    .opacity(isMenuExpanded && isSelected && !bubbleOn ? 1 : 0)
                menuFace(tab, expanded: isMenuExpanded, compact: axis.vertical)
            }
            .foregroundStyle(bubbleOn ? Color.primary : (isSelected ? Color.accentColor : Color.primary))
            .animation(menuAnimation, value: isMenuExpanded)
            .frame(width: itemSize.width, height: itemSize.height)
            .contentShape(Capsule())
            .appControlEntrance(isVisible: hasMenuAppeared, index: index + 1)
        }
        .buttonStyle(.plain)
        .modifier(MenuItemMotion(progress: menuProgress, index: index, selected: selectedIndex,
                                 count: tabs.count, fullWidth: fullLength, diameter: diameter,
                                 height: cross, vertical: axis.vertical))
        .zIndex(Double(tabs.count - abs(index - selectedIndex)))
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
        .accessibilityLabel(isMenuExpanded ? tab.title : "\(CircuitL10n.text("Menu")), \(tab.title)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Change d'onglet ; l'ouverture et la fermeture des Réglages s'animent (zoom depuis / vers le bouton du menu).
    private func select(_ tab: Tab) {
        guard tab != selectedTab else { return }
        selectedTab = tab
    }
    /// Monte le panneau (réduit derrière le bouton), puis l'anime ; à la fermeture, l'anime puis le démonte.
    private func setSettingsPresented(_ on: Bool) {
        let animation: Animation? = reduceMotion ? nil : Self.settingsAnimation
        if on {
            settingsMounted = true
            Task { @MainActor in withAnimation(animation) { settingsShown = true } }
        } else if settingsMounted {
            withAnimation(animation) { settingsShown = false } completion: { if !settingsShown { settingsMounted = false } }
        }
    }
    private static let settingsAnimation = Animation.spring(response: 0.55, dampingFraction: 0.68)

    private func expandMenu() {
        withAnimation(menuAnimation) { isMenuExpanded = true; menuProgress = 1 }
        restartCollapseDelay()
    }
    private func collapseMenu() {
        guard isMenuExpanded else { return }
        guard !menuInteractions.isBusy else {
            menuInteractions.requestCollapse()
            return
        }
        withAnimation(menuAnimation) { isMenuExpanded = false; menuProgress = 0 }
        inactivityID = UUID()
    }
    private func restartCollapseDelay() { inactivityID = UUID() }
}

@available(iOS 27.1, *)
private struct AppAdaptiveTabBarHost<Content: View>: View {
    @Environment(\.toolbarVerticalEdge) private var systemEdge
    @Environment(\.horizontalSizeClass) private var sizeClass
    let content: (_ edge: HorizontalEdge?, _ usesSystemBar: Bool) -> Content
    var body: some View {
        let isWidePad = UIDevice.current.userInterfaceIdiom == .pad && sizeClass == .regular
        let edge = systemEdge ?? (isWidePad ? .trailing : nil)
        content(edge, systemEdge != nil).environment(\.appVerticalEdge, edge)
    }
}

/// Réserve la colonne du rail iPad dans la zone sûre de toute la fenêtre, comme le fait la barre latérale du Duo.
private struct AppTrailingSafeArea: UIViewRepresentable {
    let inset: CGFloat
    final class Probe: UIView {
        var inset: CGFloat = 0
        override func didMoveToWindow() { super.didMoveToWindow(); apply() }
        func apply() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let root = window?.rootViewController,
                      root.additionalSafeAreaInsets.right != inset else { return }
                root.additionalSafeAreaInsets.right = inset
            }
        }
    }
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) { view.inset = inset; view.apply() }
}

// Hébergement interactif dans le contrôleur racine, en coordonnées fenêtre.
private struct AppWindowControlsHost: UIViewRepresentable {
    let content: AnyView
    let revision: String
    let frame: CGRect
    let animated: Bool
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> AppControlsAttachmentView {
        let view = AppControlsAttachmentView()
        view.onWindowChanged = { [weak coordinator = context.coordinator] window in coordinator?.attach(to: window) }
        return view
    }
    func updateUIView(_ view: AppControlsAttachmentView, context: Context) {
        context.coordinator.update(content: content, revision: revision, frame: frame, animated: animated, window: view.window)
    }
    static func dismantleUIView(_ view: AppControlsAttachmentView, coordinator: Coordinator) {
        view.onWindowChanged = nil
        coordinator.detach()
    }

    @MainActor final class Coordinator {
        private var host: UIHostingController<AnyView>?
        private var pendingContent = AnyView(EmptyView())
        private var currentRevision: String?
        private var targetFrame: CGRect = .zero
        private var shouldAnimate = false
        private weak var attachedWindow: UIWindow?
        func update(content: AnyView, revision: String, frame: CGRect, animated: Bool, window: UIWindow?) {
            let changed = currentRevision != revision
            pendingContent = content
            targetFrame = frame
            shouldAnimate = animated
            if changed {
                currentRevision = revision
                host?.rootView = content
            }
            attach(to: window)
        }
        func attach(to window: UIWindow?) {
            guard let window, let parent = window.rootViewController else { return }
            if attachedWindow !== window || host == nil {
                detach()
                let controller = UIHostingController(rootView: pendingContent)
                if #available(iOS 16.4, *) { controller.safeAreaRegions = [] }
                controller.view.backgroundColor = .clear
                controller.view.isOpaque = false
                controller.view.clipsToBounds = false
                controller.view.isUserInteractionEnabled = true
                parent.addChild(controller)
                parent.view.addSubview(controller.view)
                controller.didMove(toParent: parent)
                host = controller
                attachedWindow = window
                layout(animated: false)
            } else { layout(animated: shouldAnimate) }
        }
        private func layout(animated: Bool) {
            guard let host, let parent = host.parent, let window = attachedWindow else { return }
            let destination = parent.view.convert(targetFrame, from: window)
            guard destination.width > 0, destination.height > 0 else { return }
            parent.view.bringSubviewToFront(host.view)
            guard host.view.frame != destination else { return }
            if animated, host.view.frame.width > 0 {
                UIView.animate(withDuration: 0.35, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                    host.view.frame = destination
                    host.view.layoutIfNeeded()
                }
            } else { host.view.frame = destination }
        }
        func detach() {
            host?.willMove(toParent: nil)
            host?.view.removeFromSuperview()
            host?.removeFromParent()
            host = nil
            attachedWindow = nil
        }
    }
}

private final class AppControlsAttachmentView: UIView {
    var onWindowChanged: ((UIWindow?) -> Void)?
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChanged?(window)
    }
}

private struct AppWindowFrameReader: UIViewRepresentable {
    let onChange: (CGRect) -> Void
    var onWindowBoundsChange: ((CGRect) -> Void)? = nil
    var onSystemStatusChange: ((CGRect) -> Void)? = nil
    func makeUIView(context: Context) -> AppWindowFrameView { AppWindowFrameView() }
    func updateUIView(_ view: AppWindowFrameView, context: Context) {
        view.onChange = onChange
        view.onWindowBoundsChange = onWindowBoundsChange
        view.onSystemStatusChange = onSystemStatusChange
        view.scheduleRead()
    }
}

private final class AppWindowFrameView: UIView {
    var onChange: ((CGRect) -> Void)?
    var onWindowBoundsChange: ((CGRect) -> Void)?
    var onSystemStatusChange: ((CGRect) -> Void)?
    private var lastSystemStatusFrame: CGRect?
    private var lastFrame: CGRect?
    private var lastWindowBounds: CGRect?
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func didMoveToWindow() { super.didMoveToWindow(); scheduleRead() }
    override func layoutSubviews() { super.layoutSubviews(); scheduleRead() }
    func scheduleRead() {
        DispatchQueue.main.async { [weak self] in self?.readFrame() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.readFrame() }
    }
    private func readFrame() {
        guard let window, bounds.width > 0, bounds.height > 0 else { return }
        let rect = convert(bounds, to: window)
        if let scene = window.windowScene {
            let source = scene.statusBarManager?.statusBarFrame ?? .zero
            let status = scene.coordinateSpace.convert(source, to: window)
            if status != lastSystemStatusFrame {
                lastSystemStatusFrame = status
                onSystemStatusChange?(status)
            }
        }
        if window.bounds != lastWindowBounds {
            lastWindowBounds = window.bounds
            onWindowBoundsChange?(window.bounds)
        }
        guard rect != lastFrame else { return }
        lastFrame = rect
        onChange?(rect)
    }
}

private struct AppMenuInactivityKey: Equatable {
    let revision: UUID
    let isVerticalMenu: Bool
}

private struct AppMenuOutsideInteractionObserver: UIViewRepresentable {
    let isEnabled: Bool
    let onOutsideInteraction: () -> Void
    func makeUIView(context: Context) -> AppMenuObservationView {
        let view = AppMenuObservationView()
        view.observationEnabled = isEnabled
        view.onOutsideInteraction = onOutsideInteraction
        return view
    }
    func updateUIView(_ uiView: AppMenuObservationView, context: Context) {
        uiView.observationEnabled = isEnabled
        uiView.onOutsideInteraction = onOutsideInteraction
    }
    static func dismantleUIView(_ uiView: AppMenuObservationView, coordinator: ()) { uiView.stopObserving() }
}

private final class AppMenuObservationView: UIView {
    var observationEnabled = false
    var onOutsideInteraction: (() -> Void)?
    private weak var observedWindow: UIWindow?
    private lazy var observer: AppMenuTouchObserver = {
        let recognizer = AppMenuTouchObserver(target: nil, action: nil)
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.onInteraction = { [weak self] point in
            guard let self, self.observationEnabled, let window = self.observedWindow else { return }
            let localPoint = self.convert(point, from: window)
            guard !self.bounds.contains(localPoint) else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.observationEnabled else { return }
                self.onOutsideInteraction?()
            }
        }
        return recognizer
    }()
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard observedWindow !== window else { return }
        stopObserving()
        if let window {
            observedWindow = window
            window.addGestureRecognizer(observer)
        }
    }
    func stopObserving() {
        observedWindow?.removeGestureRecognizer(observer)
        observedWindow = nil
    }
}

private final class AppMenuTouchObserver: UIGestureRecognizer {
    var onInteraction: ((CGPoint) -> Void)?
    private var startPoint: CGPoint?
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard startPoint == nil, let touch = touches.first else { return }
        var touchedView: UIView? = touch.view
        while let current = touchedView {
            if current is any AppMenuDefersCollapse {
                state = .failed
                return
            }
            touchedView = current.superview
        }
        startPoint = touch.location(in: view)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let startPoint, let touch = touches.first else { return }
        let point = touch.location(in: view)
        if hypot(point.x - startPoint.x, point.y - startPoint.y) >= 6 { reportInteraction() }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { reportInteraction() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func reset() { super.reset(); startPoint = nil }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    private func reportInteraction() {
        let point = startPoint
        state = .failed
        if let point { onInteraction?(point) }
    }
}

#Preview {
    MainTabView().environment(F1Selection())
}


/// Transpose la barre : « along » suit sa longueur, « cross » son épaisseur.
private struct MenuAxis {
    let vertical: Bool
    func along(_ s: CGSize) -> CGFloat { vertical ? s.height : s.width }
    func cross(_ s: CGSize) -> CGFloat { vertical ? s.width : s.height }
    func along(_ p: CGPoint) -> CGFloat { vertical ? p.y : p.x }
    func size(along a: CGFloat, cross c: CGFloat) -> CGSize { vertical ? CGSize(width: c, height: a) : CGSize(width: a, height: c) }
    func point(along a: CGFloat, cross c: CGFloat) -> CGPoint { vertical ? CGPoint(x: c, y: a) : CGPoint(x: a, y: c) }
    /// Rectangle abstrait (x = along, y = cross) → rectangle d'écran.
    func real(_ r: CGRect) -> CGRect { vertical ? CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width) : r }
}

/// Position et opacité d'une icône dérivées d'une seule progression animée (0 = bulle, 1 = barre).
/// L'icône sélectionnée glisse avec la bulle ; les autres la suivent avec un léger retard
/// et ne deviennent visibles qu'une fois dégagées à ~80 % de l'icône qui les précède.
private struct MenuItemMotion: ViewModifier, Animatable {
    var progress: CGFloat
    let index: Int, selected: Int, count: Int
    let fullWidth: CGFloat, diameter: CGFloat, height: CGFloat
    var vertical = false
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }
    private func place(_ i: Int) -> CGFloat {
        let width = diameter + (fullWidth - diameter) * progress
        let delay = 0.06 * CGFloat(abs(i - selected))
        let p = min(1, max(0, (progress - delay) / (1 - delay)))
        let bubble = width - diameter / 2
        return bubble + (width / CGFloat(count) * (CGFloat(i) + 0.5) - bubble) * p
    }
    func body(content: Content) -> some View {
        let x = place(index)
        let front = index + (selected > index ? 1 : -1)
        let clear = min(1, max(0, Double(abs(x - place(front)) / (0.8 * diameter))))
        // Aussi masquée tant que la barre est quasi fermée : aucune superposition au début/à la fin.
        let late = min(1, max(0, (Double(progress) - 0.12) / 0.4))
        let opacity = index == selected ? 1 : clear * late * late
        return content.position(vertical ? CGPoint(x: height / 2, y: x) : CGPoint(x: x, y: height / 2)).opacity(opacity).brightness(-(1 - opacity) * 0.6)
    }
}
