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

extension EnvironmentValues {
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
        case home, grid, circuit, technical, settings
        var icon: String {
            switch self {
            case .home: return "house.fill"
            case .grid: return "square.grid.2x2.fill"
            case .circuit: return "point.topleft.down.to.point.bottomright.curvepath"
            case .technical: return "wrench.and.screwdriver.fill"
            case .settings: return "gearshape.fill"
            }
        }
        var title: String {
            switch self {
            case .home: return String(localized: "Accueil", locale: CircuitL10n.locale(language: UserDefaults.standard.string(forKey: AppPreferenceKey.language) ?? "system"))
            case .grid: return CircuitL10n.text("Grid")
            case .circuit: return CircuitL10n.text("Circuit")
            case .technical: return TechnicalL10n.string("Technical")
            case .settings: return CircuitL10n.text("Settings")
            }
        }
    }

    @Environment(F1Selection.self) private var selection
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppPreferenceKey.language) private var language = "system"

    @State private var selectedTab: Tab = .home
    @State private var pendingHomeRoute: FormuliveHomeRoute?
    @State private var pageBottomMenuLift: CGFloat = 0
    @State private var pageVerticalToolbar = AppVerticalToolbarContent()
    @State private var verticalMenuWindowFrame: CGRect = .zero
    @State private var verticalControlsTopWindowFrame: CGRect = .zero
    @State private var verticalSystemStatusFrame: CGRect = .zero
    @State private var verticalWindowBounds: CGRect = .zero
    @State private var isMenuExpanded = true
    @State private var inactivityID = UUID()
    @State private var menuInteractions = AppMenuInteractionCoordinator()
    @State private var hasMenuAppeared = false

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
                AppAdaptiveTabBarHost { verticalEdge in
                    NavigationStack {
                        GeometryReader { geometry in
                            mainContent(bottomSafeArea: geometry.safeAreaInsets.bottom,
                                        verticalEdge: verticalEdge)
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
                FormuliveHomePendingView(route: route)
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
        let reducedDiameter = verticalMenuWidth
        return verticalMenuSurface(width: isMenuExpanded ? verticalMenuWidth : reducedDiameter,
                                   height: isMenuExpanded ? verticalMenuSize.height : reducedDiameter,
                                   isVertical: true)
            // L'encombrement ouvert reste constant ; le cercle est ancré en bas.
            .frame(width: verticalMenuWidth, height: verticalMenuSize.height, alignment: .bottomTrailing)
            .background {
                AppWindowFrameReader(onChange: { verticalMenuWindowFrame = $0 },
                                     onWindowBoundsChange: { verticalWindowBounds = $0 })
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .appControlEntrance(isVisible: hasMenuAppeared, index: 0, anchor: .bottom)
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
            : menuBottom + collapsedDiameter / 2 - 22 + controlsOffset
        let menuScreenMargin: CGFloat = verticalWindowBounds.width > 0 && verticalMenuWindowFrame.width > 0
            ? max(0, verticalEdge == .leading
                ? verticalMenuWindowFrame.minX - verticalWindowBounds.minX
                : verticalWindowBounds.maxX - verticalMenuWindowFrame.maxX)
            : expandedScreenMargin

        return ZStack(alignment: .bottom) {
            pages
                .environment(\.appDuoControlsMargin, menuScreenMargin)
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
        .task(id: AppMenuInactivityKey(revision: inactivityID, isVerticalMenu: isVerticalMenu)) {
            guard isMenuExpanded, scenePhase == .active, !menuInteractions.isBusy else { return }
            do { try await Task.sleep(for: collapseDelay) } catch { return }
            guard !Task.isCancelled else { return }
            collapseMenu()
        }
        .onChange(of: scenePhase) { _, _ in restartCollapseDelay() }
        .onChange(of: selectedTab) { _, _ in restartCollapseDelay() }
        .onChange(of: menuInteractions.isBusy) { _, _ in restartCollapseDelay() }
        .onChange(of: menuInteractions.collapseRevision) { _, _ in collapseMenu() }
    }

    private var pages: some View {
        TabView(selection: $selectedTab) {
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
            AppSettingsView()
                .tabItem { Label(Tab.settings.title, systemImage: Tab.settings.icon) }
                .tag(Tab.settings)
                .toolbar(.hidden, for: .tabBar)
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
            menuSurface(width: isMenuExpanded ? geometry.size.width : collapsedDiameter,
                        height: isMenuExpanded ? expandedHeight : collapsedDiameter)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: isMenuExpanded ? .bottom : .bottomTrailing)
        }
        .frame(height: expandedHeight)
    }

    private func menuSurface(width: CGFloat, height: CGFloat) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                menuContents(width: width, height: height)
                    .glassEffect(.regular.interactive(), in: Capsule())
            } else {
                menuContents(width: width, height: height)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        .background {
            AppMenuOutsideInteractionObserver(isEnabled: isMenuExpanded, onOutsideInteraction: collapseMenu)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func menuContents(width: CGFloat, height: CGFloat) -> some View {
        GeometryReader { geometry in
            let tabs = Tab.allCases
            let itemWidth = geometry.size.width / CGFloat(tabs.count)
            ZStack {
                ForEach(Array(tabs.enumerated()), id: \.element) { index, tab in
                    menuButton(tab, index: index, itemWidth: itemWidth, containerSize: geometry.size)
                }
            }
        }
        .frame(width: width, height: height)
    }

    private func menuButton(_ tab: Tab, index: Int, itemWidth: CGFloat,
                            containerSize: CGSize) -> some View {
        let isSelected = selectedTab == tab
        let isVisible = isMenuExpanded || isSelected
        return Button {
            AppHaptics.shared.play(.tap)
            if isMenuExpanded {
                selectedTab = tab
                restartCollapseDelay()
            } else { expandMenu() }
        } label: {
            ZStack {
                Capsule()
                    .fill(Color.primary.opacity(0.08))
                    .padding(5)
                    .opacity(isMenuExpanded && isSelected ? 1 : 0)
                Image(systemName: tab.icon)
                    .font(.system(size: isMenuExpanded ? 22 : 18, weight: .semibold))
                    .offset(y: isMenuExpanded ? -9 : 0)
                Text(tab.title)
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 3)
                    .offset(y: 18)
                    .opacity(isMenuExpanded ? 1 : 0)
            }
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .frame(width: isMenuExpanded ? itemWidth : collapsedDiameter, height: containerSize.height)
            .contentShape(Capsule())
            .appControlEntrance(isVisible: hasMenuAppeared, index: index + 1)
        }
        .buttonStyle(.plain)
        .position(x: isMenuExpanded ? itemWidth * (CGFloat(index) + 0.5) : containerSize.width / 2,
                  y: containerSize.height / 2)
        .opacity(isVisible ? 1 : 0)
        .zIndex(isSelected ? 1 : 0)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
        .accessibilityLabel(isMenuExpanded ? tab.title : "\(CircuitL10n.text("Menu")), \(tab.title)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func verticalMenuSurface(width: CGFloat, height: CGFloat,
                                     isVertical: Bool = false) -> some View {
        Group {
            if #available(iOS 26.0, *) {
                verticalMenuContents(width: width, height: height, isVertical: isVertical)
                    .glassEffect(isVertical ? .clear.interactive() : .regular.interactive(), in: Capsule())
            } else {
                verticalMenuContents(width: width, height: height, isVertical: isVertical)
                    .background(.regularMaterial, in: Capsule())
            }
        }
        .background {
            AppMenuOutsideInteractionObserver(isEnabled: isMenuExpanded, onOutsideInteraction: collapseMenu)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func verticalMenuContents(width: CGFloat, height: CGFloat,
                                      isVertical: Bool) -> some View {
        GeometryReader { geometry in
            if isVertical && isMenuExpanded && height < 44 * CGFloat(Tab.allCases.count) {
                ScrollView(.vertical) {
                    verticalMenuItems(size: CGSize(width: width, height: expandedHeight * CGFloat(Tab.allCases.count)),
                                      isVertical: true)
                }
                .appScrollHaptics(axis: .vertical)
                .scrollIndicators(.hidden)
            } else {
                verticalMenuItems(size: geometry.size, isVertical: isVertical)
            }
        }
        .frame(width: width, height: height)
        .clipShape(Capsule())
    }

    private func verticalMenuItems(size: CGSize, isVertical: Bool) -> some View {
        let tabs = Tab.allCases
        let itemWidth = isVertical ? size.width : size.width / CGFloat(tabs.count)
        let inset: CGFloat = isVertical && isMenuExpanded ? verticalMenuPadding : 0
        let rowHeight = (size.height - 2 * inset) / CGFloat(tabs.count)
        let selectedIndex = tabs.firstIndex(of: selectedTab) ?? 0
        return ZStack {
            if isVertical {
                Capsule()
                    .fill(Color.black.opacity(0.88))
                    .frame(width: max(0, size.width - 4), height: rowHeight + 6)
                    .position(x: size.width / 2, y: inset + rowHeight * (CGFloat(selectedIndex) + 0.5))
                    .opacity(isMenuExpanded ? 1 : 0)
                    .animation(menuAnimation, value: selectedTab)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            ForEach(Array(tabs.enumerated()), id: \.element) { index, tab in
                verticalMenuButton(tab, index: index, itemWidth: itemWidth,
                                   containerSize: size, isVertical: isVertical)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func verticalMenuButton(_ tab: Tab, index: Int, itemWidth: CGFloat,
                                    containerSize: CGSize, isVertical: Bool) -> some View {
        let isSelected = selectedTab == tab
        let isVisible = isMenuExpanded || isSelected
        let verticalInset: CGFloat = isVertical && isMenuExpanded ? verticalMenuPadding : 0
        let itemHeight = isVertical && isMenuExpanded
            ? (containerSize.height - 2 * verticalInset) / CGFloat(Tab.allCases.count) : containerSize.height
        return Button {
            AppHaptics.shared.play(.tap)
            if isMenuExpanded {
                selectedTab = tab
                restartCollapseDelay()
            } else { expandMenu() }
        } label: {
            ZStack {
                if !isVertical {
                    Capsule().fill(Color.primary.opacity(0.08)).padding(5)
                        .opacity(isMenuExpanded && isSelected ? 1 : 0)
                }
                if isVertical {
                    Image(systemName: tab.icon).symbolVariant(.fill)
                        .font(.system(size: 18, weight: .regular))
                } else {
                    Image(systemName: tab.icon)
                        .font(.system(size: isMenuExpanded ? 22 : 18, weight: .semibold))
                        .offset(y: isMenuExpanded ? -9 : 0)
                }
                if !isVertical {
                    Text(tab.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.horizontal, 3).offset(y: 18).opacity(isMenuExpanded ? 1 : 0)
                }
            }
            .foregroundStyle(isVertical ? Color.white : (isSelected ? Color.accentColor : Color.primary))
            .frame(width: isMenuExpanded ? itemWidth : (isVertical ? containerSize.width : collapsedDiameter),
                   height: itemHeight)
            .contentShape(Capsule())
            .appControlEntrance(isVisible: hasMenuAppeared, index: index + 1)
        }
        .buttonStyle(.plain)
        .position(x: isMenuExpanded && !isVertical ? itemWidth * (CGFloat(index) + 0.5) : containerSize.width / 2,
                  y: isMenuExpanded && isVertical ? verticalInset + itemHeight * (CGFloat(index) + 0.5) : containerSize.height / 2)
        .opacity(isVisible ? 1 : 0)
        .zIndex(isSelected ? 1 : 0)
        .allowsHitTesting(isVisible)
        .accessibilityHidden(!isVisible)
        .accessibilityLabel(isMenuExpanded ? tab.title : "\(CircuitL10n.text("Menu")), \(tab.title)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func expandMenu() {
        withAnimation(menuAnimation) { isMenuExpanded = true }
        restartCollapseDelay()
    }
    private func collapseMenu() {
        guard isMenuExpanded else { return }
        guard !menuInteractions.isBusy else {
            menuInteractions.requestCollapse()
            return
        }
        withAnimation(menuAnimation) { isMenuExpanded = false }
        inactivityID = UUID()
    }
    private func restartCollapseDelay() { inactivityID = UUID() }
}

@available(iOS 27.1, *)
private struct AppAdaptiveTabBarHost<Content: View>: View {
    @Environment(\.toolbarVerticalEdge) private var verticalEdge
    let content: (HorizontalEdge?) -> Content
    var body: some View { content(verticalEdge) }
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
