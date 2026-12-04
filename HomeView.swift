import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import Foundation
import CryptoKit
import Vision
import CoreImage
import ImageIO

// Set to true to enable dashboard debug mode for all three profile types.
var homeDashboardDebugEnabled: Bool { AppDebug.isOn(AppDebug.Key.homeDashboard) }

nonisolated struct HomeDashboardDebugRandom: RandomNumberGenerator {
    private var state: UInt64

    init(id: String) {
        state = id.utf8.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var bits = state
        bits = (bits ^ (bits >> 30)) &* 0xBF58476D1CE4E5B9
        bits = (bits ^ (bits >> 27)) &* 0x94D049BB133111EB
        return bits ^ (bits >> 31)
    }

    mutating func tiles<T>(_ catalogue: [T], rank: Int?) -> [T] {
        let order = catalogue.shuffled(using: &self)
        if rank == 1 || rank == 2 { return order }
        return Array(order.prefix((3 * order.count + 3) / 4))
    }

    mutating func span(minimum: Int) -> Int {
        [2, 3, 4, 6].filter { $0 >= minimum }.randomElement(using: &self) ?? 6
    }
}

// MARK: - Integration
// Add this file to the app target. HomeView() runs independently.
// Connect real screens through the destination builder, for example:
//
// HomeView(season: $selectedYear, meeting: homeMeeting) { route, year in
//     switch route {
//     case .raceCenter: YourCircuitScreen(year: year)
//     case .standings: YourStandingsScreen(year: year)
//     default: FormuliveHomePendingView(route: route)
//     }
// }
// Replace the example screen names with the actual views in your project.
// Standalone mode owns a NavigationStack. Supply onOpen when a parent manages navigation.
// No network requests, timers, or fabricated championship values are used here.
enum FormuliveHomeRoute: String, CaseIterable, Identifiable, Hashable {
    case raceCenter, standings, statistics, results, raceControl, technical, documents
    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .raceCenter: return "Centre de course"
        case .standings: return "Classements"
        case .statistics: return "Écuries"
        case .results: return "Pilotes"
        case .raceControl: return "Analyse des Grands Prix"
        case .technical: return "Technique"
        case .documents: return "Documents FIA"
        }
    }
    var subtitle: LocalizedStringKey {
        switch self {
        case .raceCenter: return "Circuit, chronométrage et sessions"
        case .standings: return "Pilotes, écuries et points"
        case .statistics: return "Constructeurs, palmarès et pilotes"
        case .results: return "Carrières, statistiques et chronos"
        case .raceControl: return "Résultats, chronos, pneus et décisions FIA"
        case .technical: return "Évolutions et unités de puissance"
        case .documents: return "Rapports, décisions et règlements"
        }
    }
    var symbol: String {
        switch self {
        case .raceCenter: return "flag.checkered"
        case .standings: return "trophy"
        case .statistics: return "car.side"
        case .results: return "person.2"
        case .raceControl: return "chart.xyaxis.line"
        case .technical: return "gearshape.2"
        case .documents: return "doc.text"
        }
    }
    var tint: Color {
        switch self {
        case .raceCenter: return .cyan
        case .standings: return Color(red: 0.96, green: 0.77, blue: 0.39)
        case .statistics: return .cyan
        case .results: return Color(red: 0.64, green: 0.69, blue: 1)
        case .raceControl: return Color(red: 1, green: 0.52, blue: 0.36)
        case .technical: return Color(red: 0.48, green: 0.87, blue: 0.72)
        case .documents: return Color(red: 0.79, green: 0.69, blue: 1)
        }
    }
}
/// Populate only with information already resolved by your data layer.
/// Set isLive from the actual session state, never simply from its planned date.
struct FormuliveHomeMeeting: Equatable {
    let title: String
    let subtitle: String
    var isLive = false
}
struct HomeView<Destination: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var internalSeason: Int
    private let suppliedSeason: Binding<Int>?
    private var season: Int { suppliedSeason?.wrappedValue ?? internalSeason }
    private var seasonBinding: Binding<Int> { suppliedSeason ?? $internalSeason }
    @State private var path: [FormuliveHomeRoute] = []
    @State private var hasAppeared = false
    @State private var showsCircuits = false
    @State private var showsDrivers = false
    @State private var showsTeams = false
    @State private var showsEngineSuppliers = false
    @State private var lapReplay: HomeLapReplayRequest?
    @State private var lapChartEntrance = HomeLapChartEntrance()
    @State private var blursCircuitBackground = false
    private let seasons: [Int]
    private let meeting: FormuliveHomeMeeting?
    private let destination: (FormuliveHomeRoute, Int) -> Destination
    private let onOpen: ((FormuliveHomeRoute) -> Void)?
    private let circuitsForSeason: ((Int) -> [FormuliveHomeCircuit])?
    private let fiaServerURL: URL
    init(
        season: Binding<Int>? = nil,
        seasons: [Int] = Array((2018...Calendar.current.component(.year, from: Date())).reversed()),
        meeting: FormuliveHomeMeeting? = nil,
        onOpen: ((FormuliveHomeRoute) -> Void)? = nil,
        circuitsForSeason: ((Int) -> [FormuliveHomeCircuit])? = nil,
        fiaServerURL: URL = URL(string: AppServerConfig.archivesRootURL)!,
        @ViewBuilder destination: @escaping (FormuliveHomeRoute, Int) -> Destination
    ) {
        suppliedSeason = season
        let initialSeason = season?.wrappedValue ?? Calendar.current.component(.year, from: Date())
        _internalSeason = State(initialValue: initialSeason)
        // Preserve a bound season even when callers provide a shorter list.
        self.seasons = Array(Set(seasons + [initialSeason])).sorted(by: >)
        self.meeting = meeting
        self.destination = destination
        self.onOpen = onOpen
        self.circuitsForSeason = circuitsForSeason
        self.fiaServerURL = fiaServerURL
    }
    var body: some View {
        Group {
            if onOpen != nil {
                homeWithCircuitOverlay
            } else {
                NavigationStack(path: $path) {
                    homeWithCircuitOverlay
                        .toolbar(.hidden, for: .navigationBar)
                        .navigationDestination(for: FormuliveHomeRoute.self) { route in
                            destination(route, season)
                                .toolbar(.visible, for: .navigationBar)
                        }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var homeWithCircuitOverlay: some View {
        ZStack {
            homeContent
                .blur(radius: showsCircuits && blursCircuitBackground ? 4 : (showsDrivers || showsTeams || showsEngineSuppliers ? 26 : 0))
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.4), value: showsDrivers || showsTeams || showsEngineSuppliers)
                .allowsHitTesting(!showsCircuits && !showsDrivers && !showsTeams && !showsEngineSuppliers)
                .accessibilityHidden(showsCircuits || showsDrivers || showsTeams || showsEngineSuppliers)
            if showsCircuits {
                Rectangle()
                    .fill(.black.opacity(blursCircuitBackground ? 0.42 : 0.14))
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                    .zIndex(1)
                circuitPage {
                    withAnimation(reduceMotion ? nil : HomeExpandTransition.animation) {
                        blursCircuitBackground = false
                        showsCircuits = false
                        lapReplay = nil
                    }
                }
                .transition(reduceMotion ? .opacity : AnyTransition(HomeExpandTransition(target: .circuits)))
                .allowsHitTesting(lapReplay == nil)
                .accessibilityHidden(lapReplay != nil)
                .zIndex(2)
            }
            if let replay = lapReplay {
                HomeBestLapReplay(session: replay.session, serverURL: replay.serverURL,
                                  eventTitle: replay.eventTitle, rows: replay.results.replayRows,
                                  onClose: { lapReplay = nil })
                    .transition(.opacity)
                    .zIndex(3)
            }
            if showsDrivers {
                HomeDriverDirectory(serverURL: fiaServerURL) {
                    HomeHaptics.navigation()
                    withAnimation(reduceMotion ? nil : HomeExpandTransition.animation) { showsDrivers = false }
                }
                .transition(reduceMotion ? .opacity : AnyTransition(HomeExpandTransition(target: .drivers)))
                .zIndex(4)
            }
            if showsTeams {
                HomeTeamDirectory(serverURL: fiaServerURL) {
                    HomeHaptics.navigation()
                    withAnimation(reduceMotion ? nil : HomeExpandTransition.animation) { showsTeams = false }
                }
                .transition(reduceMotion ? .opacity : AnyTransition(HomeExpandTransition(target: .teams)))
                .zIndex(4)
            }
            if showsEngineSuppliers {
                HomeTeamDirectory(serverURL: fiaServerURL, isEngineDirectory: true) {
                    HomeHaptics.navigation()
                    withAnimation(reduceMotion ? nil : HomeExpandTransition.animation) { showsEngineSuppliers = false }
                }
                .transition(reduceMotion ? .opacity : AnyTransition(HomeExpandTransition(target: .engines)))
                .zIndex(4)
            }
        }
        .onDisappear { lapReplay = nil }
    }

    private func circuitPage(back: @escaping () -> Void) -> some View {
        FormuliveCircuitBrowser(
            season: seasonBinding,
            lapChartEntrance: $lapChartEntrance,
            seasons: seasons,
            suppliedCircuits: (circuitsForSeason?(season)).flatMap { $0.isEmpty ? nil : $0 },
            serverURL: fiaServerURL,
            back: back,
            onLapReplay: { lapReplay = $0 },
            onListVisibilityChanged: { visible in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                    blursCircuitBackground = visible
                }
            }
        )
        .id(season)
    }

    private var homeContent: some View {
        HomeLandingView(season: seasonBinding, seasons: seasons, meeting: meeting,
                        hasAppeared: hasAppeared, serverURL: fiaServerURL, open: open)
            .background { HomeBackground() }
            .onAppear { hasAppeared = true }
            .onChange(of: season) { path.removeAll() }
            .onChange(of: path.count) { previous, current in
                if current > previous { HomeHaptics.navigation() }
            }
    }

    /// Ouvre une destination de l'accueil. Les rubriques Écuries / Motoristes / Pilotes / Analyses restent des
    /// recouvrements plein écran ; les autres passent par le parent (onOpen) ou par la pile de navigation.
    private func open(_ target: HomeTarget) {
        HomeHaptics.navigation()
        let animation: Animation? = reduceMotion ? nil : HomeExpandTransition.animation
        switch target {
        case .teams: withAnimation(animation) { showsTeams = true }
        case .engines: withAnimation(animation) { showsEngineSuppliers = true }
        case .drivers: withAnimation(animation) { showsDrivers = true }
        case .circuits:
            blursCircuitBackground = false
            withAnimation(animation) { showsCircuits = true }
        case .route(let route):
            if let onOpen { onOpen(route) } else { path.append(route) }
        }
    }
}
// MARK: - Independent preview / unconnected destinations
extension HomeView where Destination == FormuliveHomePendingView {
    init() {
        self.init(season: nil) { route, _ in
            FormuliveHomePendingView(route: route)
        }
    }
    init(season: Binding<Int>, meeting: FormuliveHomeMeeting? = nil,
         onOpen: ((FormuliveHomeRoute) -> Void)? = nil,
         circuitsForSeason: ((Int) -> [FormuliveHomeCircuit])? = nil,
         fiaServerURL: URL = URL(string: AppServerConfig.archivesRootURL)!) {
        self.init(season: season, meeting: meeting, onOpen: onOpen,
                  circuitsForSeason: circuitsForSeason, fiaServerURL: fiaServerURL) { route, _ in
            FormuliveHomePendingView(route: route)
        }
    }
}
